import Foundation
#if canImport(GooglyShared)
import GooglyShared
#endif

/// Keeps tasks, notes, the pomodoro and meeting notes the same on the Mac, the iPhone and for Hermes: all of them meet in
/// Keramik Hub, so nobody needs the others to be awake. The newest version of each item wins (`POST /workspace`).
@MainActor
final class WorkspaceSync {
    /// Asks the hub. Throws while none is set up or it doesn't answer.
    private let send: (Data) async throws -> Data
    private let mine: () -> WorkspaceSnapshot
    private let receive: (WorkspaceSnapshot) -> Void
    /// Only the Mac sorts tasks and has meetings.
    private let isMac: Bool

    /// The hub's store and the last change seen there. Nil until the first answer.
    private var store: String?
    private var seen = 0
    /// The version of each item the hub has.
    private var there: [UUID: Date] = [:]
    private var pomodoroThere = Date.distantPast
    private var sortingThere: TaskSorting?
    private var meetingsThere: [MeetingNote]?

    private var busy = false
    private var soon: Task<Void, Never>?
    private var loop: Task<Void, Never>?

    init(isMac: Bool, send: @escaping (Data) async throws -> Data, mine: @escaping () -> WorkspaceSnapshot, receive: @escaping (WorkspaceSnapshot) -> Void) {
        self.isMac = isMac; self.send = send; self.mine = mine; self.receive = receive
    }

    func start(every seconds: Double) {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sync()
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    func stop() { loop?.cancel(); loop = nil }

    /// Something may have changed here: send it in a moment, once typing pauses.
    func changed() {
        guard store != nil, hasNews else { return }
        soon?.cancel()
        soon = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    func sync() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            // Look first: most of what this device has is usually there already.
            if store == nil { try await exchange(WorkspaceSnapshot()) }
            try await exchange(news())
        } catch {}  // the next round tries again
    }

    private var hasNews: Bool {
        let news = news()
        return !news.isEmpty || news.sorting != nil || news.meetings != nil
    }

    /// What the hub doesn't have yet.
    private func news() -> WorkspaceSnapshot {
        let all = mine()
        var news = WorkspaceSnapshot()
        news.todos = all.todos.filter { $0.updatedAt > there[$0.id] ?? .distantPast }
        news.notes = all.notes.filter { $0.updatedAt > there[$0.id] ?? .distantPast }
        news.pomodoroLog = all.pomodoroLog.filter { $0.updatedAt > there[$0.id] ?? .distantPast }
        if let pomodoro = all.pomodoro, pomodoro.updatedAt > pomodoroThere { news.pomodoro = pomodoro }
        if isMac {
            if all.sorting != sortingThere { news.sorting = all.sorting }
            if all.meetings != meetingsThere { news.meetings = all.meetings }
        }
        return news
    }

    private struct Request: Encodable {
        var snapshot: WorkspaceSnapshot
        var store: String?
        var after: Int
        enum Keys: String, CodingKey { case store, after }
        func encode(to encoder: Encoder) throws {
            try snapshot.encode(to: encoder)
            var c = encoder.container(keyedBy: Keys.self)
            try c.encodeIfPresent(store, forKey: .store)
            try c.encode(after, forKey: .after)
        }
    }

    private struct Answer: Decodable { var store: String; var seq: Int }

    private func exchange(_ news: WorkspaceSnapshot) async throws {
        let data = try await send(WorkspaceCoding.encoder.encode(Request(snapshot: news, store: store, after: seen)))
        let answer = try WorkspaceCoding.decoder.decode(Answer.self, from: data)
        let theirs = try WorkspaceCoding.decoder.decode(WorkspaceSnapshot.self, from: data)
        if answer.store != store {  // another hub, or set up again: it gets everything
            there = [:]; pomodoroThere = .distantPast; sortingThere = nil; meetingsThere = nil
        }
        store = answer.store
        seen = answer.seq
        for part in [news, theirs] {
            // The answer may round the time of what was just sent.
            func note(_ id: UUID, _ version: Date) { there[id] = max(version, there[id] ?? .distantPast) }
            for item in part.todos { note(item.id, item.updatedAt) }
            for item in part.notes { note(item.id, item.updatedAt) }
            for item in part.pomodoroLog { note(item.id, item.updatedAt) }
            if let pomodoro = part.pomodoro { pomodoroThere = max(pomodoro.updatedAt, pomodoroThere) }
            if let sorting = part.sorting { sortingThere = sorting }
            if let meetings = part.meetings { meetingsThere = meetings }
        }
        if !theirs.isEmpty || theirs.sorting != nil || theirs.meetings != nil { receive(theirs) }
    }
}
