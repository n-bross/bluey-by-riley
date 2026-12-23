import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

/// Your tasks, ADHD-friendly: write one down, Hermes says who does it, you say go. What's left for you comes with a
/// first step and a realistic (×3) estimate.
struct TodosTab: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var ui: WorkspaceUI
    var info: HeaderInfo
    @State private var newTitle = ""
    @State private var filter: Filter = .all
    @State private var showDone = false
    @State private var editing: TodoItem?
    @FocusState private var addFocused: Bool

    enum Filter: String, CaseIterable, Identifiable {
        case all = "Alle", today = "Heute", important = "Wichtig"
        var id: String { rawValue }
    }

    private var todos: [TodoItem] {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))!
        return model.snapshot.todos.filter { todo in
            guard !todo.deleted, ui.matches(todo.title, todo.notes) else { return false }
            switch filter {
            case .all: return true
            case .today: return todo.due.map { $0 < tomorrow } ?? false
            case .important: return todo.important
            }
        }
    }

    private func openTodos(in todos: [TodoItem]) -> [TodoItem] {
        todos.filter { !$0.done }.sorted {
            ($0.important ? 0 : 1, $0.due ?? .distantFuture, $0.createdAt) < ($1.important ? 0 : 1, $1.due ?? .distantFuture, $1.createdAt)
        }
    }
    var body: some View {
        let todos = todos
        let open = openTodos(in: todos)
        let done = todos.filter(\.done)
        return VStack(spacing: 0) {
            TabHeader(ui: ui, model: model, tab: .todos, connectionName: info.connectionName, onSettings: info.onSettings) {
                #if os(macOS)
                HStack(spacing: 2) { filters }
                #else
                ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) { filters } }
                #endif
            }
            addField
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .workspaceColumn()

            if open.isEmpty && done.isEmpty {
                WorkspaceEmptyState(title: filter == .all ? "Alles frei!" : "Nichts hier",
                                subtitle: "Schreib oben, was dir im Kopf rumschwirrt. Hermes sortiert, wer es macht.", symbol: "checklist")
            } else {
                List {
                    if open.isEmpty {
                        Text("Alles erledigt. Stark!").font(.ui(14)).foregroundStyle(Theme.soft).listRowBackground(Color.clear)
                    }
                    let groups = Group.allCases.map { group in (group, open.filter { Group(of: $0) == group }) }.filter { !$0.1.isEmpty }
                    ForEach(groups, id: \.0) { group, todos in
                        // A row, not a section header: those stick to the top with a grey bar behind them.
                        if groups.count > 1 {
                            SectionLabel(group.rawValue).padding(.top, 10).listRowBackground(Color.clear).listRowSeparator(.hidden)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(todos) { todo in row(todo) }
                    }
                    sortingNote.listRowBackground(Color.clear).listRowSeparator(.hidden)
                    if !done.isEmpty {
                        Section {
                            if showDone {
                                ForEach(done.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }) { todo in
                                    row(todo)
                                }
                            }
                        } header: {
                            Button { withAnimation { showDone.toggle() } } label: {
                                HStack {
                                    SectionLabel("Erledigt (\(done.count))")
                                    Image(systemName: showDone ? "chevron.down" : "chevron.right").font(.system(size: 10)).foregroundStyle(Theme.soft)
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                #if os(macOS)
                .padding(.horizontal, 8)
                #endif
                .workspaceColumn()
            }
        }
        .background(Theme.background)
        .onChange(of: ui.composeCount) { _, _ in ui.endSearch(); addFocused = true }
        #if os(macOS)
        .onChange(of: model.wantsNewTask, initial: true) { _, wanted in
            guard wanted else { return }
            ui.endSearch()
            DispatchQueue.main.async { model.wantsNewTask = false; addFocused = true }
        }
        #endif
        .sheet(item: $editing) { todo in
            TodoEditor(todo: todo, save: { model.update($0) }, delete: { model.delete($0) })
                .workspaceColorScheme()
        }
    }

    /// What's running and what's done comes first, so nothing you handed over gets lost.
    private enum Group: String, CaseIterable {
        case done = "Fertig, bitte ansehen", running = "Läuft", ready = "Kann losgehen", mine = "Für mich", unsorted = "Noch nicht verteilt"

        init(of todo: TodoItem) {
            guard let route = todo.route else { self = .unsorted; return }
            switch route.state {
            case .finished: self = .done
            case .requested, .running, .waiting: self = .running
            case .proposed, .failed: self = route.place == .me ? .mine : .ready
            }
        }
    }

    /// One quiet line about the sorting: what's wrong, or what Hermes learned last.
    @ViewBuilder private var sortingNote: some View {
        if let sorting = model.snapshot.sorting, sorting.enabled {
            if let problem = sorting.problem {
                HStack(spacing: 8) {
                    Text("Hermes konnte nicht verteilen: \(problem)").foregroundStyle(Theme.peach)
                    if let retry = model.retrySorting { Button("Nochmal", action: retry).buttonStyle(QuietButton()) }
                }
                .font(.ui(12))
            } else if let lesson = sorting.lesson {
                Label("Hermes hat gelernt: \(lesson)", systemImage: "lightbulb").font(.ui(12)).foregroundStyle(Theme.soft)
            }
        }
    }

    private var filters: some View {
        ForEach(Filter.allCases) { f in
            FilterChip(title: f.rawValue, selected: filter == f,
                       icon: f == .today ? "sun.max" : f == .important ? "star" : nil) { filter = f }
        }
    }

    private var addField: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus").font(.system(size: 14)).foregroundStyle(Theme.soft).frame(width: 20)
            TextField("Neue Aufgabe …", text: $newTitle)
                .textFieldStyle(.plain)
                .font(.ui(15))
                .focused($addFocused)
                .onSubmit(add)
            if canAdd {
                Button("Hinzufügen", action: add)
                    .font(.ui(13).weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accentLight)
            }
            #if os(iOS)
            if addFocused {
                Button { addFocused = false } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tastatur schließen")
            }
            #endif
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line).allowsHitTesting(false) }
    }

    private var canAdd: Bool { !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func add() {
        guard canAdd else { return }
        let due: Date? = filter == .today ? Date() : nil
        model.addTodo(newTitle, important: filter == .important, due: due)
        newTitle = ""
        addFocused = true
    }

    private func row(_ todo: TodoItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Button { withAnimation { model.toggle(todo) } } label: {
                Image(systemName: todo.done ? "checkmark.circle.fill" : "circle")
                    #if os(macOS)
                    .font(.system(size: 18, weight: .light))
                    #else
                    .font(.system(size: 22))
                    #endif
                    .foregroundStyle(todo.done ? Theme.green : Theme.soft)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(todo.done ? "Als offen markieren" : "Erledigt")

            VStack(alignment: .leading, spacing: 4) {
                Text(todo.title)
                    .font(.ui(15))
                    .foregroundStyle(todo.done ? Theme.soft : Theme.text)
                    .strikethrough(todo.done, color: Theme.soft)
                if todo.due != nil || todo.estimateMinutes != nil { HStack(spacing: 10) {
                    if let due = todo.due {
                        Label(Self.dueText(due), systemImage: "calendar")
                            .foregroundStyle(!todo.done && Calendar.current.startOfDay(for: due) < Calendar.current.startOfDay(for: Date()) ? Theme.peach : Theme.soft)
                    }
                    if let minutes = todo.estimateMinutes {
                        Label("\(minutes) min · ×3 ≈ \(minutes * 3) min", systemImage: "clock")
                    }
                    if !todo.notes.isEmpty { Image(systemName: "text.alignleft") }
                }
                .font(.ui(12))
                .foregroundStyle(Theme.soft) }
                if !todo.done {
                    TaskDestination(model: model, todo: todo) { chat in
                        ui.requestedChat = chat
                        ui.requestedTab = .chat
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { editing = todo }

            Button { var t = todo; t.important.toggle(); model.update(t) } label: {
                Image(systemName: todo.important ? "star.fill" : "star")
                    .foregroundStyle(todo.important ? Theme.yellow : Theme.soft.opacity(0.6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(todo.important ? "Nicht mehr wichtig" : "Wichtig")
        }
        .padding(.vertical, 6)
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(Theme.line)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { model.delete(todo) } label: { Label("Löschen", systemImage: "trash") }
        }
        .swipeActions(edge: .leading) {
            Button { var t = todo; t.due = Date(); model.update(t) } label: { Label("Heute", systemImage: "sun.max") }.tint(Theme.accent)
            if !todo.done && !model.pomodoro.isRunning {
                Button { startPomodoro(todo) } label: { Label("Pomodoro", systemImage: "timer") }.tint(Theme.red)
            }
        }
        .contextMenu {
            Button { var t = todo; t.due = Date(); model.update(t) } label: { Label("Für heute", systemImage: "sun.max") }
            if !todo.done {
                Button { startPomodoro(todo) } label: { Label("Pomodoro starten", systemImage: "timer") }
            }
            Button { editing = todo } label: { Label("Bearbeiten", systemImage: "pencil") }
            Button(role: .destructive) { model.delete(todo) } label: { Label("Löschen", systemImage: "trash") }
        }
    }

    private func startPomodoro(_ todo: TodoItem) {
        model.startFocus(for: todo)
        ui.requestedTab = .pomodoro
    }

    static func dueText(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Heute" }
        if calendar.isDateInTomorrow(date) { return "Morgen" }
        if calendar.isDateInYesterday(date) { return "Gestern" }
        return date.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "de_DE")))
    }
}

private struct TodoEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var todo: TodoItem
    var save: (TodoItem) -> Void
    var delete: (TodoItem) -> Void
    @State private var hasDue = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Aufgabe") {
                    TextField("Titel", text: $todo.title)
                    TextField("Notizen, erster Schritt…", text: $todo.notes, axis: .vertical).lineLimit(3...8)
                }
                Section("Planung") {
                    Toggle("Wichtig", isOn: $todo.important)
                    Toggle("Fällig", isOn: $hasDue)
                    if hasDue {
                        DatePicker("Datum", selection: Binding(get: { todo.due ?? Date() }, set: { todo.due = $0 }), displayedComponents: .date)
                    }
                    Stepper(value: Binding(get: { todo.estimateMinutes ?? 0 }, set: { todo.estimateMinutes = $0 == 0 ? nil : $0 }), in: 0...480, step: 5) {
                        if let m = todo.estimateMinutes {
                            Text("Schätzung \(m) min · realistisch \(m * 3) min")
                        } else {
                            Text("Keine Zeitschätzung")
                        }
                    }
                }
                Section {
                    Button("Löschen", role: .destructive) { delete(todo); dismiss() }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Aufgabe")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        if !hasDue { todo.due = nil } else if todo.due == nil { todo.due = Date() }
                        save(todo); dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 420)
        #endif
        .onAppear { hasDue = todo.due != nil }
    }
}
