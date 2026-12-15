import AppKit
import Combine
import Foundation
import AsrClonerCore

/// Native AppKit Menu Bar (Status Bar) controller compatible with macOS 11.0 through macOS 26+.
final class StatusBarController: NSObject, NSMenuDelegate {
    private let appState: AppState
    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private var cancellables: Set<AnyCancellable> = []
    private let showMainWindowHandler: () -> Void
    private let quitHandler: () -> Void

    init(
        appState: AppState,
        showMainWindow: @escaping () -> Void,
        quit: @escaping () -> Void
    ) {
        self.appState = appState
        self.showMainWindowHandler = showMainWindow
        self.quitHandler = quit
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.menu = NSMenu()
        super.init()

        self.menu.delegate = self
        self.statusItem.menu = self.menu

        updateStatusButton()
        observeState()
    }

    private func observeState() {
        appState.$isRunning
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appState.$isPaused
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appState.$currentProgress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appState.$helperDaemonStatus
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appState.$permissionReport
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appState.$language
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }

        let symbolName: String
        if appState.isRunning && appState.isPaused {
            symbolName = "pause.circle"
        } else if appState.isRunning {
            symbolName = "arrow.triangle.2.circlepath"
        } else if appState.permissionReport.fullDiskAccess == .denied {
            symbolName = "externaldrive.badge.exclamationmark"
        } else {
            symbolName = "externaldrive.badge.checkmark"
        }

        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "AsrCloner")
            ?? NSImage(systemSymbolName: "externaldrive", accessibilityDescription: "AsrCloner")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading

        if appState.isRunning {
            if appState.isPaused {
                let pctPart = appState.currentProgress.percent.map { " \(Int($0.rounded()))%" } ?? ""
                button.title = " \(L10n.t("menu.paused_short"))\(pctPart)"
            } else if let pct = appState.currentProgress.percent {
                button.title = " \(Int(pct.rounded()))%"
            } else {
                button.title = " \(L10n.t("menu.cloning_short"))"
            }
            button.toolTip = "AsrCloner — \(appState.currentProgress.phase.displayName): \(appState.currentProgress.message)"
        } else {
            button.title = ""
            let daemonText = appState.helperDaemonStatus != nil
                ? L10n.t("menu.tooltip_daemon_on")
                : L10n.t("menu.tooltip_daemon_off")
            button.toolTip = L10n.t("menu.tooltip_ready", daemonText)
        }
    }

    // MARK: - NSMenuDelegate (Rebuild dynamic menu right before opening)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // 1. Live Status Header
        let statusTitle: String
        if appState.isRunning {
            let pctStr = appState.currentProgress.percent.map { " (\(Int($0.rounded()))%)" } ?? ""
            statusTitle = L10n.t("menu.running", appState.currentProgress.phase.displayName, pctStr)
        } else {
            statusTitle = L10n.t("menu.ready")
        }
        let headerItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        if appState.isRunning {
            let msgItem = NSMenuItem(title: "  \(appState.currentProgress.message)", action: nil, keyEquivalent: "")
            msgItem.isEnabled = false
            menu.addItem(msgItem)

            let pauseResumeItem = NSMenuItem(
                title: appState.isPaused ? L10n.t("menu.resume_task") : L10n.t("menu.pause_task"),
                action: #selector(togglePauseResumeActiveTask),
                keyEquivalent: ""
            )
            pauseResumeItem.target = self
            menu.addItem(pauseResumeItem)

            let stopItem = NSMenuItem(title: L10n.t("menu.stop_task"), action: #selector(stopActiveTask), keyEquivalent: "")
            stopItem.target = self
            menu.addItem(stopItem)
        }

        // Permission & Daemon summary
        let fdaOK = appState.permissionReport.fullDiskAccess == .granted
        let daemonOK = appState.helperDaemonStatus != nil
        let permLine = L10n.t(
            "menu.perm_summary",
            fdaOK ? "✓" : "✗",
            daemonOK ? "✓" : L10n.t("menu.perm_not_installed")
        )
        let permItem = NSMenuItem(title: permLine, action: nil, keyEquivalent: "")
        permItem.isEnabled = false
        menu.addItem(permItem)

        menu.addItem(NSMenuItem.separator())

        // 2. Show Main Window
        let openItem = NSMenuItem(title: L10n.t("menu.open_main"), action: #selector(openMainWindow), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        // 3. Saved Tasks Quick Switch
        if !appState.tasks.isEmpty {
            let tasksSubmenu = NSMenu()
            for task in appState.tasks {
                let statusIcon: String
                switch task.lastStatus {
                case .succeeded: statusIcon = "✓"
                case .failed: statusIcon = "✗"
                case .cancelled: statusIcon = "!"
                case .running: statusIcon = "▶"
                case .idle: statusIcon = "•"
                }
                let item = NSMenuItem(
                    title: "\(statusIcon) \(task.name) (\(task.mode.shortTitle))",
                    action: #selector(selectAndOpenTask(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = task.id
                tasksSubmenu.addItem(item)
            }
            let tasksRoot = NSMenuItem(title: L10n.t("menu.quick_tasks", appState.tasks.count), action: nil, keyEquivalent: "")
            tasksRoot.submenu = tasksSubmenu
            menu.addItem(tasksRoot)
        }

        menu.addItem(NSMenuItem.separator())

        // 4. Quick Utilities
        let snapItem = NSMenuItem(title: L10n.t("menu.create_snap"), action: #selector(createLocalSnapshot), keyEquivalent: "")
        snapItem.target = self
        menu.addItem(snapItem)

        let refreshItem = NSMenuItem(title: L10n.t("menu.refresh_all"), action: #selector(refreshAll), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let helperItem = NSMenuItem(
            title: daemonOK ? L10n.t("menu.manage_helper") : L10n.t("menu.install_helper"),
            action: #selector(openHelperSheet),
            keyEquivalent: ""
        )
        helperItem.target = self
        menu.addItem(helperItem)

        if !fdaOK {
            let fdaSettingsItem = NSMenuItem(
                title: L10n.t("menu.open_fda"),
                action: #selector(openFDASettings),
                keyEquivalent: ""
            )
            fdaSettingsItem.target = self
            menu.addItem(fdaSettingsItem)
        }

        let settingsItem = NSMenuItem(title: L10n.t("menu.open_settings"), action: #selector(openSettingsTab), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())

        // 5. Menu Bar Resident Preferences
        let keepItem = NSMenuItem(
            title: L10n.t("menu.keep_menubar"),
            action: #selector(toggleKeepInMenuBar),
            keyEquivalent: ""
        )
        keepItem.target = self
        keepItem.state = appState.keepInMenuBarOnClose ? .on : .off
        menu.addItem(keepItem)

        let hideDockItem = NSMenuItem(
            title: L10n.t("menu.hide_dock"),
            action: #selector(toggleHideDockWhenClosed),
            keyEquivalent: ""
        )
        hideDockItem.target = self
        hideDockItem.state = appState.hideDockIconWhenClosed ? .on : .off
        hideDockItem.isEnabled = appState.keepInMenuBarOnClose
        menu.addItem(hideDockItem)

        menu.addItem(NSMenuItem.separator())

        // 6. Quit
        let quitItem = NSMenuItem(title: L10n.t("menu.quit"), action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func openMainWindow() {
        showMainWindowHandler()
    }

    @objc private func openSettingsTab() {
        appState.activeTab = .settings
        showMainWindowHandler()
    }

    @objc private func selectAndOpenTask(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID {
            appState.selectedTaskID = id
            appState.activeTab = .tasks
            appState.recomputePreflight()
        }
        showMainWindowHandler()
    }

    @objc private func togglePauseResumeActiveTask() {
        if appState.isPaused {
            appState.resumeActiveClone()
        } else {
            appState.pauseActiveClone()
        }
    }

    @objc private func stopActiveTask() {
        appState.cancelActiveClone()
    }

    @objc private func createLocalSnapshot() {
        appState.createLocalSnapshot()
    }

    @objc private func refreshAll() {
        appState.refreshPermissions()
        appState.refreshHelperDaemonStatus()
        appState.refreshDisks()
    }

    @objc private func openHelperSheet() {
        showMainWindowHandler()
        appState.showHelperManageSheet = true
    }

    @objc private func openFDASettings() {
        appState.openFullDiskAccessSettings()
    }

    @objc private func toggleKeepInMenuBar() {
        appState.keepInMenuBarOnClose.toggle()
    }

    @objc private func toggleHideDockWhenClosed() {
        appState.hideDockIconWhenClosed.toggle()
    }

    @objc private func quitApp() {
        quitHandler()
    }
}
