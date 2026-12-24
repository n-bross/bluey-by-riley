import XCTest
import GooglyShared
@testable import GooglyMac

/// A real message to a real bot through the real Keramik Hub. Skipped unless asked for:
///   BLUEY_LIVE_HUB=https://<host>:8790 BLUEY_LIVE_BOT=builder swift test --filter HermesBotLiveTests
/// Authenticates like the app (Tailscale identity; BLUEY_LIVE_HUB_KEY only if the hub needs a key).
@MainActor
final class HermesBotLiveTests: XCTestCase {
    func testABotAnswersInItsOwnChat() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let hub = env["BLUEY_LIVE_HUB"], let id = env["BLUEY_LIVE_BOT"] else {
            throw XCTSkip("Set BLUEY_LIVE_HUB and BLUEY_LIVE_BOT for the live test.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bluey-live-\(UUID().uuidString)")
        HubSettings.url = hub
        HubSettings.key = env["BLUEY_LIVE_HUB_KEY"] ?? ""
        defer {
            ["hubURL", "hubKey"].forEach(UserDefaults.standard.removeObject)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = WorkspaceStore(folder: folder)
        let gateway = HermesGateway(historyFile: folder.appendingPathComponent("runs.json"))
        store.enableHermes(gateway)
        await store.refreshBots()
        let bots = try XCTUnwrap(store.snapshot.bots)
        for bot in bots { print("Bot: \(bot.id) | \(bot.name) | \(bot.about ?? "-") | \(bot.avatar?.count ?? 0) bytes") }
        let bot = try XCTUnwrap(bots.first { $0.id == id })
        if let copy = env["BLUEY_LIVE_BOTS_FILE"] { try JSONEncoder().encode(bots).write(to: URL(fileURLWithPath: copy)) }

        let chat = try store.send(ChatRequest(threadID: nil, text: "Kurzer Verbindungstest. Antworte nur mit deinem Namen, ohne Werkzeuge.", model: bot.model))
        let answer = await store.answer(in: chat)
        XCTAssertEqual(answer?.status, .done, answer?.error ?? "")
        print("Answer: \(answer?.text ?? "-")")
        let key = HermesHistory.sessionID(chat)
        let there = await gateway.session(key, bot: id), here = await gateway.session(key)
        XCTAssertNotNil(there, "the chat is in the bot's own history")
        XCTAssertNil(here, "and not in Hermes' own")
        let models = try await gateway.modelCatalog(bot: id)
        XCTAssertFalse(models.providers.isEmpty)
        _ = await gateway.changeSession(key, bot: id, ["hidden": true])
    }
}
