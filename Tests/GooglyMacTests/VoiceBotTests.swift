import XCTest
import GooglyShared
@testable import GooglyMac

@MainActor
final class VoiceBotTests: XCTestCase {
    private var hint: [String: Any]? {
        let tool = RealtimeHost.hermesTools.first { $0["name"] as? String == "hermes" }
        return ((tool?["parameters"] as? [String: Any])?["properties"] as? [String: Any])?["bot"] as? [String: Any]
    }

    override func tearDown() async throws { RealtimeHost.bots = { [] } }

    func testVoiceCanAskForABotByName() {
        XCTAssertNil(hint, "no bots, nothing to choose")
        RealtimeHost.bots = { [HermesBot(id: "t3-coder", name: "T3 Coder", about: "Schreibt Code"), HermesBot(id: "builder", name: "Builder")] }
        XCTAssertEqual(hint?["enum"] as? [String], ["t3-coder", "builder"])
        XCTAssertTrue((hint?["description"] as? String)?.contains("t3-coder = T3 Coder (Schreibt Code); builder = Builder") == true)
    }
}
