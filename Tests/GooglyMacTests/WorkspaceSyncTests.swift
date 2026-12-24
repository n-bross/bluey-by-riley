import XCTest
import GooglyShared
@testable import GooglyMac

/// Tasks and notes meet in the hub: whoever was offline catches up, and nothing is sent twice.
@MainActor
final class WorkspaceSyncTests: XCTestCase {
    /// What `POST /workspace` does, in memory.
    private final class Hub {
        var store = "a", seq = 0
        var all = WorkspaceSnapshot()
        var changed: [UUID: Int] = [:]
        var online = true
        /// Items that arrived, over every request.
        var received = 0

        struct Ask: Decodable { var store: String?; var after: Int }

        func answer(_ data: Data) throws -> Data {
            guard online else { throw URLError(.notConnectedToInternet) }
            let ask = try WorkspaceCoding.decoder.decode(Ask.self, from: data)
            let news = try WorkspaceCoding.decoder.decode(WorkspaceSnapshot.self, from: data)
            for todo in news.todos where todo.updatedAt > all.todos.first(where: { $0.id == todo.id })?.updatedAt ?? .distantPast { seq += 1; changed[todo.id] = seq }
            for note in news.notes where note.updatedAt > all.notes.first(where: { $0.id == note.id })?.updatedAt ?? .distantPast { seq += 1; changed[note.id] = seq }
            received += news.todos.count + news.notes.count
            all.merge(news)
            let after = ask.store == store ? ask.after : 0
            var reply = WorkspaceSnapshot()
            reply.todos = all.todos.filter { changed[$0.id] ?? 0 > after }
            reply.notes = all.notes.filter { changed[$0.id] ?? 0 > after }
            var json = try JSONSerialization.jsonObject(with: WorkspaceCoding.encoder.encode(reply)) as! [String: Any]
            json["store"] = store; json["seq"] = seq
            return try JSONSerialization.data(withJSONObject: json)
        }
    }

    private func device(_ hub: Hub, isMac: Bool = false) -> (model: WorkspaceModel, sync: WorkspaceSync) {
        let model = WorkspaceModel()
        return (model, WorkspaceSync(isMac: isMac, send: { try hub.answer($0) }, mine: { model.snapshot }, receive: { model.receive($0) }))
    }

    func testMacAndPhoneMeetInTheHub() async {
        let hub = Hub(), mac = device(hub, isMac: true), phone = device(hub)
        mac.model.addTodo("Rechnung schicken")
        let note = phone.model.addNote(title: "Idee", body: "Vom Handy")
        await mac.sync.sync(); await phone.sync.sync(); await mac.sync.sync()
        XCTAssertEqual(phone.model.snapshot.visibleTodos.map(\.title), ["Rechnung schicken"])
        XCTAssertEqual(mac.model.note(note)?.body, "Vom Handy")

        // Ticked on the phone, seen on the Mac.
        phone.model.toggle(phone.model.snapshot.todos[0])
        await phone.sync.sync(); await mac.sync.sync()
        XCTAssertTrue(mac.model.snapshot.todos[0].done)

        let before = hub.received
        for _ in 0..<3 { await mac.sync.sync(); await phone.sync.sync() }
        XCTAssertEqual(hub.received, before, "nothing changed, so nothing is sent")
    }

    func testEditsMadeOfflineArriveLater() async throws {
        let hub = Hub(), mac = device(hub, isMac: true), phone = device(hub)
        let id = mac.model.addNote(title: "Plan", body: "eins")
        await mac.sync.sync(); await phone.sync.sync()
        hub.online = false
        var note = try XCTUnwrap(phone.model.note(id))
        note.body = "zwei"
        phone.model.update(note)
        await phone.sync.sync(); await mac.sync.sync()
        XCTAssertEqual(mac.model.note(id)?.body, "eins")
        hub.online = true
        await phone.sync.sync(); await mac.sync.sync()
        XCTAssertEqual(mac.model.note(id)?.body, "zwei")

        // Deleting reaches the others, too.
        mac.model.delete(try XCTUnwrap(mac.model.note(id)))
        await mac.sync.sync(); await phone.sync.sync()
        XCTAssertNil(phone.model.note(id))
    }

    func testAHubThatWasSetUpAgainGetsEverything() async {
        let old = Hub(), mac = device(old, isMac: true)
        mac.model.addTodo("Bleibt")
        await mac.sync.sync()
        old.store = "b"; old.seq = 0; old.all = WorkspaceSnapshot(); old.changed = [:]
        await mac.sync.sync(); await mac.sync.sync()
        XCTAssertEqual(old.all.todos.map(\.title), ["Bleibt"])
    }

    /// The same day in every time zone.
    func testADueDateIsNoon() throws {
        let model = WorkspaceModel()
        let day = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 0, minute: 5)))
        model.addTodo("Baum holen", due: day)
        var todo = model.snapshot.todos[0]
        XCTAssertEqual(Calendar.current.dateComponents([.day, .hour, .minute], from: try XCTUnwrap(todo.due)), DateComponents(day: 24, hour: 12, minute: 0))
        todo.due = day.addingTimeInterval(23.8 * 3600)
        model.update(todo)
        XCTAssertEqual(Calendar.current.dateComponents([.day, .hour], from: try XCTUnwrap(model.snapshot.todos[0].due)), DateComponents(day: 24, hour: 12))
    }
}

/// What a meeting leaves in the notes.
@available(macOS 15, *)
@MainActor
final class MeetingNoteTests: XCTestCase {
    func testAMeetingWithSomethingToReadIsANote() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var meeting = MeetingSession(title: "Wochenplanung", started: start)
        meeting.ended = start.addingTimeInterval(600)
        XCTAssertNil(meeting.note, "only its time was tracked")
        meeting.manualNotes = "  Budget steht.\n"
        meeting.tasks = [MeetingTask(title: "Rechnung schicken")]
        meeting.clips = [.init(source: .system, filename: "a.m4a", started: start, transcript: "Hallo"), .init(source: .system, filename: "b.m4a", started: start, transcript: " ")]
        let note = try XCTUnwrap(meeting.note)
        XCTAssertEqual(note.title, "Wochenplanung")
        XCTAssertEqual(note.minutes, 10)
        XCTAssertEqual(note.notes, "Budget steht.")
        XCTAssertEqual(note.tasks.map(\.title), ["Rechnung schicken"])
        XCTAssertEqual(note.transcribed, 1)

        // Read from the files after a start, before anyone opened the meetings.
        useOwnNotesFolder()
        for item in [meeting, MeetingSession(title: "Leer", started: start), MeetingSession(title: "Danach", started: start.addingTimeInterval(90), manualNotes: "Ja")] {
            try JSONEncoder().encode(item).write(to: item.folder.appendingPathComponent("mac-call.json"))
        }
        XCTAssertEqual(MeetingSession.savedNotes().map(\.title), ["Danach", "Wochenplanung"])
    }
}

extension XCTestCase {
    /// Meetings in a folder of their own instead of the real archive.
    func useOwnNotesFolder() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("keramik-notes-\(UUID().uuidString)")
        let before = ProcessInfo.processInfo.environment["BLUEY_NOTES_DIR"]
        setenv("BLUEY_NOTES_DIR", folder.path, 1)
        addTeardownBlock {
            if let before { setenv("BLUEY_NOTES_DIR", before, 1) } else { unsetenv("BLUEY_NOTES_DIR") }
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
