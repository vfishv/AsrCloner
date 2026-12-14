import SwiftUI
import AppKit

/// Native macOS translucent blur bridge compatible with macOS 11.0+ through macOS 26+.
struct VisualEffectBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    init(
        material: NSVisualEffectView.Material = .sidebar,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    ) {
        self.material = material
        self.blendingMode = blendingMode
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

/// Clean card container compatible with macOS 11+ light and dark modes.
struct CardContainer<Content: View>: View {
    let padding: CGFloat
    let content: Content

    init(padding: CGFloat = 14, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(NSColor.separatorColor).opacity(0.6), lineWidth: 1)
            )
    }
}

/// Primary/Secondary macOS 11+ button style (avoids macOS 12+ `.borderedProminent`).
struct AsrActionButton: View {
    enum Kind {
        case primary
        case destructive
        case secondary
    }

    let title: String
    let systemImage: String?
    let kind: Kind
    let disabled: Bool
    let action: () -> Void

    init(
        _ title: String,
        systemImage: String? = nil,
        kind: Kind = .secondary,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.kind = kind
        self.disabled = disabled
        self.action = action
    }

    private var bgColor: Color {
        if disabled {
            return Color(NSColor.disabledControlTextColor).opacity(0.2)
        }
        switch kind {
        case .primary: return Color.accentColor
        case .destructive: return Color.red
        case .secondary: return Color(NSColor.controlColor)
        }
    }

    private var fgColor: Color {
        if disabled {
            return Color(NSColor.disabledControlTextColor)
        }
        switch kind {
        case .primary, .destructive: return .white
        case .secondary: return Color(NSColor.labelColor)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let img = systemImage {
                    Image(systemName: img)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundColor(fgColor)
            .background(bgColor)
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(
                        kind == .secondary ? Color(NSColor.separatorColor).opacity(0.8) : Color.clear,
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(disabled)
    }
}

struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14))
            .cornerRadius(5)
    }
}

struct CapacityUsageBar: View {
    let usedBytes: Int64
    let capacityBytes: Int64
    let tint: Color

    private var fraction: CGFloat {
        guard capacityBytes > 0 else { return 0 }
        return CGFloat(min(1.0, max(0.0, Double(usedBytes) / Double(capacityBytes))))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(NSColor.separatorColor).opacity(0.35))
                RoundedRectangle(cornerRadius: 3)
                    .fill(tint)
                    .frame(width: max(2, geo.size.width * fraction))
            }
        }
        .frame(height: 6)
    }
}
