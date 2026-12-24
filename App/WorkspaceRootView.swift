import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

/// The app's sections, in the Mac's sidebar and the iPhone's menu.
enum WorkspaceTab: String, CaseIterable, Identifiable {
    case chat, todos, notes
    #if os(macOS)
    case meetings
    #endif
    case pomodoro, stats, bots
    var id: String { rawValue }
    var title: String {
        switch self {
        #if os(macOS)
        case .meetings: return "Meetings"
        #endif
        case .chat: return "Chats"
        case .todos: return "Aufgaben"
        case .notes: return "Notizen"
        case .pomodoro: return "Pomodoro"
        case .stats: return "Statistik"
        case .bots: return "Bots"
        }
    }
    var icon: String {
        switch self {
        #if os(macOS)
        case .meetings: return "waveform"
        #endif
        case .chat: return "text.bubble"
        case .todos: return "checklist"
        case .notes: return "note.text"
        case .pomodoro: return "timer"
        case .stats: return "chart.bar.xaxis"
        case .bots: return "person.2"
        }
    }
}

#if os(macOS)
/// The Mac's window: one sidebar with search, sections and the open section's list, and the section beside it.
struct WorkspaceRootView<Settings: View>: View {
    @ObservedObject var model: WorkspaceModel
    @Binding var tab: WorkspaceTab
    var connectionName: String?
    @ViewBuilder var settings: () -> Settings
    @Binding var showSettings: Bool
    @Binding var showHermesScreen: Bool
    var openSettingsWindow: (() -> Void)?
    /// Settings ▸ Fokus, the one home of the rhythm.
    var openPomodoroSettings: (() -> Void)? = nil
    @StateObject private var ui = WorkspaceUI()
    @AppStorage(ColumnWidth.sidebar.key) private var sidebarWidth = ColumnWidth.sidebar.standard
    @State private var windowWidth = 1200.0
    private var shownSidebar: Double { ColumnWidth.fitting(sidebarWidth, in: ColumnWidth.sidebar.range, available: windowWidth) }

    private func openSettings() {
        if let openSettingsWindow { openSettingsWindow() } else { showSettings = true }
    }

    var body: some View {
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
        .background(Theme.background)
        .workspaceColorScheme()
        .tint(Theme.accentLight)
        .sheet(isPresented: $showSettings) { settings() }
        // The sidebar search spans every section, so it survives a change of section.
        .onChange(of: tab) { _, next in if next != .chat { showHermesScreen = false } }
        .onChange(of: ui.requestedTab) { _, requested in
            guard let requested else { return }
            tab = requested
            ui.requestedTab = nil
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .chat: ChatTab(model: model, ui: ui, liveScreen: $showHermesScreen)
        case .todos: TodosTab(model: model, ui: ui)
        case .notes: NotesTab(model: model, ui: ui)
        case .meetings: model.meetingsPane?(.content, ui.search) ?? AnyView(EmptyView())
        case .pomodoro: PomodoroTab(model: model, ui: ui, openSettings: openPomodoroSettings)
        case .bots: BotsTab(center: model.botCenter, model: model) { tab = .chat }
        case .stats: StatsTab(model: model, ui: ui)
        }
    }
}
#endif
