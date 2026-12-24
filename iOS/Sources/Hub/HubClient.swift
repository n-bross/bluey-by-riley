import Foundation
import Security

// MARK: - Models

/// A Hermes conversation (any surface: this app, Keramik, Discord, the CLI…).
struct HermesSession: Identifiable, Equatable {
    var id: String
    var title: String
    var preview: String
    var source: String
    var lastActive: Date
    var messageCount: Int
    var pinned: Bool
    /// The bot it is with; nil for Hermes itself.
    var bot: String?

    init?(_ json: [String: Any], bot: String? = nil) {
        guard let id = json["id"] as? String else { return nil }
        if json["hidden"] as? Bool == true || json["is_internal_child"] as? Bool == true { return nil }
        self.id = id
        self.bot = bot
        let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let preview = (json["preview"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
        self.title = title.isEmpty ? (preview.isEmpty ? "Neuer Chat" : String(preview.prefix(60))) : title
        self.preview = preview
        self.source = json["source"] as? String ?? "api_server"
        let last = (json["last_active"] as? Double) ?? (json["started_at"] as? Double) ?? 0
        self.lastActive = Date(timeIntervalSince1970: last)
        self.messageCount = json["message_count"] as? Int ?? 0
        self.pinned = json["pinned"] as? Bool ?? false
    }

    /// Chats started from this app or Keramik can be continued here; other surfaces (Discord…) are read-only.
    var writable: Bool { source == "api_server" }
    var isJournal: Bool { ["keramik-journal-", "lotse-journal-", "bluey-journal-"].contains { id.hasPrefix($0) } }
}

struct HermesMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant, tool, system }
    var id: String
    var role: Role
    var text: String
    var toolName: String?
    var date: Date

    init?(_ json: [String: Any]) {
        guard let roleText = json["role"] as? String, let role = Role(rawValue: roleText) else { return nil }
        if json["display_kind"] as? String == "internal_notification", role == .user {
            // Keramik's own probe/background prompts: still the user's words, keep them.
        }
        let content = json["content"] as? String ?? ""
        let tool = json["tool_name"] as? String
        if role == .assistant, content.isEmpty, json["tool_calls"] != nil, !(json["tool_calls"] is NSNull) {
            // The assistant only called tools here; the tool rows show that.
            return nil
        }
        if role == .system { return nil }
        self.id = "\(json["id"] ?? UUID().uuidString)"
        self.role = role
        self.text = content
        self.toolName = tool
        self.date = Date(timeIntervalSince1970: json["timestamp"] as? Double ?? 0)
    }

    init(id: String, role: Role, text: String, toolName: String? = nil, date: Date = Date()) {
        self.id = id; self.role = role; self.text = text; self.toolName = toolName; self.date = date
    }
}

// MARK: - Config

/// Where the hub is and its key. Saved in the phone's Keychain; the Mac can send it over the paired link.
struct HubConfig: Codable, Equatable {
    var url: String
    var key: String

    private static let account = "bluey-hub"

    static func load() -> HubConfig? {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "co.visionairy.googly.hub", kSecAttrAccount as String: account,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        q = [:]
        return try? JSONDecoder().decode(HubConfig.self, from: data)
    }

    func save() {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "co.visionairy.googly.hub", kSecAttrAccount as String: Self.account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = try? JSONEncoder().encode(self)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Client

enum HubError: LocalizedError {
    case notConfigured, unreachable(String), refused(Int, String)
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Verbinde den Hub zuerst in den Einstellungen."
        case .unreachable(let why): return "Hub nicht erreichbar (\(why)). Ist Tailscale aktiv?"
        case .refused(let code, let why): return "Hub-Fehler \(code): \(why.prefix(160))"
        }
    }
}

@MainActor
final class HubClient: ObservableObject {
    @Published private(set) var config: HubConfig? = HubClient.initialConfig()

    /// Saved config; debug builds also accept `-hubURL … -hubKey …` launch arguments (simulator tests).
    private static func initialConfig() -> HubConfig? {
        #if DEBUG
        if let url = UserDefaults.standard.string(forKey: "hubURL") {
            return HubConfig(url: url, key: UserDefaults.standard.string(forKey: "hubKey") ?? "")
        }
        #endif
        return HubConfig.load()
    }
    @Published private(set) var online = false
    @Published private(set) var problem: String?
    @Published var sessions: [HermesSession] = []
    @Published private(set) var bots: [HermesBot] = []
    private var botSessions: [HermesSession] = []
    private var botRound = 0
    @Published private(set) var pendingSessions: [String: HermesSession] = [:]
    @Published private(set) var draftSessions: [String: HermesSession] = [:]

    /// Making, changing and looking into bots.
    private(set) lazy var botCenter: BotCenter = {
        let center = BotCenter()
        center.bots = bots
        center.hub = { [weak self] in self?.config.map { ($0.url, $0.key) } }
        center.onBots = { [weak self] in self?.bots = $0 }
        return center
    }()

    private var conversations: [String: HubThreadConversation] = [:]
    private var poller: Task<Void, Never>?

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    func configure(_ config: HubConfig) {
        config.save()
        if self.config?.url != config.url {
            conversations.removeAll()
            pendingSessions.removeAll()
            draftSessions.removeAll()
        }
        self.config = config
        Task { await refreshSessions() }
    }

    // MARK: Plumbing

    private func request(_ path: String, method: String = "GET", body: Any? = nil) throws -> URLRequest {
        // Built as text so query strings ("?limit=…") survive.
        guard let config, let url = URL(string: config.url.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + path) else {
            throw HubError.notConfigured
        }
        var r = URLRequest(url: url)
        r.httpMethod = method
        // Through `tailscale serve` your Tailscale identity is enough; a key is only needed otherwise.
        if !config.key.isEmpty { r.setValue("Bearer \(config.key)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func call(_ path: String, method: String = "GET", body: Any? = nil) async throws -> Any {
        let r = try request(path, method: method, body: body)
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: r) }
        catch { online = false; problem = HubError.unreachable(error.localizedDescription).localizedDescription; throw HubError.unreachable(error.localizedDescription) }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        online = true; problem = nil
        let json = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) ?? [:]
        guard (200..<300).contains(code) else {
            let message = ((json as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
                ?? (json as? [String: Any])?["error"] as? String ?? String(data: data, encoding: .utf8) ?? ""
            throw HubError.refused(code, message)
        }
        return json
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: Any) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed]))
    }

    // MARK: Audio from Hermes

    private var sharedArtifacts: [String: ChatAttachment] = [:]
    private var artifactBytes: [UUID: Data] = [:]

    /// Asks the hub to share a file Hermes made (only allowed audio in its artifact folders). The server path stays here.
    func shareArtifact(_ path: String) async throws -> ChatAttachment {
        if let known = sharedArtifacts[path] { return known }
        let json = try await call("artifacts", method: "POST", body: ["path": path])
        guard let o = json as? [String: Any], let id = (o["id"] as? String).flatMap(UUID.init(uuidString:)),
              let name = o["name"] as? String else { throw HubError.refused(502, "Unerwartete Antwort") }
        let attachment = ChatAttachment(id: id, name: name, mime: o["mime"] as? String ?? ChatAttachment.mime(forName: name),
                                        size: o["size"] as? Int ?? 0, origin: .hermesHub)
        sharedArtifacts[path] = attachment
        return attachment
    }

    /// The shared file's bytes; nil when the hub refuses or the file is gone. Keeps the last few in memory.
    func artifactData(_ id: UUID) async -> Data? {
        if let data = artifactBytes[id] { return data }
        guard let r = try? request("artifacts/\(id.uuidString.lowercased())"),
              let (data, response) = try? await session.data(for: r),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty, data.count <= 10_000_000 else { return nil }
        if artifactBytes.count >= 6 { artifactBytes.removeAll() }
        artifactBytes[id] = data
        return data
    }

    // MARK: Sync

    /// Light polling while the app is open.
    func startPolling() {
        poller?.cancel()
        poller = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.config != nil { await self.refreshSessions() }
                try? await Task.sleep(for: .seconds(8))
            }
        }
    }

    func stopPolling() { poller?.cancel(); poller = nil }

    // MARK: Hermes threads

    func conversation(for sessionID: String, bot: String? = nil, fresh: Bool) -> HubThreadConversation {
        if let conversation = conversations[sessionID] { return conversation }
        let conversation = HubThreadConversation(hub: self, sessionID: sessionID, bot: bot, fresh: fresh)
        conversations[sessionID] = conversation
        return conversation
    }

    func updateDraft(_ conversation: HubThreadConversation) {
        let id = conversation.sessionID
        guard conversations[id] === conversation else { return }
        let text = conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if conversation.isLocalDraft, !text.isEmpty || conversation.options != HermesChatOptions() {
            draftSessions[id] = HermesSession([
                "id": id,
                "preview": text,
                "last_active": Date().timeIntervalSince1970
            ], bot: conversation.bot)
        } else {
            draftSessions[id] = nil
        }
    }

    func discardDraft(_ id: String) {
        guard draftSessions[id] != nil, pendingSessions[id] == nil else { return }
        conversations[id] = nil
        draftSessions[id] = nil
    }

    func markPending(_ conversation: HubThreadConversation, text: String) {
        let id = conversation.sessionID
        guard conversations[id] === conversation, let row = HermesSession([
            "id": id,
            "source": "api_server",
            "preview": text,
            "last_active": Date().timeIntervalSince1970
        ], bot: conversation.bot) else { return }
        pendingSessions[id] = row
    }

    func clearPending(_ conversation: HubThreadConversation) {
        let id = conversation.sessionID
        guard conversations[id] === conversation else { return }
        pendingSessions[id] = nil
    }

    func refreshSessions() async {
        guard let json = try? await call("hermes/api/sessions", body: nil) as? [String: Any],
              let data = json["data"] as? [[String: Any]] else { return }
        // Bots change rarely: look every eighth time, about once a minute.
        if botRound % 8 == 0 { await refreshBots() }
        botRound += 1
        sessions = (data.compactMap { HermesSession($0) } + botSessions).sorted { $0.lastActive > $1.lastActive }
    }

    /// Hermes' bots and their chats. An older hub doesn't know them.
    private func refreshBots() async {
        guard let json = try? await call("bots") as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: json),
              let found = try? HermesBot.list(from: data) else { return }
        if bots != found { bots = found }
        var all: [HermesSession] = []
        for bot in found {
            let list = (try? await call("hermes/" + HermesBot.path("api/sessions?limit=20", bot: bot.id)) as? [String: Any])?["data"] as? [[String: Any]]
            // Only what you wrote there from one of the apps; bots also keep notes of their own work.
            all += (list ?? []).compactMap { HermesSession($0, bot: bot.id) }.filter(\.writable)
        }
        botSessions = all
    }

    /// The bot's chats are read again with the next refresh.
    func botAnswered() { botRound = 0 }

    func messages(of sessionID: String, bot: String? = nil) async throws -> [HermesMessage] {
        let encoded = sessionID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionID
        guard let json = try await call("hermes/" + HermesBot.path("api/sessions/\(encoded)/messages?limit=200&order=latest", bot: bot)) as? [String: Any],
              let data = json["data"] as? [[String: Any]] else { return [] }
        return data.compactMap(HermesMessage.init).sorted { $0.date < $1.date }
    }

    func modelCatalog(bot: String? = nil) async throws -> HermesModelCatalog {
        try decode(HermesModelCatalog.self, try await call("hermes/" + HermesBot.path("api/model/options?include_unconfigured=false", bot: bot)))
    }

    /// Starts a Hermes run in a thread. Returns the run id.
    func send(_ text: String, session sessionID: String, bot: String? = nil, options: HermesChatOptions = HermesChatOptions()) async throws -> String {
        let instructions = """
        The user is writing from the Keramik app on their iPhone (a chat like T3 Code's, with their notes and todos). \
        Answer in Markdown, concise. Their notes and todos live in Keramik Hub: use the `bluey-hub` command \
        (see the bluey-hub skill) to read or change them when asked. To give the user an audio file, keep it in \
        ~/artifacts (or your audio cache) and put its absolute path on its own line as MEDIA:/path; Keramik shows a player.
        """
        var body = options.requestFields
        body["input"] = text
        body["session_id"] = sessionID
        body["instructions"] = instructions
        guard let json = try await call("hermes/" + HermesBot.path("v1/runs", bot: bot), method: "POST", body: body) as? [String: Any],
              let id = json["run_id"] as? String else { throw HubError.refused(0, "no run id") }
        return id
    }

    /// Live events of a run (`message.delta`, `tool.started`, `run.completed`, …) as dictionaries.
    func events(of runID: String, bot: String? = nil) -> AsyncThrowingStream<[String: Any], Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var r = try request("hermes/" + HermesBot.path("v1/runs/\(runID)/events", bot: bot))
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    r.timeoutInterval = 900
                    let (bytes, _) = try await session.bytes(for: r)
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] {
                            continuation.yield(obj)
                            let event = obj["event"] as? String ?? ""
                            if ["run.completed", "run.failed", "run.cancelled", "run.interrupted"].contains(event) { break }
                        }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The run's waiting approvals/questions (same shape as the Mac's).
    func pending(of runID: String, bot: String? = nil) async -> [HermesPrompt] {
        guard let json = try? await call("hermes/" + HermesBot.path("v1/runs/\(runID)", bot: bot)) as? [String: Any] else { return [] }
        return ((json["pending_controls"] as? [[String: Any]]) ?? []).compactMap(HermesPrompt.init(control:))
    }

    func respond(runID: String, bot: String? = nil, prompt: HermesPrompt, choice: String) async throws {
        var body: [String: Any] = ["request_id": prompt.id]
        if prompt.generation > 0 { body["execution_generation"] = prompt.generation }
        body[prompt.kind == .approval ? "choice" : "answer"] = choice
        _ = try await call("hermes/" + HermesBot.path("v1/runs/\(runID)/\(prompt.kind == .approval ? "approval" : "clarify")", bot: bot), method: "POST", body: body)
    }

    func stop(runID: String, bot: String? = nil) async {
        _ = try? await call("hermes/" + HermesBot.path("v1/runs/\(runID)/stop", bot: bot), method: "POST", body: [:])
    }

    func newSessionID() -> String { "app-" + UUID().uuidString.prefix(8).lowercased() }

    /// Tasks, notes and the pomodoro (see WorkspaceSync).
    func exchangeWorkspace(_ data: Data) async throws -> Data {
        var r = try request("workspace", method: "POST")
        r.httpBody = data
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (answer, response) = try await session.data(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw HubError.refused(code, "") }
        return answer
    }

    func screenRequest() throws -> URLRequest {
        var screen = try request("screen")
        screen.cachePolicy = .reloadIgnoringLocalCacheData
        return screen
    }

    func health() async -> Bool {
        (try? await call("health")) != nil
    }
}
