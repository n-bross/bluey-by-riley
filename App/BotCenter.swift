import Foundation
import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

/// Hermes' bots for the pages where you look at them, make new ones and change them. Talks to the hub's `/bots`.
@MainActor
final class BotCenter: ObservableObject {
    /// Hermes itself, first in the list. It can't be renamed or deleted here.
    static let hermes = HermesBot(id: "default", name: "Hermes", about: "Dein Haupt-Agent. Ihm gehören alle Bots.")

    /// Where the hub is. Nil: none is set up.
    var hub: () -> (url: String, key: String)? = { nil }
    /// The other pages know the bots, too.
    var onBots: ([HermesBot]) -> Void = { _ in }

    @Published var bots: [HermesBot] = []
    /// False: this hub can only show bots.
    @Published private(set) var canChange = false
    @Published private(set) var details: [String: BotDetails] = [:]
    @Published var drafts: [String: BotDraft] = [:]
    @Published private(set) var problems: [String: String] = [:]
    @Published var selected = BotCenter.hermes.id
    /// The form for a new bot is open.
    @Published var creating = false

    var all: [HermesBot] { [Self.hermes] + bots }
    var current: HermesBot { all.first { $0.id == selected } ?? Self.hermes }
    var hasHub: Bool { hub() != nil }

    // MARK: Asking the hub

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    private func ask(_ method: String = "GET", _ path: String = "", _ body: [String: Any]? = nil, timeout: TimeInterval = 60) async throws -> Data {
        guard let hub = hub(), let url = URL(string: hub.url.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/bots" + path) else {
            throw WorkspaceError("Verbinde zuerst den Hub in den Einstellungen unter Hermes.")
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        if !hub.key.isEmpty { request.setValue("Bearer \(hub.key)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await Self.session.data(for: request) }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw WorkspaceError("Der Hub antwortet gerade nicht. Ist Tailscale an?") }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let answer = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            if code == 404, answer == nil || answer == "not found" { throw WorkspaceError("Dein Hub ist noch zu alt dafür. Er braucht die neue Version.") }
            throw WorkspaceError(code == 401 ? "Der Hub nimmt deinen Schlüssel nicht an." : answer ?? "Der Hub hat mit einem Fehler geantwortet (\(code)).")
        }
        return data
    }

    private func path(_ bot: String, _ parts: String...) -> String {
        ([bot] + parts).map { "/" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_."))) ?? "") }.joined()
    }

    // MARK: Reading

    /// The list. Throws nothing: the pages say what's wrong with the bot they show.
    func refresh() async {
        struct Answer: Decodable { var manage: Bool? }
        do {
            let data = try await ask()
            let list = try HermesBot.list(from: data)
            canChange = (try? JSONDecoder().decode(Answer.self, from: data).manage) ?? false
            problems[""] = nil
            if list != bots { bots = list; onBots(list) }
            if !all.contains(where: { $0.id == selected }) { selected = Self.hermes.id }
        } catch is CancellationError {
        } catch { problems[""] = error.localizedDescription }
    }

    func load(_ bot: String) async {
        do { show(try JSONDecoder().decode(BotDetails.self, from: try await ask("GET", path(bot)))) }
        catch is CancellationError {}
        catch { problems[bot] = error.localizedDescription }
    }

    private func show(_ new: BotDetails) {
        problems[new.id] = new.problem
        if var draft = drafts[new.id], let old = details[new.id] {
            draft.follow(from: old, to: new)
            drafts[new.id] = draft == BotDraft(new) ? nil : draft
        }
        details[new.id] = new
    }

    func chats(of bot: String, after offset: Int = 0) async throws -> (chats: [BotChat], more: Bool) {
        struct Answer: Decodable { var chats: [BotChat]; var more: Bool? }
        let answer = try JSONDecoder().decode(Answer.self, from: try await ask("GET", path(bot, "chats") + "?offset=\(offset)"))
        return (answer.chats, answer.more ?? false)
    }

    func messages(of bot: String, chat: String) async throws -> [BotChatMessage] {
        struct Answer: Decodable { var messages: [BotChatMessage] }
        return try JSONDecoder().decode(Answer.self, from: try await ask("GET", path(bot, "chats", chat))).messages
    }

    func log(of bot: String, errors: Bool) async throws -> [String] {
        struct Answer: Decodable { var lines: [String] }
        return try JSONDecoder().decode(Answer.self, from: try await ask("GET", path(bot, "log") + (errors ? "?file=errors" : ""))).lines
    }

    func skillText(of bot: String, _ name: String) async throws -> String {
        struct Answer: Decodable { var content: String }
        return try JSONDecoder().decode(Answer.self, from: try await ask("GET", path(bot, "skills", name))).content
    }

    // MARK: Changing

    /// Copying skills and logins takes Hermes a while.
    func create(name: String, about: String, soul: String, avatar: Data?, copyOf source: String?) async throws {
        var body: [String: Any] = ["name": name, "about": about, "soul": soul]
        body["avatar"] = avatar?.base64EncodedString()
        body["from"] = source
        let new = try JSONDecoder().decode(HermesBot.self, from: try await ask("POST", "", body, timeout: 300))
        await refresh()
        selected = new.id
    }

    func delete(_ bot: String) async throws {
        _ = try await ask("DELETE", path(bot), timeout: 600)
        details[bot] = nil; drafts[bot] = nil; problems[bot] = nil
        selected = Self.hermes.id
        await refresh()
    }

    func change(_ bot: String, _ body: [String: Any]) async throws {
        show(try JSONDecoder().decode(BotDetails.self, from: try await ask("PATCH", path(bot), body, timeout: 120)))
        if body["name"] != nil || body["about"] != nil || body["avatar"] != nil { await refresh() }
    }

    func isChanged(_ bot: String) -> Bool {
        guard let draft = drafts[bot], let now = details[bot] else { return false }
        return draft != BotDraft(now)
    }

    func save(_ bot: String) async throws {
        guard let draft = drafts[bot], let now = details[bot] else { return }
        let body = draft.changes(from: now)
        guard !body.isEmpty else { drafts[bot] = nil; return }
        do {
            try await change(bot, body)
            if drafts[bot] == draft { drafts[bot] = nil }  // you may have typed on
        } catch {
            await load(bot)  // someone else changed it: your words stay, the rest is up to date
            throw error
        }
    }

    enum Switch: String { case skills, tools, servers }

    /// Shows at once and goes back if Hermes didn't take it.
    func turn(_ kind: Switch, _ name: String, on: Bool, for bot: String) async throws {
        func set(_ value: Bool) {
            switch kind {
            case .skills: if let i = details[bot]?.skills?.firstIndex(where: { $0.name == name }) { details[bot]?.skills?[i].enabled = value }
            case .tools: if let i = details[bot]?.tools?.firstIndex(where: { $0.name == name }) { details[bot]?.tools?[i].enabled = value }
            case .servers: if let i = details[bot]?.servers?.firstIndex(where: { $0.name == name }) { details[bot]?.servers?[i].enabled = value }
            }
        }
        set(on)
        do { _ = try await ask("PUT", path(bot, kind.rawValue, name), ["enabled": on], timeout: 120) }
        catch { set(!on); throw error }
    }

    func addJob(to bot: String, name: String, prompt: String, when: String) async throws {
        _ = try await ask("POST", path(bot, "jobs"), ["name": name, "prompt": prompt, "when": when])
        await load(bot)
    }

    enum JobAction: String { case pause, resume, run }

    func job(_ id: String, _ action: JobAction, of bot: String) async throws {
        _ = try await ask("POST", path(bot, "jobs", id, action.rawValue), [:])
        await load(bot)
    }

    func deleteJob(_ id: String, of bot: String) async throws {
        _ = try await ask("DELETE", path(bot, "jobs", id))
        await load(bot)
    }
}
