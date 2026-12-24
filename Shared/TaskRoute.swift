import Foundation

/// A project T3 Code knows on the Mac.
public struct TaskProject: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var path: String
    public var id: String { path }
    public init(name: String, path: String) { self.name = name; self.path = path }
}

/// Who takes a task: Hermes or one of its bots, an agent in a T3 Code project, or you. Hermes proposes it, you can change it, and
/// nothing starts before `requested`. Any device may ask for a start; the Mac does it and follows it.
public struct TaskRoute: Codable, Equatable, Sendable {
    public enum Place: String, Codable, Sendable { case me, hermes, t3 }
    public enum State: String, Codable, Sendable { case proposed, requested, running, waiting, finished, failed }

    public var place: Place
    /// The T3 Code project; nil while it still has to be picked.
    public var project: TaskProject?
    /// The bot Hermes leaves it to; nil when it does it itself.
    public var bot: Bot?
    /// Why it goes there, or the first step when it stays with you.
    public var reason: String?
    public var state: State = .proposed
    /// Where Hermes wanted to send it, kept when you decide otherwise: that's what it learns from.
    public var guess: String?
    /// How much of this task Hermes was told for learning: 0 nothing, 1 your correction, 2 how it ended.
    public var taught = 0
    /// The thread in T3 Code and a link to it.
    public var threadID: String?
    public var link: String?
    /// The chat with Hermes.
    public var chatID: UUID?
    /// What came out of it, or what went wrong.
    public var result: String?

    /// Just enough to name it and find it again.
    public struct Bot: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    public init(place: Place, project: TaskProject? = nil, bot: Bot? = nil, reason: String? = nil) {
        self.place = place; self.project = project; self.bot = bot; self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        place = try c.decodeIfPresent(Place.self, forKey: .place) ?? .me
        project = try c.decodeIfPresent(TaskProject.self, forKey: .project)
        bot = try c.decodeIfPresent(Bot.self, forKey: .bot)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        state = try c.decodeIfPresent(State.self, forKey: .state) ?? .proposed
        guess = try c.decodeIfPresent(String.self, forKey: .guess)
        taught = try c.decodeIfPresent(Int.self, forKey: .taught) ?? 0
        threadID = try c.decodeIfPresent(String.self, forKey: .threadID)
        link = try c.decodeIfPresent(String.self, forKey: .link)
        chatID = try c.decodeIfPresent(UUID.self, forKey: .chatID)
        result = try c.decodeIfPresent(String.self, forKey: .result)
    }

    public var label: String {
        switch place {
        case .me: return "Für mich"
        case .hermes: return bot?.name ?? "Hermes"
        case .t3: return project.map { "T3 Code · \($0.name)" } ?? "T3 Code"
        }
    }

    public var isActive: Bool { [.requested, .running, .waiting].contains(state) }
    public var canStart: Bool { !isActive && state != .finished && (place == .hermes || place == .t3 && project != nil) }
    /// You sent it somewhere else than Hermes wanted.
    public var isCorrected: Bool { guess.map { $0 != label } ?? false }

    /// Your decision, remembering what was proposed.
    public func changed(to place: Place, project: TaskProject? = nil, bot: Bot? = nil) -> TaskRoute {
        var next = TaskRoute(place: place, project: project, bot: bot)
        next.guess = guess ?? label
        return next
    }

    /// Older clients drop the route when they send a task back; keep what we knew.
    static func keep(in todos: inout [TodoItem], from old: [TodoItem]) {
        let known = Dictionary(old.compactMap { todo in todo.route.map { (todo.id, $0) } }, uniquingKeysWith: { a, _ in a })
        guard !known.isEmpty else { return }
        for i in todos.indices where todos[i].route == nil { todos[i].route = known[todos[i].id] }
    }
}

/// How sorting is going on the Mac, for every device. Only the Mac fills this in.
public struct TaskSorting: Codable, Equatable, Sendable {
    public var enabled = true
    public var busy = false
    public var problem: String?
    /// T3 Code's projects, last used first.
    public var projects: [TaskProject] = []
    /// What Hermes said it learned from your last decisions.
    public var lesson: String?
    public init() {}
}

extension ChatMessage {
    /// A message as a task: its first sentence, and the whole text to go with it if there's more.
    public static func task(from text: String) -> (title: String, notes: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = (text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "#*->• \t"))
        var title = line
        if let end = line.range(of: #"[.!?](?=\s)"#, options: .regularExpression) { title = String(line[..<end.upperBound]) }
        if title.count > 120 { title = String(title.prefix(119)) + "…" }
        return (title, text == title ? "" : String(text.prefix(4000)))
    }
}
