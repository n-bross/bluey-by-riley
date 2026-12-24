import Foundation

/// One of Hermes' bots: an agent of its own, with its own knowledge, memory and chats. The Mac gets them from Keramik Hub.
public struct HermesBot: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// The name of its profile in Hermes.
    public var id: String
    public var name: String
    /// What it's for, in its own words.
    public var about: String?
    /// A small PNG.
    public var avatar: Data?

    public init(id: String, name: String, about: String? = nil, avatar: Data? = nil) {
        self.id = id; self.name = name; self.about = about?.isEmpty == false ? about : nil; self.avatar = avatar
    }

    /// Chats say who answers in their `model`: "hermes" for Hermes itself, "hermes:builder" for the bot "builder".
    public var model: String { Self.prefix + id }
    private static let prefix = "hermes:"

    /// Hermes or one of its bots, not a bare language model.
    public static func isHermes(_ model: String) -> Bool { model == "hermes" || id(in: model) != nil }

    public static func id(in model: String) -> String? {
        guard model.hasPrefix(prefix), model.count > prefix.count else { return nil }
        return String(model.dropFirst(prefix.count))
    }

    /// Where a bot answers on Hermes' API; Hermes itself needs no prefix.
    public static func path(_ path: String, bot: String?) -> String {
        guard let bot, let name = bot.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) else { return path }
        return "p/\(name)/\(path)"
    }

    /// The hub's answer to `GET /bots`.
    public static func list(from data: Data) throws -> [HermesBot] {
        struct Answer: Decodable { var bots: [HermesBot] }
        return try JSONDecoder().decode(Answer.self, from: data).bots.map { HermesBot(id: $0.id, name: $0.name, about: $0.about, avatar: $0.avatar) }
    }
}
