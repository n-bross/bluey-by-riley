import XCTest
@testable import GooglyShared

final class HermesArtifactsTests: XCTestCase {
    func testFindsAudioPathsInHermesReplies() {
        let reply = """
        Hier ist die Sprachprobe: `/home/hermes/artifacts/elevenlabs-sprachprobe.mp3`.
        [[audio_as_voice]]
        MEDIA:/home/hermes/.hermes/audio_cache/tts_20261203.ogg
        Noch mal: /home/hermes/artifacts/elevenlabs-sprachprobe.mp3
        Kein Audio: /home/hermes/notes.txt, relativ: artifacts/x.mp3, Trick: /home/hermes/../etc/x.mp3
        """
        XCTAssertEqual(HermesArtifacts.audioPaths(in: reply), [
            "/home/hermes/artifacts/elevenlabs-sprachprobe.mp3",
            "/home/hermes/.hermes/audio_cache/tts_20261203.ogg",
        ])
    }

    func testSlashHeavyTextWithoutAudioStaysFast() {
        let text = String(repeating: "/a", count: 5_000) + "/x.txt " + String(repeating: "/", count: 5_000)
        let start = Date()
        XCTAssertEqual(HermesArtifacts.audioPaths(in: text), [])
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    func testRemovesOnlyMediaTagsOfSharedFiles() {
        let reply = "Fertig.\n[[audio_as_voice]]\nMEDIA:/a/one.mp3\nMEDIA:/a/two.mp3"
        XCTAssertEqual(HermesArtifacts.removingMediaTags(from: reply, paths: ["/a/one.mp3"]), "Fertig.\nMEDIA:/a/two.mp3")
        XCTAssertEqual(HermesArtifacts.removingMediaTags(from: reply, paths: []), reply)
    }

    func testOlderAttachmentsWithoutOriginStillDecode() throws {
        let old = #"{"id":"6F9619FF-8B86-4011-B42D-00C04FC964FF","name":"a.png","mime":"image/png","size":3}"#
        let decoded = try WorkspaceCoding.decoder.decode(ChatAttachment.self, from: Data(old.utf8))
        XCTAssertNil(decoded.origin)
        let audio = ChatAttachment(name: "probe.mp3", mime: "audio/mpeg", size: 10, origin: .hermesHub)
        let roundTrip = try WorkspaceCoding.decoder.decode(ChatAttachment.self, from: WorkspaceCoding.encoder.encode(audio))
        XCTAssertEqual(roundTrip, audio)
        XCTAssertTrue(roundTrip.isAudio)
        XCTAssertEqual(ChatAttachment.mime(forName: "x.MP3"), "audio/mpeg")
    }

    func testOlderClientSendingThreadBackKeepsAttachmentOrigin() {
        let audio = ChatAttachment(name: "probe.mp3", mime: "audio/mpeg", size: 10, origin: .hermesHub)
        var thread = ChatThread(title: "Probe", model: "hermes")
        thread.messages = [ChatMessage(role: .assistant, text: "Hier:", attachments: [audio])]
        var mac = WorkspaceSnapshot(); mac.threads = [thread]
        // An old iPhone build adds a message and returns the thread without `origin`.
        var phone = thread
        phone.messages[0].attachments[0].origin = nil
        phone.messages.append(ChatMessage(role: .assistant, text: "Hi!"))
        phone.updatedAt = thread.updatedAt.addingTimeInterval(5)
        var incoming = WorkspaceSnapshot(); incoming.threads = [phone]
        mac.merge(incoming)
        XCTAssertEqual(mac.threads[0].messages.count, 2)
        XCTAssertEqual(mac.threads[0].messages[0].attachments[0].origin, .hermesHub)
    }
}
