import XCTest
@testable import GooglyMac

final class MoreLLMProvidersTests: XCTestCase {
    @MainActor
    func testEachPresetHostFindsItsOwnKey() {
        XCTAssertEqual(AIServices.hostKey(for: "https://openrouter.ai/api/v1"), .openrouter)
        XCTAssertEqual(AIServices.hostKey(for: "https://api.groq.com/openai/v1"), .groq)
        XCTAssertEqual(AIServices.hostKey(for: "https://api.mistral.ai/v1"), .mistral)
        XCTAssertEqual(AIServices.hostKey(for: "https://generativelanguage.googleapis.com/v1beta/openai"), .gemini)
        XCTAssertNil(AIServices.hostKey(for: "http://127.0.0.1:1234/v1"))
    }

    func testAppleTailKeepsTheNewestText() {
        XCTAssertEqual(AppleLocalLLM.tail("kurz", limit: 10), "kurz")
        XCTAssertEqual(AppleLocalLLM.tail("alt neu", limit: 3), "…neu")
    }

    func testClaudeTextAndRefusal() throws {
        let ok: [String: Any] = ["stop_reason": "end_turn",
                                 "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": "Hallo"]]]
        XCTAssertEqual(try AnthropicLLM.text(from: ok), "Hallo")
        XCTAssertThrowsError(try AnthropicLLM.text(from: ["stop_reason": "refusal", "content": []]))
    }

    func testFocusChoicesMatchTheBrain() {
        for focus in FocusProvider.allCases where focus != .followLLM {
            XCTAssertEqual(focus.resolved(defaultLLM: .hermes).rawValue, focus.rawValue)
        }
    }

    /// `BLUEY_LIVE_APPLE=1 swift test --filter MoreLLMProvidersTests` asks Apple's model on this Mac.
    func testAppleModelAnswersLive() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BLUEY_LIVE_APPLE"] == "1", "live only")
        try XCTSkipUnless(AppleLocalLLM.isAvailable, AppleLocalLLM.unavailableReason ?? "")
        let reply = try await AppleLocalLLM.complete(prompt: "Antworte nur mit: OK", instructions: "Reply with OK.")
        XCTAssertFalse(reply.isEmpty)
        print("Apple sagt:", reply)
    }
}
