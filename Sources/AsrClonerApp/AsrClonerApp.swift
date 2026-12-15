import SwiftUI
import AppKit
import AsrClonerCore

final class AsrClonerAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static weak var shared: AsrClonerAppDelegate?

    private var statusBarController: StatusBarController?
    private weak var mainWindow: NSWindow?
    private var isQuitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        AsrClonerAppDelegate.shared = self
        NSApp.setActivationPolicy(.regular)
        AppState.shared.applyAppearance()

        statusBarController = StatusBarController(
            appState: AppState.shared,
            showMainWindow: { [weak self] in
                self?.showMainWindow()
            },
            quit: { [weak self] in
                self?.requestQuit()
            }
        )

        NSApp.activate(ignoringOtherApps: true)
    }

    func registerMainWindow(_ window: NSWindow) {
        if mainWindow !== window {
            mainWindow = window
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.appearance = AppState.shared.appearance.nsAppearance
        }
    }

    func showMainWindow() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if let win = mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
            win.makeKeyAndOrderFront(nil)
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func requestQuit() {
        isQuitting = true
        NSApp.terminate(nil)
    }

    // Intercept red close button: hide to Menu Bar instead of terminating when resident mode is enabled
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isQuitting {
            return true
        }
        if AppState.shared.keepInMenuBarOnClose {
            sender.orderOut(nil)
            if AppState.shared.hideDockIconWhenClosed {
                NSApp.setActivationPolicy(.accessory)
            }
            return false
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !AppState.shared.keepInMenuBarOnClose
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if AppState.shared.isRunning {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.t("quit.running_title")
            alert.informativeText = L10n.t("quit.running_msg")
            alert.addButton(withTitle: L10n.t("quit.hide_continue"))
            alert.addButton(withTitle: L10n.t("quit.abort_quit"))
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                isQuitting = false
                mainWindow?.orderOut(nil)
                return .terminateCancel
            }
            AppState.shared.cancelActiveClone()
        }
        return .terminateNow
    }
}

/// Captures the backing NSWindow on macOS 11+ so close-to-menubar works reliably without macOS 13+ openWindow APIs.
private struct MainWindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                AsrClonerAppDelegate.shared?.registerMainWindow(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                AsrClonerAppDelegate.shared?.registerMainWindow(window)
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject private var appState = AppState.shared

    var body: some View {
        HSplitView {
            sidebarView
                .frame(minWidth: 210, idealWidth: 235, maxWidth: 280)

            detailView
                .frame(minWidth: 680, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(MainWindowAccessor())
        .frame(minWidth: 940, minHeight: 640)
        .alert(isPresented: Binding(
            get: { appState.alertTitle != nil },
            set: { showing in
                if !showing {
                    appState.alertTitle = nil
                    appState.alertMessage = nil
                }
            }
        )) {
            Alert(
                title: Text(appState.alertTitle ?? ""),
                message: Text(appState.alertMessage ?? ""),
                dismissButton: .default(Text(L10n.t("common.ok")))
            )
        }
        .sheet(isPresented: $appState.showHelperManageSheet) {
            PrivilegedHelperSheet(appState: appState)
        }
        .sheet(isPresented: $appState.showDriveSetupSheet) {
            DriveSetupAssistantSheet(appState: appState)
        }
    }

    // MARK: - Sidebar (macOS 11+ Native Visual Effect)

    private var sidebarView: some View {
        ZStack {
            VisualEffectBackground(material: .sidebar, blendingMode: .behindWindow)

            VStack(alignment: .leading, spacing: 0) {
                // App Title Banner
                HStack(spacing: 10) {
                    if let iconPath = Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
                       let nsImg = NSImage(contentsOfFile: iconPath) {
                        Image(nsImage: nsImg)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 28, height: 28)
                    } else {
                        Image(systemName: "externaldrive.badge.checkmark")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("AsrCloner")
                            .font(.system(size: 15, weight: .bold))
                        Text(L10n.t("app.subtitle"))
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 10)

                Divider()

                // Navigation Tabs
                VStack(spacing: 3) {
                    ForEach(SidebarTab.allCases) { tab in
                        Button(action: { appState.activeTab = tab }) {
                            HStack(spacing: 8) {
                                Image(systemName: tab.systemImage)
                                    .frame(width: 16)
                                Text(tab.localizedTitle)
                                    .font(.system(size: 12.5, weight: appState.activeTab == tab ? .semibold : .regular))
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .foregroundColor(appState.activeTab == tab ? .white : Color(NSColor.labelColor))
                            .background(appState.activeTab == tab ? Color.accentColor : Color.clear)
                            .cornerRadius(6)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
                .padding(10)

                Divider()

                // Saved Tasks Section
                HStack {
                    Text(L10n.t("sidebar.saved_tasks"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(action: { appState.addNewTask() }) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help(L10n.t("sidebar.new_task_help"))
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 6)

                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(appState.tasks) { task in
                            let isSelected = appState.selectedTask?.id == task.id && appState.activeTab == .tasks
                            HStack(spacing: 6) {
                                // Left area selects the task (kept separate from delete button so clicks never conflict)
                                Button(action: {
                                    appState.selectedTaskID = task.id
                                    appState.activeTab = .tasks
                                    appState.recomputePreflight()
                                }) {
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(taskDotColor(task))
                                            .frame(width: 7, height: 7)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(task.name)
                                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                                .foregroundColor(Color(NSColor.labelColor))
                                                .lineLimit(1)
                                            Text("\(task.mode.shortTitle) · \(task.targetDisplayName)")
                                                .font(.system(size: 10))
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PlainButtonStyle())

                                // Dedicated delete button with comfortable hit target (works even for the last task)
                                Button(action: {
                                    appState.deleteTask(task.id)
                                }) {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                        .frame(width: 22, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PlainButtonStyle())
                                .disabled(appState.isRunning && appState.runningTaskID == task.id)
                                .help(L10n.t("sidebar.delete_task_help"))
                            }
                            .padding(.leading, 10)
                            .padding(.trailing, 4)
                            .padding(.vertical, 5)
                            .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                            .cornerRadius(6)
                            .contextMenu {
                                Button(L10n.t("common.delete")) {
                                    appState.deleteTask(task.id)
                                }
                                .disabled(appState.isRunning && appState.runningTaskID == task.id)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }

                Spacer()
                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    let fdaOK = appState.permissionReport.fullDiskAccess == .granted
                    let daemonOK = appState.helperDaemonStatus != nil

                    Button(action: {
                        appState.showHelperManageSheet = true
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: daemonOK ? "key.fill" : "key")
                                .font(.system(size: 11))
                                .foregroundColor(daemonOK ? .green : .accentColor)
                            Text(daemonOK ? L10n.t("sidebar.helper_running") : L10n.t("sidebar.helper_install_cta"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(daemonOK ? .secondary : .accentColor)
                            Spacer()
                            Text(daemonOK ? L10n.t("sidebar.helper_manage") : L10n.t("sidebar.helper_install"))
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help(L10n.t("sidebar.helper_help"))

                    HStack(spacing: 6) {
                        Button(action: {
                            if fdaOK {
                                appState.refreshPermissions()
                            } else {
                                appState.openFullDiskAccessSettings()
                            }
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: fdaOK ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                                    .font(.system(size: 11))
                                    .foregroundColor(fdaOK ? .green : .orange)
                                Text(fdaOK ? L10n.t("sidebar.fda_ok") : L10n.t("sidebar.fda_missing"))
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(fdaOK ? .secondary : .orange)
                            }
                        }
                        .buttonStyle(PlainButtonStyle())
                        .help(fdaOK ? L10n.t("sidebar.fda_ok_help") : L10n.t("sidebar.fda_missing_help"))

                        Spacer()
                        Text("v\(AsrClonerVersion.current)")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch appState.activeTab {
        case .tasks:
            TaskEditorView(appState: appState)
        case .volumes:
            VolumesSnapshotsView(appState: appState)
        case .history:
            HistoryView(appState: appState)
        case .settings:
            SettingsView(appState: appState)
        }
    }

    private func taskDotColor(_ task: CloneTask) -> Color {
        if appState.isRunning && appState.runningTaskID == task.id {
            return .blue
        }
        switch task.lastStatus {
        case .succeeded: return .green
        case .failed: return .red
        case .cancelled: return .orange
        case .running: return .blue
        case .idle: return .secondary
        }
    }
}

@main
struct AsrClonerApplication: App {
    @NSApplicationDelegateAdaptor(AsrClonerAppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup("AsrCloner") {
            ContentView()
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
