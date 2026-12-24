import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

/// Pomodoro: focus and break phases with a big ring, linked to a todo, synced across devices.
/// With "Keramik schaut mit", every focus phase also runs a Keramik focus session with screen checks on the Mac.
struct PomodoroTab: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var ui: WorkspaceUI
    /// Mac: opens Settings ▸ Fokus, the one home of the rhythm. Without it a sheet opens here.
    var openSettings: (() -> Void)?
    /// iPhone: your focus sessions with Keramik's looks at the screen.
    var openSessions: (() -> Void)?
    @State private var newTodo = ""
    @State private var todoID: UUID?
    @State private var showAllTodos = false
    @FocusState private var newTodoFocused: Bool
    @State private var showSettings = false

    private var state: PomodoroState { model.pomodoro }

    var body: some View {
        VStack(spacing: 0) {
            TabHeader(ui: ui, tab: .pomodoro) { EmptyView() }
            ScrollView {
                VStack(spacing: 22) {
                    ring
                    controls
                    if state.phase == .idle { setup }
                    todayLog
                    if let openSessions {
                        Button("Fokus-Sessions ansehen", systemImage: "scope", action: openSessions)
                            .font(.ui(14)).foregroundStyle(Theme.accentLight).buttonStyle(.plain).frame(minHeight: 44)
                    }
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Theme.background)
        .scrollDismissesKeyboard(.interactively)
        .onAppear(perform: preselect)
        .onChange(of: openTodos.map(\.id)) { _, _ in preselect() }
        .sheet(isPresented: $showSettings) {
            PomodoroSettingsView(settings: state.settings) { new in model.changePomodoro { $0.settings = new } }
                .workspaceColorScheme()
        }
    }

    /// The todo of the last round, else the most urgent open one, so one click starts.
    private func preselect() {
        guard selectedTodo == nil else { return }
        todoID = model.todo(state.todoID).flatMap { $0.done ? nil : $0.id } ?? openTodos.first?.id
    }

    private var ringColor: Color {
        switch state.phase {
        case .focus: return Theme.red
        case .shortBreak, .longBreak: return Theme.green
        case .idle: return Theme.accent
        }
    }

    private var ring: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let now = context.date
            ZStack {
                Circle().stroke(Theme.cardStrong, lineWidth: Self.ringWidth)
                Circle()
                    .trim(from: 0, to: state.progress(at: now))
                    .stroke(ringColor, style: StrokeStyle(lineWidth: Self.ringWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.5), value: state.progress(at: now))
                VStack(spacing: 8) {
                    Image(systemName: state.phase.isBreak ? "cup.and.saucer" : "target")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(state.phase == .idle ? Theme.soft : ringColor)
                    Text(FocusSession.clock(state.remaining(at: now)))
                        .font(.system(size: 50, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.text)
                    Text(state.isPaused ? "Pausiert" : state.phase.title)
                        .font(.ui(13).weight(.medium))
                        .foregroundStyle(state.phase == .idle ? Theme.soft : ringColor)
                    if state.phase != .idle, let title = model.todo(state.todoID)?.title ?? (state.label.isEmpty ? nil : state.label) {
                        Label(title, systemImage: "checklist").font(.ui(13)).foregroundStyle(Theme.soft).lineLimit(1)
                            .frame(maxWidth: 220)
                    }
                }
            }
            .frame(width: Self.ringSize, height: Self.ringSize)
        }
    }

    #if os(macOS)
    private static let ringSize: CGFloat = 240, ringWidth: CGFloat = 8, buttonHeight: CGFloat = 38
    #else
    private static let ringSize: CGFloat = 290, ringWidth: CGFloat = 12, buttonHeight: CGFloat = 46
    #endif

    private var controls: some View {
        HStack(spacing: 12) {
            switch state.phase {
            case .idle:
                bigButton(selectedTodo == nil ? "Aufgabe für diese Runde eingeben" : state.round > 0 ? "Nächste Runde" : "Fokus starten",
                          icon: selectedTodo == nil ? "plus" : "play.fill", prominent: true) {
                    if let todo = selectedTodo { model.startFocus(for: todo) } else { newTodoFocused = true }
                }
            default:
                if state.isPaused {
                    bigButton("Weiter", icon: "play.fill", prominent: true) { model.changePomodoro { $0.resume(now: Date()) } }
                } else {
                    bigButton("Pause", icon: "pause.fill", prominent: true) { model.changePomodoro { $0.pause(now: Date()) } }
                }
                bigButton(state.phase == .focus ? "Pause machen" : "Überspringen", icon: "forward.fill") {
                    model.changePomodoro { $0.skip(now: Date()) }
                }
                bigButton("Stopp", icon: "stop.fill") { model.changePomodoro { $0.stop(now: Date()) } }
            }
        }
    }

    private func bigButton(_ title: String, icon: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.ui(14).weight(.medium))
                .foregroundStyle(prominent ? .white : Theme.text)
                .padding(.horizontal, 16)
                .frame(minHeight: Self.buttonHeight)
                .frame(maxWidth: prominent ? .infinity : nil)
                .background(prominent ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 10))
                .overlay { if !prominent { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var openTodos: [TodoItem] {
        model.snapshot.visibleTodos.filter { !$0.done }
            .sorted { ($0.important ? 0 : 1, $0.due ?? .distantFuture, $0.createdAt) < ($1.important ? 0 : 1, $1.due ?? .distantFuture, $1.createdAt) }
    }

    private var selectedTodo: TodoItem? { model.todo(todoID).flatMap { $0.done ? nil : $0 } }

    /// Every pomodoro belongs to a todo: pick one, or type a new one.
    private var setup: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Woran arbeitest du?").padding(.bottom, 2)
            let todos = openTodos
            let shown = showAllTodos ? todos : Array(todos.prefix(5))
            if todos.isEmpty {
                Text("Noch keine offenen Aufgaben. Schreib unten auf, woran du arbeitest.")
                    .font(.ui(13)).foregroundStyle(Theme.soft)
            }
            ForEach(shown) { todo in
                Button {
                    todoID = todo.id
                    newTodoFocused = false
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: todoID == todo.id ? "largecircle.fill.circle" : "circle")
                            .font(.system(size: 16))
                            .foregroundStyle(todoID == todo.id ? Theme.accentLight : Theme.soft)
                        Text(todo.title).font(.ui(15)).foregroundStyle(Theme.text).lineLimit(2)
                        Spacer(minLength: 0)
                        if todo.important { Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Theme.yellow) }
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: Self.buttonHeight)
                    .background(todoID == todo.id ? Theme.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if todos.count > 5 {
                Button(showAllTodos ? "Weniger zeigen" : "Alle \(todos.count) zeigen") { showAllTodos.toggle() }
                    .font(.ui(13).weight(.semibold)).foregroundStyle(Theme.accentLight).buttonStyle(.plain)
            }
            HStack(spacing: 8) {
                Image(systemName: "plus").foregroundStyle(Theme.soft)
                TextField("Neue Aufgabe für diese Runde", text: $newTodo)
                    .textFieldStyle(.plain)
                    .font(.ui(15))
                    .focused($newTodoFocused)
                    .submitLabel(.done)
                    .onSubmit(addNewTodo)
                if !newTodo.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Hinzufügen", action: addNewTodo)
                        .font(.ui(13).weight(.semibold)).foregroundStyle(Theme.accentLight).buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.buttonHeight)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))

            if state.round > 0, let todo = selectedTodo {
                Button {
                    model.toggle(todo)
                    todoID = nil
                } label: {
                    Label("„\(todo.title)“ ist erledigt", systemImage: "checkmark.circle")
                        .font(.ui(13).weight(.semibold)).foregroundStyle(Theme.green)
                }
                .buttonStyle(.plain)
            }
            Divider().overlay(Theme.line).padding(.vertical, 6)
            HStack {
                Text("\(Int(state.settings.focusMinutes)) min Fokus · \(Int(state.settings.shortBreakMinutes)) min Pause")
                    .font(.ui(12)).foregroundStyle(Theme.soft)
                if state.settings.watchScreen {
                    Label("Keramik schaut mit", systemImage: "eye").font(.ui(12)).foregroundStyle(Theme.accentLight)
                }
                Spacer()
                Button("Einstellungen") { if let openSettings { openSettings() } else { showSettings = true } }.font(.ui(12).weight(.semibold)).buttonStyle(.plain).foregroundStyle(Theme.accentLight)
            }
        }
        .card()
    }

    private func addNewTodo() {
        guard let id = model.addTodo(newTodo) else { return }
        todoID = id
        newTodo = ""
        newTodoFocused = false
    }

    private var todayLog: some View {
        let today = model.snapshot.pomodoroLog.filter { !$0.deleted && Calendar.current.isDateInToday($0.completedAt) }
            .sorted { $0.completedAt > $1.completedAt }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel("Heute")
                Spacer()
                HStack(spacing: 3) {
                    ForEach(0..<max(state.settings.roundsPerLongBreak, 1), id: \.self) { i in
                        Circle().fill(i < state.round % max(state.settings.roundsPerLongBreak, 1) ? Theme.red : Theme.cardStrong).frame(width: 8, height: 8)
                    }
                }
            }
            if today.isEmpty {
                Text("Noch keine Runde heute. Eine reicht für den Anfang.").font(.ui(13)).foregroundStyle(Theme.soft)
            } else {
                Text("\(today.count) \(today.count == 1 ? "Runde" : "Runden") · \(Int(today.map(\.minutes).reduce(0, +))) Minuten Fokus")
                    .font(.ui(14).weight(.semibold)).foregroundStyle(Theme.text)
                ForEach(today) { record in
                    HStack {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.green)
                        Text(record.label.isEmpty ? "Fokus" : record.label).font(.ui(13)).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer()
                        Text(record.completedAt, style: .time).font(.code(11)).foregroundStyle(Theme.soft)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

private struct PomodoroSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State var settings: PomodoroSettings
    var save: (PomodoroSettings) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Längen") {
                    Stepper("Fokus: \(Int(settings.focusMinutes)) min", value: $settings.focusMinutes, in: 5...120, step: 5)
                    Stepper("Kurze Pause: \(Int(settings.shortBreakMinutes)) min", value: $settings.shortBreakMinutes, in: 1...30)
                    Stepper("Lange Pause: \(Int(settings.longBreakMinutes)) min", value: $settings.longBreakMinutes, in: 5...60, step: 5)
                    Stepper("Lange Pause nach \(settings.roundsPerLongBreak) Runden", value: $settings.roundsPerLongBreak, in: 2...8)
                }
                Section {
                    Toggle("Keramik schaut mit", isOn: $settings.watchScreen)
                } footer: {
                    Text("Startet in jeder Fokus-Runde eine Keramik-Fokus-Session: Der Mac prüft alle 30 Sekunden den Bildschirm und stupst dich an, wenn du abschweifst. Braucht das gekoppelte iPhone.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Pomodoro")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Sichern") { save(settings); dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 380)
        #endif
    }
}
