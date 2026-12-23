import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

/// Screen-wide UI state shared by the header, the floating tab bar and the tabs:
/// the search text, the "new" button and whether a detail screen (chat, note) is open.
@MainActor
final class WorkspaceUI: ObservableObject {
    @Published var search = ""
    @Published var searching = false
    /// Bumped by the round "new" button; the visible tab reacts (new chat, new todo, new note…).
    @Published var composeCount = 0
    /// True while a chat or note is open full screen; the tab bar steps aside.
    @Published var inDetail = false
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
        case .bots: return "plus"
        #endif
        case .chat, .notes: return "square.and.pencil"
        case .todos: return "plus"
        default: return nil
        }
    }
    var composeTitle: String {
        switch self {
        #if os(macOS)
        case .meetings: return "Neues Meeting"
        case .bots: return "Neuer Bot"
        #endif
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

/// iPhone: the big title row with status and a round search button. Mac: the pane's top bar with the filters on the right.
struct TabHeader<Chips: View>: View {
    @ObservedObject var ui: WorkspaceUI
    @ObservedObject var model: WorkspaceModel
    var tab: WorkspaceTab
    var connectionName: String?
    var onSettings: () -> Void
    @ViewBuilder var chips: () -> Chips
    @FocusState private var searchFocused: Bool

    var body: some View {
        #if os(macOS)
        // Search, "new" and the connection live in the sidebar.
        WorkspacePaneHeader(title: tab.title, leading: { EmptyView() }, actions: chips)
        #else
        VStack(alignment: .leading, spacing: 14) {
            if ui.searching { searchField }
            else { titleRow }
            chips()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .animation(.snappy(duration: 0.25), value: ui.searching)
        #endif
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tab.title)
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.text)
                status
            }
            Spacer()
            GlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    #if os(iOS)
                    GlassIconButton(icon: "gearshape", label: "Einstellungen", size: 44, action: onSettings)
                    #endif
                    if tab.searchable {
                        GlassIconButton(icon: "magnifyingglass", label: "Suchen", size: 44) {
                            ui.searching = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { searchFocused = true }
                        }
                        .keyboardShortcut("f", modifiers: .command)
                    }
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        let busy = model.snapshot.threads.contains(where: \.isStreaming)
        HStack(spacing: 6) {
            if !model.connected {
                ProgressView().controlSize(.mini).tint(Theme.soft)
                Text("Suche deinen Mac…")
            } else if busy {
                AppMark(size: 16, busy: true)
                Text("Keramik schreibt…")
            } else {
                Circle().fill(Theme.green).frame(width: 7, height: 7)
                Text(connectionName ?? "Verbunden")
            }
        }
        .font(.ui(13))
        .foregroundStyle(Theme.soft)
        .lineLimit(1)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.soft)
                TextField(tab.searchPrompt, text: $ui.search)
                    .textFieldStyle(.plain)
                    .font(.ui(16))
                    .focused($searchFocused)
                    .submitLabel(.search)
                if !ui.search.isEmpty {
                    Button { ui.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.soft) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 56)
            .glassCapsule()
            Button("Fertig") { ui.endSearch() }
                .font(.ui(15).weight(.semibold))
                .foregroundStyle(Theme.accentLight)
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.top, 6)
    }
}

/// A filter: a glass chip on the iPhone, a compact segment in the Mac's top bar.
struct FilterChip: View {
    var title: String
    var selected = false
    var icon: String? = nil
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 12, weight: iOS ? .semibold : .regular)) }
                Text(title).font(.ui(iOS ? 15 : 13)).lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(selected ? Theme.text : iOS ? Theme.text.opacity(0.75) : Theme.soft)
            .padding(.horizontal, iOS ? 18 : 10)
            .frame(height: iOS ? 42 : 28)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        #if os(iOS)
        .glassCapsule(tint: selected ? Theme.blue.opacity(0.55) : nil)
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

#if os(iOS)
/// The floating tab bar: Liquid Glass capsule with outline icons (filled and blue when selected),
/// and a round glass "new" button beside it, like T3 Code.
struct FloatingTabBar: View {
    @Binding var tab: WorkspaceTab
    @ObservedObject var ui: WorkspaceUI
    @Namespace private var selection
    private let composeSize: CGFloat = 54

    var body: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    ForEach(WorkspaceTab.allCases) { item in
                        Button {
                            tab = item
                        } label: {
                            ZStack {
                                if tab == item {
                                    Capsule().fill(Color.white.opacity(0.14)).matchedGeometryEffect(id: "selected", in: selection)
                                }
                                Image(systemName: tab == item ? item.selectedIcon : item.icon)
                                    .font(.system(size: 19, weight: .medium))
                                    .foregroundStyle(tab == item ? Theme.accentLight : .white)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(tab == item ? .isSelected : [])
                    }
                }
                .padding(5)
                .glassCapsule()
                .animation(.snappy(duration: 0.25), value: tab)

                // Keep the tab positions fixed even on screens without a compose action.
                Color.clear
                    .frame(width: composeSize, height: composeSize)
                    .accessibilityHidden(true)
                    .overlay {
                        if let icon = tab.composeIcon {
                            GlassIconButton(icon: icon, label: tab.composeTitle, size: composeSize,
                                            tint: Theme.blue.opacity(0.65)) {
                                ui.composeCount += 1
                            }
                        }
                    }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }
}

#endif
