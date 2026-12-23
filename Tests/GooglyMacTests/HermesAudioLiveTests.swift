import XCTest
import AVFoundation
import GooglyShared
@testable import GooglyMac

/// End to end against the real Keramik Hub and a real file on the Hermes server. Skipped unless asked for:
///   BLUEY_LIVE_HUB=https://<host>:8790 BLUEY_LIVE_AUDIO_PATH=/home/hermes/artifacts/<file>.mp3 \
///     swift test --filter HermesAudioLiveTests
/// Authenticates like the app (Tailscale identity; BLUEY_LIVE_HUB_KEY only if the hub needs a key).
/// The sample is played out loud for about two seconds.
@MainActor
final class HermesAudioLiveTests: XCTestCase {
    func testRealVoiceSampleFromHermesPlaysAfterReopening() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let hub = env["BLUEY_LIVE_HUB"], let path = env["BLUEY_LIVE_AUDIO_PATH"] else {
            throw XCTSkip("Set BLUEY_LIVE_HUB and BLUEY_LIVE_AUDIO_PATH for the live test.")
        }
        let api = HubArtifactsAPI(baseURL: hub, key: env["BLUEY_LIVE_HUB_KEY"] ?? "", session: .shared)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bluey-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        // 1. Hermes' reply mentions the server path; Keramik turns it into an attachment through the hub.
        let store = WorkspaceStore(folder: folder)
        store.artifactsAPI = { api }
        let (text, attachments) = await store.collectHermesAudio(in: "Hier ist die Sprachprobe:\nMEDIA:\(path)")
        XCTAssertEqual(text, "Hier ist die Sprachprobe:")
        let attachment = try XCTUnwrap(attachments.first, text)
        XCTAssertEqual(attachment.mime, "audio/mpeg")
        XCTAssertEqual(attachment.origin, .hermesHub)
        var thread = ChatThread(title: "Sprachprobe", model: "hermes")
        thread.messages = [ChatMessage(role: .assistant, text: text, attachments: attachments, model: "hermes")]
        var snapshot = WorkspaceSnapshot(); snapshot.threads = [thread]
        store.apply(snapshot)
        let downloaded = await store.prefetch(attachment).value
        XCTAssertEqual(downloaded?.count, attachment.size)
        store.save()

        // 2. Reopen the chat from disk and play it the way the chat player does.
        let reopened = WorkspaceStore(folder: folder)
        reopened.artifactsAPI = { nil }  // no hub needed any more
        XCTAssertEqual(reopened.snapshot.threads.first?.messages.first?.attachments.first?.id, attachment.id)
        let loaded = await LocalWorkspaceBackend(store: reopened).attachmentData(attachment.id)
        let data = try XCTUnwrap(loaded)
        let duration = try AVAudioPlayer(data: data).duration
        XCTAssertGreaterThan(duration, 1)
        print("Live sample: \(attachment.name), \(data.count) bytes, \(String(format: "%.1f", duration)) s")

        let playback = ChatAudioPlayback.shared
        try playback.toggle(attachment.id, data: data)
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(playback.isPlaying)
        XCTAssertGreaterThan(playback.elapsed, 1.0, "playback position advances")
        try playback.toggle(attachment.id, data: data)  // pause
        XCTAssertFalse(playback.isPlaying)
        playback.stop()
    }
}
