import XCTest
import GooglyShared
@testable import GooglyMac

/// A fake Keramik Hub. These tests check Keramik's side of the contract; hub/tests checks the hub over real HTTP.
final class FakeHub: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var request = self.request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            request.httpBody = data
        }
        Self.requests.append(request)
        guard let (status, body) = Self.handler?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeHub.self]
        return URLSession(configuration: config)
    }
}

@MainActor
final class HermesAudioAttachmentTests: XCTestCase {
    let id = UUID(uuidString: "1FE29EA5-46F2-4D87-B62A-724478490FDE")!
    let mp3 = Data("ID3".utf8) + Data(repeating: 0xFB, count: 512)
    var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("bluey-audio-\(UUID().uuidString)")
        FakeHub.requests = []
        FakeHub.handler = nil
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private var api: HubArtifactsAPI { HubArtifactsAPI(baseURL: "https://hub.example.ts.net:8790/", key: "hub-key", session: FakeHub.session) }

    private func healthyHub() {
        FakeHub.handler = { [id, mp3] request in
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer hub-key" else { return (401, Data(#"{"error":"unauthorized"}"#.utf8)) }
            switch (request.httpMethod, request.url!.path) {
            case ("POST", "/artifacts"):
                let body = try! JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as! [String: String]
                guard body["path"] == "/home/hermes/artifacts/elevenlabs-sprachprobe.mp3" else { return (403, Data(#"{"error":"not shared"}"#.utf8)) }
                return (201, Data(#"{"id":"\#(id.uuidString.lowercased())","name":"elevenlabs-sprachprobe.mp3","mime":"audio/mpeg","size":\#(mp3.count),"created":1}"#.utf8))
            case ("GET", "/artifacts/\(id.uuidString.lowercased())"):
                return (200, mp3)
            default:
                return (404, Data(#"{"error":"no such artifact"}"#.utf8))
            }
        }
    }

    func testSuccessfulShareAndDownload() async throws {
        healthyHub()
        let attachment = try await api.share(path: "/home/hermes/artifacts/elevenlabs-sprachprobe.mp3")
        XCTAssertEqual(attachment.id, id)
        XCTAssertEqual(attachment.name, "elevenlabs-sprachprobe.mp3")
        XCTAssertEqual(attachment.mime, "audio/mpeg")
        XCTAssertEqual(attachment.origin, .hermesHub)
        let data = try await api.download(id)
        XCTAssertEqual(data, mp3)
        // The key travels only as a header, never in the URL.
        for request in FakeHub.requests { XCTAssertFalse(request.url!.absoluteString.contains("hub-key")) }
    }

    func testMissingPermission() async {
        healthyHub()
        let stranger = HubArtifactsAPI(baseURL: "https://hub.example.ts.net:8790", key: "wrong", session: FakeHub.session)
        await assertFails(with: .unauthorized) { _ = try await stranger.download(self.id) }
        await assertFails(with: .forbidden("not shared")) { _ = try await self.api.share(path: "/etc/passwd.mp3") }
    }

    func testMissingFile() async {
        FakeHub.handler = { _ in (404, Data(#"{"error":"file not found"}"#.utf8)) }
        await assertFails(with: .missing) { _ = try await self.api.download(self.id) }
        let store = WorkspaceStore(folder: folder)
        store.artifactsAPI = { self.api }
        let attachment = ChatAttachment(id: id, name: "weg.mp3", mime: "audio/mpeg", size: 3, origin: .hermesHub)
        store.apply(snapshot(with: attachment))
        let data = await store.loadAttachment(id)
        XCTAssertNil(data, "a missing file shows the player's error state instead of playing")
    }

    func testHermesReplyBecomesAudioAttachmentAndSurvivesReopening() async throws {
        healthyHub()
        let store = WorkspaceStore(folder: folder)
        store.artifactsAPI = { self.api }
        let reply = "Hier ist die Probe.\nMEDIA:/home/hermes/artifacts/elevenlabs-sprachprobe.mp3"
        let (text, attachments) = await store.collectHermesAudio(in: reply)
        XCTAssertEqual(text, "Hier ist die Probe.")
        XCTAssertEqual(attachments.map(\.id), [id])
        store.apply(snapshot(with: attachments[0]))
        let fetched = await store.prefetch(attachments[0]).value
        XCTAssertEqual(fetched, mp3)
        store.save()

        // Reopen: a fresh store from disk, with the hub gone. The chat still has the attachment and its bytes.
        FakeHub.handler = nil
        let reopened = WorkspaceStore(folder: folder)
        reopened.artifactsAPI = { self.api }
        let message = reopened.snapshot.threads.first?.messages.last
        XCTAssertEqual(message?.attachments.first?.id, id)
        XCTAssertEqual(message?.attachments.first?.origin, .hermesHub)
        let backend = LocalWorkspaceBackend(store: reopened)
        let data = await backend.attachmentData(id)
        XCTAssertEqual(data, mp3)
    }

    func testReopeningBeforeDownloadFetchesFromHub() async {
        healthyHub()
        let store = WorkspaceStore(folder: folder)
        store.artifactsAPI = { self.api }
        store.apply(snapshot(with: ChatAttachment(id: id, name: "p.mp3", mime: "audio/mpeg", size: mp3.count, origin: .hermesHub)))
        store.save()
        let reopened = WorkspaceStore(folder: folder)
        reopened.artifactsAPI = { self.api }
        let data = await reopened.loadAttachment(id)
        XCTAssertEqual(data, mp3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: reopened.attachmentURL(id).path), "kept on the Mac afterwards")
    }

    func testUnsharedPathKeepsReplyAndExplains() async {
        healthyHub()
        let store = WorkspaceStore(folder: folder)
        store.artifactsAPI = { self.api }
        let (text, attachments) = await store.collectHermesAudio(in: "Datei: /root/geheim.mp3")
        XCTAssertTrue(attachments.isEmpty)
        XCTAssertTrue(text.hasPrefix("Datei: /root/geheim.mp3"))
        XCTAssertTrue(text.contains("Audio nicht übernommen"))
    }

    // MARK: Helpers

    private func snapshot(with attachment: ChatAttachment) -> WorkspaceSnapshot {
        var thread = ChatThread(title: "Sprachprobe", model: "hermes")
        thread.messages = [ChatMessage(role: .user, text: "Spiel die Probe"),
                           ChatMessage(role: .assistant, text: "Hier ist die Probe.", attachments: [attachment], model: "hermes")]
        var snapshot = WorkspaceSnapshot()
        snapshot.threads = [thread]
        return snapshot
    }

    private func assertFails(with expected: HubArtifactsAPI.Failure, _ body: @escaping () async throws -> Void,
                             file: StaticString = #filePath, line: UInt = #line) async {
        do { try await body(); XCTFail("expected \(expected)", file: file, line: line) }
        catch let failure as HubArtifactsAPI.Failure { XCTAssertEqual(failure, expected, file: file, line: line) }
        catch { XCTFail("unexpected \(error)", file: file, line: line) }
    }
}
