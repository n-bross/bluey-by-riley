import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

/// The app's mark: a path that forks. Everything you hand it gets sent the right way. Pulses while it's working.
struct AppMark: View {
    var size: CGFloat = 32
    var busy = false

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Theme.accent)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundStyle(.white)
                    .symbolEffect(.pulse, options: .repeating, isActive: busy)
            }
            .accessibilityHidden(true)
    }
}

/// Colors and small styles used across the workspace screens: neutral surfaces with one blue, like T3 Code.
/// The Mac follows the light or dark appearance; the iPhone screens are always dark.
enum Theme {
    private static func pair(_ light: UInt32, _ dark: UInt32, _ lightAlpha: Double = 1, _ darkAlpha: Double = 1) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let c = Palette.rgb(isDark ? dark : light)
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: isDark ? darkAlpha : lightAlpha)
        })
        #else
        Color(hex: dark, opacity: darkAlpha)
        #endif
    }

    static let background = pair(0xFCFCFC, Palette.workspaceCanvas)
    /// Sidebars.
    static let panel = pair(0xF9F9FA, Palette.workspaceSidebar)
    /// White cards, the composer, the selected sidebar row.
    static let raised = pair(0xFFFFFF, Palette.workspaceRaised)
    /// Controls and quiet boxes on the canvas.
    static let surface = pair(0xF4F4F5, Palette.workspaceSurface)
    static let text = pair(0x18181B, Palette.workspaceText)
    static let soft = pair(0x71717A, Palette.workspaceMuted)
    static let card = pair(0x000000, 0xFFFFFF, 0.04, 0.06)
    static let cardStrong = pair(0x000000, 0xFFFFFF, 0.08, 0.11)
    static let line = pair(0xE4E4E7, Palette.workspaceEdge)
    /// Fill of a primary button or a selection dot; text on it is white.
    static let accent = pair(0x1B4ED8, 0x346BF1)
    /// Links, icons and selected text.
    static let accentLight = pair(0x1B4ED8, 0x8FB0FF)
    static let green = pair(0x047857, 0x34D399)
    static let peach = pair(0xB45309, 0xFFB38A)
    static let red = pair(0xDC2626, 0xF87171)
    /// Stop and record buttons; text on it is white.
    static let redFill = pair(0xE5484D, 0xE5484D)
    static let yellow = pair(0xB7791F, 0xFBBF24)
    static let blue = accent
}

struct SectionLabel: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.ui(12).weight(.medium))
            .foregroundStyle(Theme.soft)
    }
}

struct CardBackground: ViewModifier {
    var padding: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line).allowsHitTesting(false) }
    }
}

extension View {
    func card(padding: CGFloat = 14) -> some View { modifier(CardBackground(padding: padding)) }
}

/// A quiet empty state.
struct WorkspaceEmptyState: View {
    var title: String
    var subtitle: String
    var symbol: String? = nil
    var body: some View {
        VStack(spacing: 14) {
            if let symbol { Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(Theme.soft) }
            else { AppMark(size: 48) }
            Text(title).font(.heading(22)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
            Text(subtitle).font(.ui(14)).foregroundStyle(Theme.soft).multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}


extension View {
    /// Keeps lists and forms at a comfortable reading width in a wide Mac window.
    @ViewBuilder func workspaceColumn() -> some View {
        #if os(macOS)
        frame(maxWidth: MacChrome.contentWidth + 32).frame(maxWidth: .infinity)
        #else
        self
        #endif
    }

    /// The iPhone workspace is always dark; the Mac follows Settings ▸ Allgemein ▸ Erscheinungsbild.
    @ViewBuilder func workspaceColorScheme() -> some View {
        #if os(iOS)
        preferredColorScheme(.dark)
        #else
        self
        #endif
    }
}

#if os(macOS)
enum MacChrome {
    /// Height of the window's top bar; the traffic lights sit in the middle of it.
    static let barHeight: CGFloat = 52
    /// Reading width of chats, todos and settings.
    static let contentWidth: CGFloat = 736
}

private struct PaneLeadingInsetKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
    /// Room for the traffic lights and the sidebar button while the sidebar is hidden.
    var paneLeadingInset: CGFloat {
        get { self[PaneLeadingInsetKey.self] }
        set { self[PaneLeadingInsetKey.self] = newValue }
    }
}

/// The top bar of a pane: "Bereich / Titel" on the left, actions on the right.
struct WorkspacePaneHeader<Leading: View, Actions: View>: View {
    var section: String? = nil
    let title: String
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var actions: () -> Actions
    @Environment(\.paneLeadingInset) private var leadingInset

    var body: some View {
        HStack(spacing: 8) {
            leading()
            if let section {
                Text(section).foregroundStyle(Theme.soft).fixedSize()
                Text("/").foregroundStyle(Theme.soft.opacity(0.6))
            }
            Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            actions()
        }
        .font(.ui(14))
        .foregroundStyle(Theme.text)
        .padding(.leading, 20 + leadingInset)
        .padding(.trailing, 14)
        .frame(height: MacChrome.barHeight)
    }
}

/// A square icon button in a top bar or the sidebar.
struct PaneIconButton: View {
    let title: String
    let symbol: String
    var selected = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(selected ? Theme.text : Theme.soft)
                .frame(width: 28, height: 28)
                .background(selected || hovering ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
