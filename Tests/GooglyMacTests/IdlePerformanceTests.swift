import XCTest
import GooglyShared
@testable import GooglyMac

/// Guards the idle-CPU fixes: nothing may republish or redraw every second / every frame without a change.
final class IdlePerformanceTests: XCTestCase {
    @MainActor func testHeartbeatWithoutSessionPublishesOnConnectAndAsBoundedKeepAlive() {
        var time = 100.0
        let app = FocusCompanion(now: { time }, permission: { true }, hasKey: { true }, screenUnlocked: { true },
            capture: { ScreenSnapshot(jpeg: Data(), lines: [], size: .zero) },
            classify: { _, _, _ in throw CancellationError() },
            prepareNudge: { _, _ in FocusAPI.Nudge(message: "", target: nil) }, showsCountdown: false,
            historyFile: URL(fileURLWithPath: "/tmp/bluey-idle-heartbeat.json"), settings: nil)
        var published = 0
        app.onChange = { _ in published += 1 }
        for _ in 0..<30 { time += 1; app.heartbeat() }
        // The phone drops a snapshot after 5 s, so an idle state is resent every 3 s, not every second.
        XCTAssertEqual(published, 10, "Connect, then one keep-alive snapshot per 3 s")
        app.disconnected()
        let afterDisconnect = published
        app.heartbeat()
        XCTAssertEqual(published, afterDisconnect + 1, "Reconnecting publishes once again")
    }

    func testRestingCursorEngineIsQuietOnlyWhenTuckedAway() {
        let engine = CursorEngine()
        engine.setMode(.following)
        var now = 10.0
        // Let it settle into its tucked spot and fade out.
        for _ in 0..<600 { now += 1.0 / 60; engine.step(dt: 1.0 / 60, now: now, mouse: .zero, bounds: CGSize(width: 1440, height: 900)) }
        XCTAssertTrue(engine.isResting(now))
        engine.setMode(.pinned(CGPoint(x: 400, y: 300)))
        now += 1.0 / 60
        engine.step(dt: 1.0 / 60, now: now, mouse: .zero, bounds: CGSize(width: 1440, height: 900))
        XCTAssertFalse(engine.isResting(now), "Pointing needs the full frame rate")
        engine.setMode(.following)
        engine.talkUntil = now + 3
        XCTAssertFalse(engine.isResting(now), "Talking needs the full frame rate")
    }
}
