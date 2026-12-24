import AVFoundation
import XCTest
@testable import GooglyMac

/// M5: the raw audio survives a crash, is recovered into the meeting, TypeWhisper answers are understood,
/// and the read-only meetings API (used by the MCP server) shapes its answers correctly.
@available(macOS 15, *)
final class MeetingBackupTests: XCTestCase {
    override func setUp() async throws { useOwnNotesFolder() }

    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bluey-backup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// 100 ms of a 440 Hz tone as a PCM sample buffer, like ScreenCaptureKit delivers.
    private func toneBuffer(index: Int, rate: Double = 48_000) throws -> CMSampleBuffer {
        let frames = Int(rate / 10)
        var asbd = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                               mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var samples = (0..<frames).map { Float(sin(Double(index * frames + $0) * 2 * .pi * 440 / rate)) * 0.3 }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: frames * 4, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: frames * 4, flags: 0,
                                           blockBufferOut: &block)
        samples.withUnsafeMutableBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!,
                                                                           offsetIntoDestination: 0, dataLength: frames * 4) }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!,
                                                             sampleCount: frames,
                                                             presentationTimeStamp: CMTime(value: CMTimeValue(index * frames), timescale: CMTimeScale(rate)),
                                                             packetDescriptions: nil, sampleBufferOut: &buffer)
        return try XCTUnwrap(buffer)
    }

    func testUnfinishedChunkIsStillPlayableAfterACrash() throws {
        let folder = try tempFolder()
        let track = try MeetingAudio.Track(folder: folder, source: .microphone, firstBuffer: toneBuffer(index: 0))
        for i in 0..<60 {  // 6 s of audio, never finished (as if Keramik crashed)
            while !track.isReadyForMore { usleep(1_000) }
            try track.append(toneBuffer(index: i))
            usleep(20_000)
        }
        Thread.sleep(forTimeInterval: 2.5)  // let at least one fragment reach the disk
        let url = folder.appendingPathComponent(track.clip.filename)
        let copy = folder.appendingPathComponent("crashed.m4a")
        try FileManager.default.copyItem(at: url, to: copy)
        let file = try AVAudioFile(forReading: copy)
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        XCTAssertGreaterThan(seconds, 2, "Fragments must make the unfinished file readable")
    }

    func testOrphanAudioFilesAreRecoveredAsUntranscribedClips() throws {
        let folder = try tempFolder()
        let payload = Data(repeating: 1, count: 4_096)
        try payload.write(to: folder.appendingPathComponent("microphone-A.m4a"))
        try payload.write(to: folder.appendingPathComponent("system-B.m4a"))
        try payload.write(to: folder.appendingPathComponent("system-known.m4a"))
        try Data(repeating: 1, count: 100).write(to: folder.appendingPathComponent("system-empty.m4a"))
        try payload.write(to: folder.appendingPathComponent("notes.txt"))
        let found = MeetingSession.orphanClips(in: folder, known: ["system-known.m4a"])
        XCTAssertEqual(Set(found.map(\.filename)), ["microphone-A.m4a", "system-B.m4a"])
        XCTAssertTrue(found.allSatisfy { $0.transcript == nil })
        XCTAssertEqual(found.first { $0.filename == "microphone-A.m4a" }?.source, .microphone)
    }

    func testTypeWhisperJSONAndFailuresAreUnderstood() throws {
        let result = try TypeWhisper.parse(Data(#"{"duration":1.9,"engine":"speechAnalyzer","language":"de","model":"speechanalyzer-de_DE","processing_time":0.08,"text":"Hallo, das ist ein Test."}"#.utf8))
        XCTAssertEqual(result.text, "Hallo, das ist ein Test.")
        XCTAssertEqual(result.engine, "speechAnalyzer")
        XCTAssertEqual(result.processingTime ?? 0, 0.08, accuracy: 0.001)
        XCTAssertThrowsError(try TypeWhisper.parse(Data("Error: boom".utf8)))
        XCTAssertEqual(TypeWhisper.failure(exitCode: 1, stderr: "Error: Could not connect to TypeWhisper (is it running?)"),
                       .notRunning("Error: Could not connect to TypeWhisper (is it running?)"))
        if case .failed = TypeWhisper.failure(exitCode: 2, stderr: "Unsupported audio format") {} else {
            XCTFail("Other errors are plain failures")
        }
    }

    func testMeetingsAPIServesLiveTranscriptListAndReadByPrefix() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var live = MeetingSession(title: "Design-Review", started: start)
        live.clips = [
            MeetingAudio.Clip(source: .microphone, filename: "microphone-1.m4a", started: start.addingTimeInterval(30), transcript: "Hallo zusammen"),
            MeetingAudio.Clip(source: .system, filename: "system-1.m4a", started: start.addingTimeInterval(60), transcript: "Wir starten mit dem Redesign"),
            MeetingAudio.Clip(source: .system, filename: "system-2.m4a", started: start.addingTimeInterval(90), transcript: nil),
        ]
        live.tasks = [MeetingTask(title: "Farben prüfen")]
        let old = MeetingSession(title: "Altes Meeting", started: start.addingTimeInterval(-86_400), manualNotes: "Budget")
        let snapshot = MeetingAPI.Snapshot(live: live, recording: true, transcribing: false, error: nil,
                                           archive: [old], now: start.addingTimeInterval(100), engine: "typewhisper")

        let status = try XCTUnwrap(MeetingAPI.respond(path: "/api/meetings/status", query: [:], snapshot: snapshot))
        XCTAssertEqual(status.body["recording"] as? Bool, true)
        XCTAssertEqual(status.body["engine"] as? String, "typewhisper")

        let recent = try XCTUnwrap(MeetingAPI.respond(path: "/api/meetings/live", query: ["since_seconds": "50"], snapshot: snapshot))
        let segments = try XCTUnwrap(recent.body["segments"] as? [[String: Any]])
        XCTAssertEqual(segments.map { $0["text"] as? String }, ["Wir starten mit dem Redesign"])
        XCTAssertEqual(segments.first?["offsetSeconds"] as? Double, 60)
        XCTAssertEqual(segments.first?["speaker"] as? String, "Call (Mac-Audio)")

        let last = try XCTUnwrap(MeetingAPI.respond(path: "/api/meetings/live", query: ["last_n_segments": "1"], snapshot: snapshot))
        XCTAssertEqual((last.body["segments"] as? [[String: Any]])?.count, 1)

        let list = try XCTUnwrap(MeetingAPI.respond(path: "/api/meetings", query: ["query": "budget"], snapshot: snapshot))
        XCTAssertEqual((list.body["meetings"] as? [[String: Any]])?.map { $0["title"] as? String }, ["Altes Meeting"])

        let read = try XCTUnwrap(MeetingAPI.respond(path: "/api/meetings/\(live.shortTag)", query: [:], snapshot: snapshot))
        XCTAssertEqual(read.status, 200)
        XCTAssertEqual((read.body["tasks"] as? [[String: Any]])?.first?["title"] as? String, "Farben prüfen")
        XCTAssertEqual((read.body["segments"] as? [[String: Any]])?.count, 2)

        XCTAssertEqual(MeetingAPI.respond(path: "/api/meetings/deadbeef", query: [:], snapshot: snapshot)?.status, 404)
        XCTAssertNil(MeetingAPI.respond(path: "/api/state", query: [:], snapshot: snapshot))

        let idle = MeetingAPI.Snapshot(live: nil, recording: false, transcribing: false, error: nil, archive: [old])
        XCTAssertEqual(MeetingAPI.respond(path: "/api/meetings/live", query: [:], snapshot: idle)?.body["recording"] as? Bool, false)
    }
}
