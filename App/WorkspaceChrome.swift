import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

/// UI state the sections share: the search text, the "new" button and who should be shown next.
@MainActor
final class WorkspaceUI: ObservableObject {
    @Published var search = ""
    @Published var searching = false
    /// Bumped by the "new" button; the visible section reacts (new chat, new task, new note…).
    @Published var composeCount = 0
    #if os(iOS)
    /// The menu on the left is open.
    @Published var menu = false
    #endif
    /// A tab asks to show another one (e.g. a todo starts a pomodoro).
    @Published var requestedTab: WorkspaceTab?
    /// A task shows the chat Hermes works on it in.
    @Published var requestedChat: UUID?

    #if os(macOS)
    /// The one sidebar on the Mac.
    @Published var sidebarVisible = UserDefaults.standard.object(forKey: "workspaceSidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sidebarVisible, forKey: "workspaceSidebar") }
    }
    /// Bumped by ⌘F to put the cursor into the sidebar's search field.
    @Published var focusSearchCount = 0
    @Published var selectedNote: UUID?
    /// A note that was just created: its title gets the cursor.
    @Published var newNote: UUID?

    func openNote(_ id: UUID, new: Bool = false) {
        newNote = new ? id : nil
        selectedNote = id
    }
    #endif

    func endSearch() { search = ""; searching = false }

    /// Matches every word of the search, case and accent insensitive.
    func matches(_ texts: String...) -> Bool {
        let words = search.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return true }
        let haystack = texts.joined(separator: " ")
        return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

extension WorkspaceTab {
    var searchable: Bool { self == .chat || self == .todos || self == .notes }
    var composeIcon: String? {
        switch self {
        #if os(macOS)
        case .meetings: return "stopwatch"
        #endif
        case .chat, .notes: return "square.and.pencil"
        case .todos, .bots: return "plus"
        default: return nil
        }
    }
    var composeTitle: String {
        switch self {
        #if os(macOS)
        case .meetings: return "Neues Meeting"
        #endif
        case .bots: return "Neuer Bot"
        case .todos: return "Neue Aufgabe"
        case .notes: return "Neue Notiz"
        default: return "Neuer Chat"
        }
    }
    var searchPrompt: String {
        switch self {
        case .chat: return "Chats durchsuchen"
        case .todos: return "Aufgaben durchsuchen"
        case .notes: return "Notizen durchsuchen"
        default: return "Suchen"
        }
    }
}

/// The top of a section. iPhone: menu, big title, search and filters. Mac: the pane's bar with the filters on the right
/// (search and "new" live in its sidebar).
struct TabHeader<Chips: View>: View {
    @ObservedObject var ui: WorkspaceUI
    var tab: WorkspaceTab
    @ViewBuilder var chips: () -> Chips

    var body: some View {
        #if os(macOS)
        WorkspacePaneHeader(title: tab.title, leading: { EmptyView() }, actions: chips)
        #else
        VStack(alignment: .leading, spacing: 0) {
            T3Header(title: tab.title, openDrawer: { ui.menu = true }) { EmptyView() }
            if tab.searchable { T3SearchField(text: $ui.search, placeholder: tab.searchPrompt).padding(.bottom, 8) }
            chips()
        }
        #endif
    }
}

/// A filter: a chip on the iPhone, a compact segment in the Mac's top bar.
struct FilterChip: View {
    var title: String
    var selected = false
    var icon: String? = nil
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 12, weight: iOS ? .semibold : .regular)) }
                Text(title).font(.ui(13)).lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(selected ? Theme.text : Theme.soft)
            .padding(.horizontal, iOS ? 14 : 10)
            .frame(height: iOS ? 34 : 28)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        #if os(iOS)
        .background(selected ? Theme.cardStrong : Theme.panel, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line))
        #else
        .background(selected ? Theme.cardStrong : .clear, in: RoundedRectangle(cornerRadius: 6))
        #endif
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    #if os(iOS)
    private let iOS = true
    #else
    private let iOS = false
    #endif
}

/// Compact ages like "2m", "5h", "1d".
enum RelativeAge {
    static func short(_ date: Date) -> String {
        let s = max(0, Date().timeIntervalSince(date))
        if s < 60 { return "jetzt" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        if s < 86400 * 7 { return "\(Int(s / 86400))d" }
        return "\(Int(s / (86400 * 7)))w"
    }
}
