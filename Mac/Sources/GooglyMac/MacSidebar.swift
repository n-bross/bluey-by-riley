import SwiftUI
import GooglyShared

/// The workspace's one sidebar: a search over everything, the sections, and below them the list that
/// belongs to the open section (chats, notes or meetings). While searching, the list shows all matches.
struct MacSidebar: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var ui: WorkspaceUI
    @Binding var tab: WorkspaceTab
    var connectionName: String?
    var openSettings: () -> Void
    @State private var modelFilter: String?
    @State private var noteFilter: NoteFilter = .all
    @FocusState private var searchFocused: Bool

    enum NoteFilter: String, CaseIterable {
        case all = "Alle Notizen", handwriting = "Mit Handschrift", pinned = "Angeheftet"
    }

    private var searching: Bool { ui.search.contains { $0 != " " } }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            searchRow
            sections.padding(.horizontal, 8).padding(.bottom, 6)
            if tab == .meetings, let meetings = model.meetingsPane {
                meetings(.list, ui.search).frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if searching { results }
                        else if tab == .notes { noteList }
                        else if tab == .bots { MacBotList(center: model.botCenter) }
                        else { chatList }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
                .frame(maxHeight: .infinity)
            }
            footer
        }
        .background(Theme.panel)
        .onChange(of: ui.focusSearchCount) { _, _ in searchFocused = true }
        .onAppear { if ui.focusSearchCount > 0, ui.searching { searchFocused = true } }
    }

    // MARK: Top

    private var topBar: some View {
        HStack(spacing: 8) {
            MacSidebarToggle(ui: ui)
            AppMark(size: 18)
            Text("Keramik").font(.ui(14).weight(.semibold)).foregroundStyle(Theme.text)
            Spacer(minLength: 0)
        }
        .padding(.leading, 80)  // clears the traffic lights
        .frame(height: MacChrome.barHeight)
    }

    private var searchRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Theme.soft)
            TextField("Suchen", text: $ui.search)
                .textFieldStyle(.plain)
                .font(.ui(14))
                .focused($searchFocused)
                .onExitCommand { ui.endSearch(); searchFocused = false }
                .accessibilityLabel("Chats, Aufgaben und Notizen durchsuchen")
            if !ui.search.isEmpty {
                PaneIconButton(title: "Suche leeren", symbol: "xmark.circle.fill") { ui.endSearch() }
            } else {
                filterMenu
                if tab != .bots {  // its list ends with "Neuer Bot"
                    PaneIconButton(title: "\(tab.composeTitle) (⌘N)", symbol: tab == .todos ? "plus" : "square.and.pencil", action: compose)
                }
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .frame(height: 40)
    }

    private func compose() {
        if tab.composeIcon == nil { tab = .chat }
        ui.composeCount += 1
    }

    @ViewBuilder private var filterMenu: some View {
        if tab == .notes {
            filterMenu(active: noteFilter != .all) {
                ForEach(NoteFilter.allCases, id: \.self) { value in
                    Toggle(value.rawValue, isOn: Binding(get: { noteFilter == value }, set: { _ in noteFilter = value }))
                }
            }
        } else if tab != .meetings && tab != .bots {
            let used = Array(Set(model.snapshot.visibleThreads.map(\.model))).sorted()
            if used.count > 1 {
                filterMenu(active: modelFilter != nil) {
                    Toggle("Alle Modelle", isOn: Binding(get: { modelFilter == nil }, set: { _ in modelFilter = nil }))
                    ForEach(used, id: \.self) { id in
                        Toggle(model.modelName(id), isOn: Binding(get: { modelFilter == id }, set: { _ in modelFilter = id }))
                    }
                }
            }
        }
    }

    private func filterMenu(active: Bool, @ViewBuilder items: () -> some View) -> some View {
        Menu(content: items) {
            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 14))
                .foregroundStyle(active ? Theme.accentLight : Theme.soft)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Liste filtern").accessibilityLabel("Liste filtern")
    }

    // MARK: Sections

    private var sections: some View {
        VStack(spacing: 1) {
            section(.chat, detail: model.snapshot.threads.contains(where: \.isStreaming) ? "schreibt …" : nil, live: true)
            let open = model.snapshot.visibleTodos.lazy.filter { !$0.done }.count
            section(.todos, detail: open > 0 ? "\(open)" : nil)
            section(.notes)
            if model.meetingsPane != nil {
                section(.meetings, detail: model.huion.recordingStartedAt == nil ? nil : "läuft", live: true)
            }
            if model.pomodoro.phase == .idle { section(.pomodoro) }
            else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    section(.pomodoro, detail: FocusSession.clock(model.pomodoro.remaining(at: context.date)), live: !model.pomodoro.isPaused)
                }
            }
            section(.bots)
        }
    }

    private func section(_ item: WorkspaceTab, detail: String? = nil, live: Bool = false) -> some View {
        SidebarRow(selected: tab == item) { tab = item } content: {
            HStack(spacing: 9) {
                Image(systemName: item.icon).font(.system(size: 13)).foregroundStyle(tab == item ? Theme.text : Theme.soft).frame(width: 18)
                Text(item == .chat ? "Chats" : item.title).font(.ui(13.5).weight(tab == item ? .medium : .regular)).foregroundStyle(Theme.text)
                Spacer(minLength: 4)
                if let detail {
                    Text(detail).font(.ui(12)).monospacedDigit().foregroundStyle(live ? Theme.accentLight : Theme.soft)
                }
            }
            .frame(height: 30)
        }
        .accessibilityAddTraits(tab == item ? .isSelected : [])
    }

    // MARK: Lists

    @ViewBuilder private var chatList: some View {
        let threads = model.snapshot.visibleThreads.filter { modelFilter == nil || $0.model == modelFilter }
        heading("Chats")
        if threads.isEmpty { hint("Noch keine Chats. ⌘N legt einen an.") }
        ForEach(threads) { chatRow($0) }
    }

    @ViewBuilder private var noteList: some View {
        let notes = model.snapshot.visibleNotes.filter { noteFilter == .all || (noteFilter == .pinned ? $0.pinned : $0.hasDrawing) }
        heading(noteFilter == .all ? "Notizen" : noteFilter.rawValue)
        if notes.isEmpty { hint(noteFilter == .all ? "Noch keine Notizen. ⌘N legt eine an." : "Hier ist nichts.") }
        ForEach(notes) { noteRow($0) }
    }

    /// Everything that matches the search, whatever section is open.
    @ViewBuilder private var results: some View {
        let todos = model.snapshot.visibleTodos.filter { ui.matches($0.title, $0.notes) }
        let notes = model.snapshot.visibleNotes.filter { ui.matches($0.title, $0.body) }
        let threads = model.snapshot.visibleThreads.filter {
            ui.matches($0.title, $0.messages.suffix(20).map(\.text).joined(separator: " "))
        }
        let bots = model.bots.filter { ui.matches($0.name, $0.about ?? "") }
        if todos.isEmpty && notes.isEmpty && threads.isEmpty && bots.isEmpty { hint("Nichts gefunden. Versuch ein anderes Wort.") }
        if !todos.isEmpty {
            heading("Todos")
            ForEach(todos) { todo in
                SidebarRow { tab = .todos } content: {
                    HStack(spacing: 8) {
                        Image(systemName: todo.done ? "checkmark.circle.fill" : "circle").font(.system(size: 12))
                            .foregroundStyle(todo.done ? Theme.green : Theme.soft)
                        Text(todo.title).font(.ui(13.5)).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 30)
                }
            }
        }
        if !notes.isEmpty {
            heading("Notizen")
            ForEach(notes) { noteRow($0) }
        }
        if !threads.isEmpty {
            heading("Chats")
            ForEach(threads) { chatRow($0) }
        }
        if !bots.isEmpty {
            heading("Bots")
            ForEach(bots) { bot in MacBotRow(bot: bot) { model.botCenter.selected = bot.id; tab = .bots } }
        }
        if model.meetingsPane != nil {
            SidebarRow { tab = .meetings } content: {
                Label("In Meetings suchen", systemImage: "waveform").font(.ui(13)).foregroundStyle(Theme.accentLight)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            }
            .padding(.top, 6)
        }
    }

    private func heading(_ title: String) -> some View {
        SectionLabel(title).padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.ui(12.5)).foregroundStyle(Theme.soft).padding(.horizontal, 10).padding(.vertical, 4)
    }

    /// One line without the Markdown signs.
    static func plain(_ text: String) -> String {
        text.prefix(160).filter { !"*#`".contains($0) }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func chatRow(_ thread: ChatThread) -> some View {
        SidebarRow(selected: tab == .chat && model.selectedWorkspaceThread == thread.id) {
            model.selectedWorkspaceThread = thread.id
            tab = .chat
        } content: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    ChatPartnerIcon(model: thread.model, bots: model.bots, size: HermesBot.id(in: thread.model) == nil ? 14 : 18)
                        .frame(width: 14, height: 14)
                    Text(thread.hermesOptions?.model ?? model.modelName(thread.model)).lineLimit(1)
                    Spacer(minLength: 4)
                    if thread.isStreaming {
                        ProgressView().controlSize(.mini)
                        Text("Schreibt").foregroundStyle(Theme.accentLight)
                    } else if thread.messages.last?.status == .failed {
                        Label("Fehler", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.peach)
                    } else { Text(RelativeAge.short(thread.updatedAt)).monospacedDigit() }
                }
                .font(.ui(12)).foregroundStyle(Theme.soft)
                Text(thread.title).font(.ui(13.5).weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                if let last = thread.messages.last(where: { !$0.text.isEmpty }) {
                    Text(Self.plain(last.text))
                        .font(.ui(12)).foregroundStyle(Theme.soft).lineLimit(1)
                }
            }
            .padding(.vertical, 8)
        }
        .contextMenu {
            Button(role: .destructive) {
                if model.selectedWorkspaceThread == thread.id { model.selectedWorkspaceThread = nil }
                model.delete(thread)
            } label: { Label("Löschen", systemImage: "trash") }
        }
    }

    private func noteRow(_ note: NoteItem) -> some View {
        SidebarRow(selected: tab == .notes && ui.selectedNote == note.id) {
            ui.openNote(note.id)
            tab = .notes
        } content: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: note.hasDrawing ? "scribble" : "note.text")
                    if let video = note.drawing?.videoTimeRange { Text("Video \(InkDrawing.formatVideoTime(video.start))") }
                    else { Text(note.hasDrawing ? "Handschrift" : "Notiz") }
                    Spacer(minLength: 4)
                    if note.hubNoteID != nil { Image(systemName: "checkmark.icloud").help("Mit dem Keramik Hub synchronisiert") }
                    if note.pinned { Image(systemName: "pin.fill").foregroundStyle(Theme.yellow) }
                    Text(RelativeAge.short(note.updatedAt)).monospacedDigit()
                }
                .font(.ui(12)).foregroundStyle(Theme.soft)
                Text(note.displayTitle).font(.ui(13.5).weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                Text(NotesTab.preview(note)).font(.ui(12)).foregroundStyle(Theme.soft).lineLimit(1)
            }
            .padding(.vertical, 8)
        }
        .contextMenu {
            Button { var n = note; n.pinned.toggle(); model.update(n) } label: {
                Label(note.pinned ? "Lösen" : "Anheften", systemImage: "pin")
            }
            Button(role: .destructive) {
                if ui.selectedNote == note.id { ui.selectedNote = nil }
                model.delete(note)
            } label: { Label("Löschen", systemImage: "trash") }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 6) {
            PaneIconButton(title: "Einstellungen (⌘,)", symbol: "gearshape", action: openSettings)
            PaneIconButton(title: "Statistik", symbol: WorkspaceTab.stats.icon, selected: tab == .stats) { tab = .stats }
            Spacer(minLength: 6)
            if let connectionName {
                HStack(spacing: 5) {
                    Circle().fill(Theme.green).frame(width: 6, height: 6)
                    Text(connectionName).font(.ui(12)).foregroundStyle(Theme.soft).lineLimit(1)
                }
                .help("Verbunden mit \(connectionName)")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .frame(height: 48)
    }
}

/// Hermes and its bots, below the sections.
private struct MacBotList: View {
    @ObservedObject var center: BotCenter

    var body: some View {
        SectionLabel("Bots").padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
        ForEach(center.all) { bot in MacBotRow(bot: bot, selected: center.selected == bot.id) { center.selected = bot.id } }
        if center.hasHub, center.canChange {
            SidebarRow { center.creating = true } content: {
                Label("Neuer Bot", systemImage: "plus").font(.ui(13)).foregroundStyle(Theme.accentLight).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            }
            .help("Neuer Bot (⌘N)")
        }
    }
}

private struct MacBotRow: View {
    var bot: HermesBot
    var selected = false
    var action: () -> Void

    var body: some View {
        SidebarRow(selected: selected, action: action) {
            HStack(spacing: 10) {
                BotAvatar(bot: bot, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(bot.name).font(.ui(13.5).weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(bot.about ?? "Noch ohne Beschreibung").font(.ui(12)).foregroundStyle(Theme.soft).lineLimit(1)
                }
            }
            .padding(.vertical, 7)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One clickable row: a white card while selected, a soft fill under the pointer.
struct SidebarRow<Content: View>: View {
    var selected = false
    var action: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content()
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                    if selected { shape.fill(Theme.raised).overlay(shape.strokeBorder(Theme.line)) }
                    else if hovering { shape.fill(Theme.card) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct MacSidebarToggle: View {
    @ObservedObject var ui: WorkspaceUI
    var body: some View {
        PaneIconButton(title: ui.sidebarVisible ? "Seitenleiste ausblenden (⌘B)" : "Seitenleiste einblenden (⌘B)",
                       symbol: "sidebar.left") { ui.sidebarVisible.toggle() }
    }
}

/// Keyboard shortcuts that work in every section, whether or not the sidebar is visible.
struct MacShortcuts: View {
    @ObservedObject var ui: WorkspaceUI
    @Binding var tab: WorkspaceTab
    var body: some View {
        Group {
            Button("Neu") {
                if tab.composeIcon == nil { tab = .chat }
                ui.composeCount += 1
            }.keyboardShortcut("n", modifiers: .command)
            Button("Suchen") {
                ui.sidebarVisible = true
                ui.searching = true
                ui.focusSearchCount += 1
            }.keyboardShortcut("f", modifiers: .command)
            Button("Seitenleiste") { ui.sidebarVisible.toggle() }.keyboardShortcut("b", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}
