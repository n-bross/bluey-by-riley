import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

enum WorkspaceTab: String, CaseIterable, Identifiable {
    case chat, todos, notes
    #if os(macOS)
    case meetings
    #endif
    case pomodoro, stats
    #if os(macOS)
    case bots
    #endif
    var id: String { rawValue }
    var title: String {
        switch self {
        #if os(macOS)
        case .meetings: return "Meetings"
        case .bots: return "Bots"
        #endif
        case .chat: return "Chat"
        case .todos: return "Aufgaben"
        case .notes: return "Notizen"
        case .pomodoro: return "Pomodoro"
        case .stats: return "Statistik"
        }
    }
    var icon: String {
        switch self {
        #if os(macOS)
        case .meetings: return "waveform"
        case .bots: return "person.2"
        #endif
        case .chat: return "text.bubble"
        case .todos: return "checklist"
        case .notes: return "note.text"
        case .pomodoro: return "timer"
        case .stats: return "chart.bar.xaxis"
        }
    }
    var selectedIcon: String {
        switch self {
        #if os(macOS)
        case .meetings: return "waveform"
        case .bots: return "person.2.fill"
        #endif
        case .chat: return "text.bubble.fill"
        case .todos: return "checklist.checked"
        case .notes: return "note.text"
        case .pomodoro: return "timer"
        case .stats: return "chart.bar.xaxis"
        }
    }
}

/// What every tab header needs from the root.
struct HeaderInfo {
    var connectionName: String?
    var onSettings: () -> Void
    /// Mac: the Pomodoro tab's settings button opens Settings ▸ Fokus, the one home of the rhythm.
    var onPomodoroSettings: (() -> Void)? = nil
}

/// The Keramik app: chat, tasks, notes, pomodoro and statistics.
/// iPhone: large titles and a floating tab bar. Mac: one sidebar with search, sections and the open section's list.
struct WorkspaceRootView<Settings: View>: View {
    @ObservedObject var model: WorkspaceModel
    @Binding var tab: WorkspaceTab
    var connectionName: String?
    @ViewBuilder var settings: () -> Settings
    @Binding var showSettings: Bool
    #if os(macOS)
    @Binding var showHermesScreen: Bool
    var openSettingsWindow: (() -> Void)?
    var openPomodoroSettings: (() -> Void)? = nil
    #endif
    @StateObject private var ui = WorkspaceUI()
    #if os(iOS)
    @State private var keyboardVisible = false
    #endif

    private var info: HeaderInfo {
        #if os(macOS)
        HeaderInfo(connectionName: connectionName, onSettings: openSettings, onPomodoroSettings: openPomodoroSettings)
        #else
        HeaderInfo(connectionName: connectionName, onSettings: openSettings)
        #endif
    }

    private func openSettings() {
        #if os(macOS)
        if let openSettingsWindow { openSettingsWindow(); return }
        #endif
        showSettings = true
    }

    #if os(macOS)
    @AppStorage(ColumnWidth.sidebar.key) private var sidebarWidth = ColumnWidth.sidebar.standard
    @State private var windowWidth = 1200.0
    private var shownSidebar: Double { ColumnWidth.fitting(sidebarWidth, in: ColumnWidth.sidebar.range, available: windowWidth) }
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !ui.inDetail && !keyboardVisible {
                        FloatingTabBar(tab: $tab, ui: ui)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.25), value: ui.inDetail)
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                    keyboardVisible = true
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                    keyboardVisible = false
                }
            #else
            HStack(spacing: 0) {
                if ui.sidebarVisible {
                    MacSidebar(model: model, ui: ui, tab: $tab, connectionName: connectionName, openSettings: openSettings)
                        .frame(width: shownSidebar)
                    ColumnDivider(title: "Breite der Seitenleiste", shown: shownSidebar, width: $sidebarWidth,
                                  standard: ColumnWidth.sidebar.standard, range: ColumnWidth.sidebar.range, available: windowWidth)
                }
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.paneLeadingInset, ui.sidebarVisible ? 0 : 104)
            }
            .onGeometryChange(for: Double.self) { $0.size.width } action: { windowWidth = $0 }
            .overlay(alignment: .topLeading) {
                if !ui.sidebarVisible { MacSidebarToggle(ui: ui).padding(.leading, 80).frame(height: MacChrome.barHeight) }
            }
            .background { MacShortcuts(ui: ui, tab: $tab) }
            .onChange(of: ui.composeCount) { _, _ in
                if tab == .meetings { model.newMeeting?() }
                if tab == .bots { model.botCenter.creating = model.botCenter.canChange }
            }
            .ignoresSafeArea(edges: .top)
            #endif
        }
        .background(Theme.background)
        .workspaceColorScheme()
        .tint(Theme.accentLight)
        .sheet(isPresented: $showSettings) { settings() }
        .onChange(of: tab) { _, next in
            #if os(macOS)
            // The sidebar search spans every section, so it survives a change of section.
            if next != .chat { showHermesScreen = false }
            #else
            ui.endSearch()
            #endif
            ui.inDetail = false
        }
        .onChange(of: ui.requestedTab) { _, requested in
            guard let requested else { return }
            tab = requested
            ui.requestedTab = nil
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .chat:
            #if os(macOS)
            ChatTab(model: model, ui: ui, info: info, liveScreen: $showHermesScreen)
            #else
            ChatTab(model: model, ui: ui, info: info)
            #endif
        case .todos: TodosTab(model: model, ui: ui, info: info)
        case .notes: NotesTab(model: model, ui: ui, info: info)
        #if os(macOS)
        case .meetings: model.meetingsPane?(.content, ui.search) ?? AnyView(EmptyView())
        #endif
        case .pomodoro: PomodoroTab(model: model, ui: ui, info: info)
        #if os(macOS)
        case .bots:
            BotsTab(center: model.botCenter, model: model) { tab = .chat }
        #endif
        case .stats: StatsTab(model: model, ui: ui, info: info)
        }
    }
}
