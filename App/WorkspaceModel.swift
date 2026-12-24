import Foundation
import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

struct WorkspaceHermesApproval: Identifiable, Equatable {
    let threadID: UUID
    let runID: String
    let prompt: HermesPrompt
    var id: String { runID + ":" + prompt.id }
}

/// Where the workspace really lives. On the Mac that's the local store; on the iPhone it's the Mac, over the paired link.
@MainActor
protocol WorkspaceBackend: AnyObject {
    var isConnected: Bool { get }
    func push(_ partial: WorkspaceSnapshot)
    func send(_ request: ChatRequest) async throws -> UUID
    func stop(threadID: UUID)
    func upload(_ data: Data, name: String, mime: String) async throws -> ChatAttachment
    func attachmentData(_ id: UUID) async -> Data?
    func setDefaultModel(_ id: String)
}

struct WorkspaceChatDraft {
    var text = ""
    var attachments: [ChatAttachment] = []
    var model: String?
    var hermesOptions: HermesChatOptions?
    var webSearch: Bool?
    var uploads = 0
    var sending = false
    var error: String?
}

struct WorkspaceError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Optional Huion Note X10 + Handwriting OCR + Screen Annotation bridge exposed to shared SwiftUI screens.
/// Populated on macOS by `AppDelegate` / `WorkspaceWindow`; safely inactive on iOS until BLE iOS support is added.
@MainActor
final class HuionIntegration: ObservableObject {
    @Published var isAvailable = false
    @Published var isConnected = false
    @Published var usbConnected = false
    @Published var bleConnected = false
    @Published var statusText = "Kein Huion verbunden"
    @Published var isSyncingOffline = false
    @Published var syncMessage: String?
    @Published var pinRequired = false
    @Published var deleteAfterSync = false
    @Published var orientation: HuionProtocol.Orientation = .portrait
    @Published var liveSample: HuionProtocol.PenSample?
    @Published var liveSampleSeq: Int = 0
    /// Incremented whenever the Huion physical button ("Neue Seite") is pressed.
    @Published var newPageRequestSeq: Int = 0
    /// Newly created page ID waiting to be opened by `NotesTab` (even if Notes wasn't mounted yet).
    @Published var pendingSelectNoteID: UUID?
    /// Non-nil while a live meeting recording (or standalone video timer) is active.
    @Published var recordingStartedAt: Date?
    @Published var recordingLabel: String?

    var currentRecordingOffset: Double? {
        guard let started = recordingStartedAt else { return nil }
        return max(0, Date().timeIntervalSince(started))
    }

    var connectBLE: (() -> Void)?
    var disconnectBLE: (() -> Void)?
    var startBLELivePen: (() -> Void)?
    var syncOffline: ((String?) -> Void)?
    var openScreenAnnotator: (() -> Void)?
    var openArchiveFolder: (() -> Void)?
    var openMeetingWindow: (() -> Void)?
    var toggleVideoTimer: (() -> Void)?
    var onNoteDrawingUpdated: ((NoteItem) -> Void)?
    var setOrientation: ((HuionProtocol.Orientation) -> Void)?
    var setDeleteAfterSync: ((Bool) -> Void)?
    var transcribeDrawing: ((InkDrawing) async throws -> (title: String, markdown: String, todos: [String]))?
    var exportDrawing: ((InkDrawing, String) -> URL?)?
}

/// The app's view of the workspace, shared by the iPhone and Mac apps. Edits apply here at once and
/// are pushed to the backend; snapshots coming back are merged (newest version of each item wins).
@MainActor
final class WorkspaceModel: ObservableObject {
    let huion = HuionIntegration()
    @Published private(set) var snapshot = WorkspaceSnapshot() {
        didSet { if oldValue.pomodoro != snapshot.pomodoro || oldValue.todos != snapshot.todos { onPomodoro?() } }
    }
    /// Called when the pomodoro (or a todo it might show) changed, e.g. for the Live Activity.
    var onPomodoro: (() -> Void)?
    @Published var chatDrafts: [UUID?: WorkspaceChatDraft] = [:]
    @Published private(set) var connected = false
    /// Keramik's screen-watching focus sessions, for statistics.
    @Published var focusHistory: [FocusSession] = []
    @Published var currentFocus: FocusSession?
    /// The live answer text while it streams, by message id.
    @Published private(set) var streaming: [UUID: String] = [:]
    @Published private(set) var liveTools: [UUID: HermesLiveTool] = [:]
    weak var backend: WorkspaceBackend?
    /// Asks Hermes again to sort what's left. Nil where only the Mac can.
    var retrySorting: (() -> Void)?
    /// Called after every change, e.g. to keep an offline copy on the phone.
    var onChange: ((WorkspaceSnapshot) -> Void)?
    /// Called when a pomodoro phase runs out on this device.
    var onPhaseFinished: ((PomodoroState.Phase) -> Void)?
    /// Starts/pauses/ends a Keramik focus session (screen checks on the Mac). Returns a message.
    var focusCommand: ((String, String, Double) async -> String)?
    #if os(iOS)
    /// What was said in a meeting; only the Mac has it.
    var meetingTranscript: ((UUID) async -> String?)?
    #endif
    /// Starts a voice call with Keramik for a chat (iPhone only). Nil where calls aren't available.
    var startCall: ((UUID?) -> Void)?
    #if os(macOS)
    @Published var selectedWorkspaceThread: UUID?
    /// Put the cursor into the field for a new task.
    @Published var wantsNewTask = false
    @Published var hermesScreenDetached = false
    var detachHermesScreen: (() -> Void)?
    #endif
    @Published var hermesApprovals: [WorkspaceHermesApproval] = []
    var answerHermesApproval: ((WorkspaceHermesApproval, String) async throws -> Void)?
    var openHermesScreen: ((UUID?) -> Void)?
    #if os(macOS)
    enum MeetingsPart { case list, content }
    /// The meetings section: its list for the sidebar and the open meeting. Nil where meetings aren't available.
    var meetingsPane: ((_ part: MeetingsPart, _ search: String) -> AnyView)?
    /// ⌘N in the meetings section: a meeting that only tracks time and notes.
    var newMeeting: (() -> Void)?
    #endif
    /// "GPT-5" instead of the raw id "gpt-5".
    func modelName(_ id: String) -> String {
        if id == "hermes" { return "Hermes" }
        if let bot = HermesBot.id(in: id) { return bots.first { $0.id == bot }?.name ?? bot }
        if let name = models.first(where: { $0.id == id })?.name, name != id { return name }
        guard id.lowercased().hasPrefix("gpt-") else { return id }
        return "GPT-" + id.dropFirst(4).replacingOccurrences(of: "-", with: " ")
    }
    var bots: [HermesBot] { snapshot.bots ?? [] }
    #if os(macOS)
    /// The section where you make, change and look into bots.
    let botCenter = BotCenter()
    #endif
    /// The models Hermes or one of its bots can use.
    var loadHermesModels: ((_ bot: String?) async throws -> HermesModelCatalog)?
    /// The phone advances finished pomodoro phases itself so it works offline; the Mac store does it there.
    var advancesPomodoro = false
    private var timer: Timer?

    init(snapshot: WorkspaceSnapshot = WorkspaceSnapshot()) {
        self.snapshot = snapshot
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        timer.tolerance = 0.2  // lets macOS batch wake-ups
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func setConnected(_ value: Bool) { if connected != value { connected = value } }

    /// A snapshot from the backend.
    func receive(_ incoming: WorkspaceSnapshot) {
        var next = snapshot
        guard next.merge(incoming) else { return }
        let before = snapshot.pomodoro
        snapshot = next
        // Finished answers no longer need their live text.
        for thread in snapshot.threads {
            for message in thread.messages where message.status != .streaming {
                streaming[message.id] = nil
                liveTools[message.id] = nil
            }
        }
        if let before, let after = snapshot.pomodoro, before.phase != after.phase, before.isRunning,
           let end = expectedEnd(before), abs(after.updatedAt.timeIntervalSince(end)) < 0.01 {
            onPhaseFinished?(before.phase)
        }
        onChange?(snapshot)
    }

    func receive(_ delta: ChatDelta) {
        streaming[delta.messageID] = delta.text
        liveTools[delta.messageID] = delta.liveTool
    }

    private func expectedEnd(_ state: PomodoroState) -> Date? {
        state.startedAt.map { $0.addingTimeInterval(state.pausedRemaining ?? state.duration) }
    }

    private func commit(_ partial: WorkspaceSnapshot) {
        var next = snapshot
        next.merge(partial)
        snapshot = next
        onChange?(snapshot)
        backend?.push(partial)
    }

    private func tick() {
        guard advancesPomodoro, var pomodoro = snapshot.pomodoro else { return }
        let phase = pomodoro.phase
        let record = pomodoro.advance(now: Date())
        guard pomodoro != snapshot.pomodoro else { return }
        var partial = WorkspaceSnapshot()
        partial.pomodoro = pomodoro
        if let record { partial.pomodoroLog = [record] }
        commit(partial)
        onPhaseFinished?(phase)
    }

    // MARK: Todos

    var models: [ChatModelInfo] { snapshot.models }
    var defaultModel: String { snapshot.defaultModel ?? snapshot.models.first?.id ?? "gpt-5.5" }

    @discardableResult
    func addTodo(_ title: String, notes: String = "", important: Bool = false, due: Date? = nil) -> UUID? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let todo = TodoItem(title: title, notes: notes, important: important, due: due.map(Self.noon))
        var partial = WorkspaceSnapshot()
        partial.todos = [todo]
        commit(partial)
        return todo.id
    }

    /// A due date is a day, not a moment: noon is on the same day in every time zone nearby.
    private static func noon(_ day: Date) -> Date { Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day }

    func update(_ todo: TodoItem) {
        var todo = todo
        todo.due = todo.due.map(Self.noon)
        todo.updatedAt = Date()
        var partial = WorkspaceSnapshot()
        partial.todos = [todo]
        commit(partial)
    }

    /// You decide who does it. The Mac tells Hermes, which learns from it.
    func route(_ todo: TodoItem, to place: TaskRoute.Place, project: TaskProject? = nil, bot: HermesBot? = nil) {
        var todo = todo
        let bot = bot.map { TaskRoute.Bot(id: $0.id, name: $0.name) }
        if let route = todo.route {
            guard route.place != place || route.project != project || route.bot?.id != bot?.id else { return }
            todo.route = route.changed(to: place, project: project, bot: bot)
        } else {
            todo.route = TaskRoute(place: place, project: project, bot: bot)
        }
        update(todo)
    }

    /// Your go: the Mac hands it over to Hermes or T3 Code.
    func start(_ todo: TodoItem) {
        guard todo.route?.canStart == true else { return }
        var todo = todo
        todo.route?.state = .requested
        todo.route?.result = nil
        update(todo)
    }

    func toggle(_ todo: TodoItem) {
        var todo = todo
        todo.done.toggle()
        todo.completedAt = todo.done ? Date() : nil
        update(todo)
    }

    func delete(_ todo: TodoItem) {
        var todo = todo
        todo.deleted = true
        update(todo)
    }

    // MARK: Notes

    @discardableResult
    func addNote(title: String = "", body: String = "", drawing: InkDrawing? = nil, source: String? = nil) -> UUID {
        let note = NoteItem(title: title, body: body, drawing: drawing, source: source)
        var partial = WorkspaceSnapshot()
        partial.notes = [note]
        commit(partial)
        return note.id
    }

    func update(_ note: NoteItem) {
        var note = note
        note.updatedAt = Date()
        var partial = WorkspaceSnapshot()
        partial.notes = [note]
        commit(partial)
    }

    func delete(_ note: NoteItem) {
        var note = note
        note.deleted = true
        update(note)
    }

    func note(_ id: UUID) -> NoteItem? { snapshot.notes.first { $0.id == id && !$0.deleted } }

    // MARK: Pomodoro

    var pomodoro: PomodoroState { snapshot.pomodoro ?? PomodoroState() }

    func changePomodoro(_ change: (inout PomodoroState) -> Void) {
        var state = pomodoro
        let before = state
        change(&state)
        guard state != before else { return }
        state.updatedAt = max(Date(), before.updatedAt.addingTimeInterval(0.001))
        var partial = WorkspaceSnapshot()
        partial.pomodoro = state
        commit(partial)
    }

    /// Every focus round belongs to a todo.
    func startFocus(for todo: TodoItem) {
        changePomodoro { $0.startFocus(label: todo.title, todoID: todo.id, now: Date()) }
    }

    func todo(_ id: UUID?) -> TodoItem? {
        guard let id else { return nil }
        return snapshot.todos.first { $0.id == id && !$0.deleted }
    }

    // MARK: Chat

    #if os(macOS)
    func hermesScreenThread() -> ChatThread? {
        let selected = thread(selectedWorkspaceThread)
        let waiting = Set(hermesApprovals.map(\.threadID))
        let active = snapshot.visibleThreads.filter {
            HermesBot.isHermes($0.model) && ($0.isStreaming || waiting.contains($0.id))
        }
        return active.first(where: { $0.id == selectedWorkspaceThread })
            ?? active.first(where: { screenTool(for: $0) != nil })
            ?? active.first(where: { waiting.contains($0.id) })
            ?? active.first
            ?? selected
    }

    func screenTool(for thread: ChatThread) -> HermesLiveTool? {
        thread.messages.last.flatMap { liveTools[$0.id] }
    }
    #endif

    func thread(_ id: UUID?) -> ChatThread? {
        guard let id else { return nil }
        return snapshot.threads.first { $0.id == id && !$0.deleted }
    }

    func text(of message: ChatMessage) -> String {
        message.status == .streaming ? (streaming[message.id] ?? message.text) : message.text
    }

    func send(threadID: UUID?, text: String, attachments: [ChatAttachment], model: String, webSearch: Bool, hermesOptions: HermesChatOptions? = nil) async throws -> UUID {
        guard let backend, backend.isConnected else { throw WorkspaceError("Keramik braucht den Mac zum Chatten. Verbinde dich mit deinem gekoppelten Mac.") }
        return try await backend.send(ChatRequest(threadID: threadID, text: text, attachments: attachments, model: model, webSearch: webSearch, hermesOptions: hermesOptions))
    }

    func stop(threadID: UUID) { backend?.stop(threadID: threadID) }

    func upload(_ data: Data, name: String, mime: String) async throws -> ChatAttachment {
        guard data.count <= ChatAttachment.maxBytes else { throw WorkspaceError("„\(name)“ ist größer als 10 MB.") }
        guard let backend, backend.isConnected else { throw WorkspaceError("Anhänge brauchen die Verbindung zum Mac.") }
        return try await backend.upload(data, name: name, mime: mime)
    }

    func attachmentData(_ id: UUID) async -> Data? { await backend?.attachmentData(id) }

    func rename(_ thread: ChatThread, to title: String) {
        var thread = thread
        thread.title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Chat" : title
        thread.updatedAt = Date()
        var partial = WorkspaceSnapshot()
        partial.threads = [thread]
        commit(partial)
    }

    func setModel(_ model: String, for thread: ChatThread?) {
        if HermesBot.id(in: model) == nil { backend?.setDefaultModel(model) }  // new chats start with your usual partner
        guard var thread, thread.model != model, !thread.isStreaming else { return }
        thread.model = model
        thread.updatedAt = Date()
        var partial = WorkspaceSnapshot()
        partial.threads = [thread]
        commit(partial)
    }

    func delete(_ thread: ChatThread) {
        chatDrafts[thread.id] = nil
        var thread = thread
        thread.deleted = true
        thread.updatedAt = Date()
        var partial = WorkspaceSnapshot()
        partial.threads = [thread]
        commit(partial)
    }

    /// Puts what was said in a call into the chat (creating one if needed). Returns the chat id.
    @discardableResult
    func appendCall(threadID: UUID?, lines: [(fromUser: Bool, text: String)], started: Date) -> UUID? {
        let lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !lines.isEmpty else { return threadID }
        let now = Date()
        var thread = self.thread(threadID) ?? ChatThread(id: threadID ?? UUID(),
                                                          title: "Anruf: " + ChatThread.title(from: lines.first { $0.fromUser }?.text ?? "Gespräch"),
                                                          model: defaultModel, now: started)
        for (i, line) in lines.enumerated() {
            var message = ChatMessage(role: line.fromUser ? .user : .assistant, text: line.text,
                                      model: line.fromUser ? nil : "Anruf", now: started.addingTimeInterval(Double(i) * 0.001))
            message.status = .done
            thread.messages.append(message)
        }
        thread.updatedAt = now
        var partial = WorkspaceSnapshot()
        partial.threads = [thread]
        commit(partial)
        return thread.id
    }

    // MARK: Stats

    var stats: WorkspaceStats { WorkspaceStats(snapshot, focusHistory: focusHistory) }
}
