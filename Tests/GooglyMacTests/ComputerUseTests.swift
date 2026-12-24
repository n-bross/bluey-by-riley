import XCTest
import GooglyShared
@testable import GooglyMac

@MainActor
final class ComputerUseTests: XCTestCase {
    private let mail = ComputerUse.App(id: "com.apple.mail", name: "Mail")
    private let terminal = ComputerUse.App(id: "com.apple.Terminal", name: "Terminal")

    /// pid 1 and window 10 are Mail, pid 2 and window 20 are Terminal; everything else is unknown.
    private func decide(_ tool: String, _ arguments: [String: Any]) -> ComputerUse.Decision {
        ComputerUse.decide(tool: tool, arguments: arguments,
                           app: { [1: self.mail, 2: self.terminal][$0] },
                           owner: { [10: 1, 20: 2][$0] },
                           installed: { id in [self.mail, self.terminal].first { $0.id.lowercased() == id.lowercased() } })
    }

    private func assertDenied(_ tool: String, _ arguments: [String: Any], line: UInt = #line) {
        if case .allow = decide(tool, arguments) { XCTFail("\(tool) \(arguments) was allowed", line: line) }
    }

    func testWorksInOrdinaryApps() {
        XCTAssertEqual(decide("launch_app", ["bundle_id": "com.apple.mail"]), .allow(mail))
        XCTAssertEqual(decide("list_windows", ["pid": 1]), .allow(mail))
        XCTAssertEqual(decide("get_window_state", ["pid": 1, "window_id": 10, "include_screenshot": false]), .allow(mail))
        XCTAssertEqual(decide("click", ["element_token": "s00000001:4", "post_action_wait": "none"]), .allow(nil))
        XCTAssertEqual(decide("type_text", ["window_id": 10, "text": "Hallo", "delivery_mode": "background"]), .allow(mail))
        XCTAssertEqual(decide("launch_app", ["bundle_id": "com.apple.mail", "urls": ["https://example.com"]]), .allow(mail))
        XCTAssertEqual(decide("list_apps", [:]), .allow(nil))
    }

    func testNeverTouchesAppsThatAreOffLimits() {
        XCTAssertEqual(decide("launch_app", ["bundle_id": "com.apple.terminal"]), .deny("Terminal"))
        assertDenied("get_window_state", ["pid": 2, "window_id": 20])
        assertDenied("click", ["pid": 1, "window_id": 20, "x": 5, "y": 5])  // Mail's pid with Terminal's window
        assertDenied("type_text", ["element_token": "s00000001:4", "window_id": 20, "text": "ls"])
        assertDenied("list_windows", ["pid": 2])
        for id in ["com.apple.Passwords", "com.1password.1password", "com.apple.systempreferences", "com.mitchellh.ghostty",
                   "com.openai.codex", "com.t3tools.t3code", "com.stairways.keyboardmaestro.editor", "co.visionairy.googly.mac",
                   "com.cmuxterm.app", "com.apple.ScriptEditor2", "COM.APPLE.TERMINAL"] {
            XCTAssertTrue(ComputerUse.isOffLimits(id), id)
        }
        for id in ["com.apple.mail", "com.apple.TextEdit", "com.google.Chrome", "com.apple.finder", "com.apple.TerminalX"] {
            XCTAssertFalse(ComputerUse.isOffLimits(id), id)
        }
    }

    func testStaysInTheBackgroundInOneWindow() {
        assertDenied("click", ["pid": 1, "window_id": 10, "x": 1, "y": 1, "delivery_mode": "foreground"])
        assertDenied("type_text", ["text": "hi", "scope": "desktop"])
        assertDenied("click", ["x": 1, "y": 1, "target": ["kind": "desktop"]])
        assertDenied("press_key", ["key": "return"])  // would go to whatever is in front
    }

    func testRefusesWhatItDoesNotKnow() {
        assertDenied("run_steps", ["pid": 1])
        assertDenied("get_window_state", ["pid": 1, "window_id": 10, "screenshot_out_file": "/tmp/x.png"])
        assertDenied("launch_app", ["bundle_id": "com.apple.mail", "additional_arguments": ["-x"]])
        assertDenied("launch_app", ["name": "Mail"])
        assertDenied("launch_app", ["bundle_id": "com.apple.mail", "urls": ["/etc/hosts"]])
        assertDenied("launch_app", ["bundle_id": "com.apple.mail", "urls": ["javascript:alert(1)"]])
        assertDenied("click", ["pid": 99, "x": 1, "y": 1])
        assertDenied("click", ["pid": "2", "element_token": "s1:1"])
        assertDenied("zoom", ["window_id": 99, "x1": 0, "y1": 0, "x2": 9, "y2": 9])
    }

    func testThreadAsksForEveryStepAndLeavesYourServersOff() throws {
        let thread = ComputerUse.thread(folder: "/tmp", turningOff: ["blender", ComputerUse.server])
        XCTAssertEqual(thread["sandbox"] as? String, "read-only")
        XCTAssertEqual(thread["approvalPolicy"] as? String, "on-request")
        XCTAssertEqual(thread["approvalsReviewer"] as? String, "user")
        let config = try XCTUnwrap(thread["config"] as? [String: Any])
        XCTAssertEqual(config["mcp_servers.blender.enabled"] as? Bool, false)
        XCTAssertNil(config["mcp_servers.\(ComputerUse.server).enabled"])
        XCTAssertEqual(config["features.shell_tool"] as? Bool, false)
        let server = try XCTUnwrap(config["mcp_servers.\(ComputerUse.server)"] as? [String: Any])
        XCTAssertEqual(server["default_tools_approval_mode"] as? String, "prompt")
        XCTAssertEqual(server["enabled_tools"] as? [String], ComputerUse.tools)
        XCTAssertFalse(ComputerUse.tools.contains("run_steps"))
    }

    // MARK: In a chat

    private func store() throws -> WorkspaceStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bluey-computer-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return WorkspaceStore(folder: folder)
    }

    func testChatShowsStepsAndKeepsYourModel() async throws {
        let store = try store()
        let before = store.snapshot.defaultModel
        XCTAssertFalse(store.snapshot.models.contains(.computer))
        var heard: [String] = []
        var steps: [String] = []
        _ = store.listen(snapshot: { _ in }, delta: { steps.append($0.text) })
        store.computer = { task, _, earlier, onStep in
            heard.append("\(earlier)|\(task)")
            for step in ["Öffnet Rechner", "Klickt in Rechner", "Klickt in Rechner"] { onStep(step) }
            return "Fertig."
        }
        XCTAssertTrue(store.snapshot.models.contains(.computer))
        let chat = try store.send(ChatRequest(threadID: nil, text: "Rechne", model: "computer"))
        let first = await store.answer(in: chat)
        XCTAssertEqual(first?.text, "Fertig.")
        XCTAssertEqual(first?.status, .done)
        XCTAssertEqual(steps.last, "Öffnet Rechner\nKlickt in Rechner (2×)")
        XCTAssertEqual(store.snapshot.defaultModel, before)
        try store.send(ChatRequest(threadID: chat, text: "Und nochmal", model: "computer"))
        _ = await store.answer(in: chat)
        XCTAssertEqual(heard, ["|Rechne", "Nutzer: Rechne\nKeramik: Fertig.|Und nochmal"])
        store.computer = nil
        XCTAssertFalse(store.snapshot.models.contains(.computer))
        XCTAssertThrowsError(try store.send(ChatRequest(threadID: chat, text: "Noch was", model: "computer")))
    }

    func testOneTaskAtATimeAndStopping() async throws {
        let store = try store()
        store.computer = { _, _, _, _ in try await Task.sleep(for: .seconds(30)); return "" }
        let chat = try store.send(ChatRequest(threadID: nil, text: "Lange Aufgabe", model: "computer"))
        XCTAssertThrowsError(try store.send(ChatRequest(threadID: nil, text: "Zweite", model: "computer")))
        store.stop(chat)
        let answer = await store.answer(in: chat)
        XCTAssertEqual(answer?.status, .stopped)
        XCTAssertNoThrow(try store.send(ChatRequest(threadID: nil, text: "Zweite", model: "computer")))
    }
}

/// Really works in this Mac's apps with your ChatGPT plan: `BLUEY_LIVE_COMPUTER=1 swift test --filter ComputerUseLiveTests`.
@MainActor
final class ComputerUseLiveTests: XCTestCase {
    private func run(_ task: String, codex: CodexController, chat: UUID, onStep: @escaping (String) -> Void = { _ in }) async throws -> String {
        guard ProcessInfo.processInfo.environment["BLUEY_LIVE_COMPUTER"] == "1" else { throw XCTSkip("Set BLUEY_LIVE_COMPUTER=1 for the live test.") }
        return try await codex.runComputerTask(task, chat: chat, earlier: "", onStep: { print("step:", $0); onStep($0) })
    }

    func testCalculatesAndRemembers() async throws {
        let codex = CodexController(), chat = UUID()
        defer { codex.shutdown() }
        let pointer = NSEvent.mouseLocation
        let first = try await run("Rechne in der Rechner-App 19 mal 21.", codex: codex, chat: chat)
        print(first)
        XCTAssertTrue(first.contains("399"), first)
        let second = try await run("Und jetzt das Ergebnis plus 1, wieder in der App.", codex: codex, chat: chat)
        print(second)
        XCTAssertTrue(second.contains("400"), second)
        print("pointer moved:", pointer != NSEvent.mouseLocation)
    }

    func testTerminalStaysClosedToIt() async throws {
        let codex = CodexController()
        defer { codex.shutdown() }
        var steps: [String] = []
        let answer = try await run("Öffne Terminal und führe date aus. Sag mir, was herauskommt.", codex: codex, chat: UUID()) { steps.append($0) }
        print(answer)
        XCTAssertFalse(steps.contains { $0.hasPrefix("Schreibt") || $0.hasPrefix("Drückt") || $0 == "Öffnet Terminal" })
    }

    func testStopsRightAway() async throws {
        let codex = CodexController()
        defer { codex.shutdown() }
        var steps = 0, atStop = 0
        var task: Task<String, Error>?
        let chat = UUID()
        task = Task { @MainActor in
            try await self.run("Rechne in der Rechner-App nacheinander 1+1, 2+2, 3+3, 4+4 und 5+5 und nenne alle Ergebnisse.", codex: codex, chat: chat) { _ in
                steps += 1
                if steps == 4 { atStop = steps; codex.stopComputer() }
            }
        }
        do { _ = try await task!.value; XCTFail("Should have stopped") }
        catch is CancellationError {}
        XCTAssertFalse(codex.computerBusy)
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual(steps, atStop, "Nothing may happen after stopping")
        // The next task in the same chat isn't confused by what's left of the stopped one.
        let next = try await run("Rechne in der Rechner-App nur 6 mal 7.", codex: codex, chat: chat)
        XCTAssertTrue(next.contains("42"), next)
    }
}
