import Foundation
import GooglyShared

/// Keeps your chats findable in Hermes: under the same name as here, and pinned, because Hermes tucks
/// everything into its archive that was quiet for a week, except what is pinned.
@MainActor
final class HermesHistory {
    struct Session: Equatable { var title: String?; var archived: Bool }
    enum TitleStep: Equatable { case adopt(String), push(String), none }

    private let store: WorkspaceStore
    private let settings: UserDefaults
    /// Asks Hermes, or the bot the chat is with (nil: Hermes itself).
    var session: (_ id: String, _ bot: String?) async -> Session?
    var change: (_ id: String, _ bot: String?, _ fields: [String: Any]) async -> Bool
    private var listener: UUID?
    private var seen: [UUID: String] = [:]
    private var work: [UUID: Task<Void, Never>] = [:]
    private var rounds: Task<Void, Never>?
    /// Hermes writes its title while it answers; give it a moment.
    var pause = 6.0
    private static let agreedKey = "hermesTitles"
    private static let keptKey = "hermesPinned"

    static func sessionID(_ thread: UUID) -> String { "bluey-mac-" + thread.uuidString.lowercased() }
    static func thread(_ session: String) -> UUID? { session.hasPrefix("bluey-mac-") ? UUID(uuidString: String(session.dropFirst(10))) : nil }

    init(store: WorkspaceStore, settings: UserDefaults = .standard,
         session: @escaping (String, String?) async -> Session?, change: @escaping (String, String?, [String: Any]) async -> Bool) {
        self.store = store; self.settings = settings; self.session = session; self.change = change
    }

    func start() {
        guard listener == nil else { return }
        seen = Dictionary(chats.map { ($0.id, Self.mark($0)) }, uniquingKeysWith: { a, _ in a })
        listener = store.listen(snapshot: { [weak self] _ in self?.look() }, delta: { _ in })
        rounds = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncAll()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    private var chats: [ChatThread] { store.snapshot.visibleThreads.filter { HermesBot.isHermes($0.model) && !$0.isStreaming } }
    private static func mark(_ thread: ChatThread) -> String { thread.title + "\n" + (thread.messages.last?.id.uuidString ?? "") }

    /// A new answer or a new name.
    private func look() {
        for thread in chats where seen[thread.id] != Self.mark(thread) {
            seen[thread.id] = Self.mark(thread)
            work[thread.id]?.cancel()
            work[thread.id] = Task { [weak self, pause, id = thread.id] in
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled else { return }
                await self?.sync(id)
                self?.work[id] = nil
            }
        }
    }

    func syncAll() async {
        for thread in chats.sorted(by: { $0.updatedAt > $1.updatedAt }).prefix(60) { await sync(thread.id) }
    }

    func sync(_ id: UUID) async {
        let key = Self.sessionID(id)
        guard let bot = chats.first(where: { $0.id == id }).map({ HermesBot.id(in: $0.model) }), let theirs = await session(key, bot),
              let thread = chats.first(where: { $0.id == id }) else { return }
        // Once is enough: what you unpin or archive in Hermes later stays that way.
        var kept = settings.stringArray(forKey: Self.keptKey) ?? []
        if !kept.contains(id.uuidString), await change(key, bot, theirs.archived ? ["archived": false, "pinned": true] : ["pinned": true]) {
            kept.append(id.uuidString)
            settings.set(kept, forKey: Self.keptKey)
        }
        var agreed = settings.dictionary(forKey: Self.agreedKey) as? [String: String] ?? [:]
        let first = thread.messages.first { $0.role == .user }?.text ?? ""
        switch Self.titleStep(mine: thread.title, theirs: theirs.title, agreed: agreed[id.uuidString] ?? ChatThread.title(from: first)) {
        case .adopt(let title):
            agreed[id.uuidString] = title
            store.rename(id, to: title)
        case .push(let title):
            // Hermes wants every name only once.
            if await !change(key, bot, ["title": title]) { _ = await change(key, bot, ["title": title + " · " + id.uuidString.prefix(4).lowercased()]) }
            agreed[id.uuidString] = title
        case .none:
            return
        }
        let alive = Set(store.snapshot.threads.filter { !$0.deleted }.map(\.id.uuidString))
        settings.set(agreed.filter { alive.contains($0.key) }, forKey: Self.agreedKey)
    }

    /// Your own name wins; as long as you gave none, the one Hermes found is better than the first words.
    static func titleStep(mine: String, theirs: String?, agreed: String) -> TitleStep {
        if mine != agreed { return mine == theirs ? .none : .push(mine) }
        guard let theirs, !theirs.isEmpty, theirs != mine, !theirs.hasPrefix(mine + " · ") else { return .none }
        return .adopt(theirs)
    }
}
