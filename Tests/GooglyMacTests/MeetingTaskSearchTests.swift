import XCTest
import GooglyShared
@testable import GooglyMac

@available(macOS 15, *)
@MainActor
final class MeetingTaskSearchTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func meeting() -> MeetingSession {
        var meeting = MeetingSession(title: "Wochenplanung", started: start)
        func clip(_ source: MeetingAudio.Source, _ offset: Double, _ text: String?) -> MeetingAudio.Clip {
            .init(source: source, filename: "\(source.rawValue)-\(Int(offset)).m4a", started: start.addingTimeInterval(offset), transcript: text)
        }
        meeting.clips = [
            clip(.microphone, 0, "Guten Morgen, dann mache ich bis Mittwoch"),
            clip(.system, 5, "Perfekt. Und bitte denk an die Rechnung für Oktober."),
            clip(.microphone, 30, "die Texte fertig und schicke sie dir."),
            clip(.system, 60, nil),
        ]
        return meeting
    }

    func testYesMakesATaskAndNoNeverComesBack() {
        var meeting = meeting()
        XCTAssertEqual(meeting.suggest([
            MeetingTask(title: "Texte fertig machen", sourceQuote: "„dann mache ich bis Mittwoch die Texte fertig“"),
            MeetingTask(title: "Rechnung für Oktober schicken", sourceQuote: "denk an die Rechnung für Oktober"),
            MeetingTask(title: "Server umziehen", sourceQuote: "Wir ziehen morgen den Server um"),
        ]), 3)
        XCTAssertTrue(meeting.tasks.isEmpty, "Nothing is a task before the user says so")
        XCTAssertEqual(meeting.suggestions[0].sourceClip, "microphone-0.m4a", "A quote may run over the end of a part")
        XCTAssertEqual(meeting.suggestions[0].sourceQuote, "dann mache ich bis Mittwoch die Texte fertig")
        XCTAssertEqual(meeting.suggestions[1].sourceClip, "system-5.m4a")
        XCTAssertNil(meeting.suggestions[2].sourceQuote, "A quote nobody said isn't shown")

        meeting.answerSuggestion(meeting.suggestions[0].id, isTask: true)
        meeting.answerSuggestion(meeting.suggestions[0].id, isTask: false)
        XCTAssertEqual(meeting.tasks.map(\.title), ["Texte fertig machen"])
        XCTAssertEqual(meeting.rejected.map(\.title), ["Rechnung für Oktober schicken"])
        XCTAssertEqual(meeting.suggest([MeetingTask(title: "Oktober-Rechnung schicken"), MeetingTask(title: "texte fertig machen!"),
                                        MeetingTask(title: "Server umziehen")]), 0)

        meeting.acceptRejected(meeting.rejected[0].id)
        XCTAssertEqual(meeting.tasks.map(\.title), ["Rechnung für Oktober schicken", "Texte fertig machen"])
        XCTAssertTrue(meeting.rejected.isEmpty)
    }

    func testSimilarTitlesOfDifferentTasksStayApart() {
        func same(_ a: String, _ b: String) -> Bool { MeetingTask(title: a).isSameTask(as: MeetingTask(title: b)) }
        XCTAssertFalse(same("Angebot an Müller schicken", "Angebot an Meier schicken"))
        XCTAssertFalse(same("Folie 3 ändern", "Folie 4 ändern"))
        XCTAssertFalse(same("An Tom schicken", "An Tim schicken"))
        XCTAssertTrue(same("Rechnung für Oktober schicken", "Die Rechnung für den Oktober schicken"))
    }

    func testOldMeetingsLoadAndSuggestionsStayOutOfExports() throws {
        let old = try JSONDecoder().decode(MeetingSession.self, from: Data(#"{"title":"Alt","tasks":[{"title":"Bleibt"}]}"#.utf8))
        XCTAssertEqual(old.tasks.map(\.title), ["Bleibt"])
        XCTAssertTrue(old.suggestions.isEmpty && old.rejected.isEmpty && old.searchedClips.isEmpty)

        var meeting = meeting()
        meeting.suggest([MeetingTask(title: "Nur ein Vorschlag")])
        meeting.searchedClips = ["microphone-0.m4a"]
        let copy = try JSONDecoder().decode(MeetingSession.self, from: JSONEncoder().encode(meeting))
        XCTAssertEqual(copy.suggestions, meeting.suggestions)
        XCTAssertEqual(copy.unsearchedClips.map(\.id), ["system-5.m4a", "microphone-30.m4a"])

        let snapshot = MeetingAPI.Snapshot(live: meeting, recording: true, transcribing: false, error: nil, archive: [], now: start, engine: "test")
        let read = try XCTUnwrap(MeetingAPI.respond(path: "/api/meetings/\(meeting.shortTag)", query: [:], snapshot: snapshot))
        XCTAssertEqual((read.body["tasks"] as? [[String: Any]])?.count, 0)
    }

    func testAnswersWithoutTasksGiveNone() {
        XCTAssertTrue(MeetingTaskParser.parse("[]").isEmpty)
        XCTAssertTrue(MeetingTaskParser.parse("```json\n[]\n```").isEmpty)
        XCTAssertTrue(MeetingTaskParser.parse("In diesem Abschnitt gibt es keine Aufgaben.").isEmpty)
    }

    func testSearchesOftenEnoughButNotForEveryPart() {
        XCTAssertFalse(MeetingTaskSearch.isDue(newCharacters: 900, sinceLast: 30, live: true))
        XCTAssertFalse(MeetingTaskSearch.isDue(newCharacters: 80, sinceLast: 600, live: true))
        XCTAssertTrue(MeetingTaskSearch.isDue(newCharacters: 300, sinceLast: 150, live: true))
        XCTAssertTrue(MeetingTaskSearch.isDue(newCharacters: 40, sinceLast: 1, live: false), "After the meeting the rest is searched at once")
        XCTAssertFalse(MeetingTaskSearch.isDue(newCharacters: 0, sinceLast: 1, live: false))
    }

    func testQuestionNamesWhatIsKnownAndTheExcerptWhatCameBefore() {
        var meeting = meeting()
        meeting.tasks = [MeetingTask(title: "Bilder exportieren")]
        meeting.rejected = [MeetingTask(title: "Kaffee holen")]
        let question = MeetingTaskSearch.question(for: meeting)
        XCTAssertTrue(question.contains("- Bilder exportieren") && question.contains("- Kaffee holen"))
        meeting.searchedClips = ["microphone-0.m4a", "system-5.m4a"]
        let text = MeetingTaskSearch.excerpt(of: meeting, clips: meeting.unsearchedClips, notes: false)
        let parts = text.components(separatedBy: "\n\nGespräch:\n")
        XCTAssertEqual(parts.count, 2)
        XCTAssertTrue(parts[0].contains("Call: Perfekt. Und bitte denk an die Rechnung"))
        XCTAssertEqual(parts[1], "[00:30] Du: die Texte fertig und schicke sie dir.")
    }

    /// Meetings in a folder of their own instead of the real archive.
    private func useOwnFolder(with meetings: MeetingSession...) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bluey-search-\(UUID().uuidString)")
        let before = ProcessInfo.processInfo.environment["BLUEY_NOTES_DIR"]
        setenv("BLUEY_NOTES_DIR", folder.path, 1)
        addTeardownBlock {
            if let before { setenv("BLUEY_NOTES_DIR", before, 1) } else { unsetenv("BLUEY_NOTES_DIR") }
            try? FileManager.default.removeItem(at: folder)
        }
        for item in meetings {
            try FileManager.default.createDirectory(at: item.folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(item).write(to: item.folder.appendingPathComponent("mac-call.json"))
        }
    }

    private func stored(_ item: MeetingSession) throws -> MeetingSession {
        try JSONDecoder().decode(MeetingSession.self, from: Data(contentsOf: item.folder.appendingPathComponent("mac-call.json")))
    }

    /// As soon as the transcript is there, the suggestions come without a button.
    func testNewTranscriptIsSearchedByItself() async throws {
        let setting = Settings.shared.meetingTaskSuggestions
        defer { Settings.shared.meetingTaskSuggestions = setting }
        var item = meeting()
        for index in item.clips.indices { item.clips[index].transcript = nil }
        let off = MeetingSession(title: "Ohne Vorschläge", started: start.addingTimeInterval(-90_000), clips: [item.clips[0]])
        try useOwnFolder(with: item, off)

        let model = MeetingWindow()
        var searched: [String] = []
        model.transcribe = { $0.lastPathComponent.hasPrefix("system-5.") ? "Bitte denk an die Rechnung für Oktober." : "Guten Morgen zusammen." }
        model.askAboutMeeting = { _, text in
            searched.append(text)
            return #"[{"title":"Rechnung für Oktober schicken","quote":"denk an die Rechnung für Oktober"}]"#
        }
        Settings.shared.meetingTaskSuggestions = true
        model.select(model.archive.first { $0.id == item.id })
        await model.retry()
        for _ in 0..<40 where model.session?.suggestions.isEmpty != false { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(searched.count, 1, "One search for the whole transcript, not one for every part")
        XCTAssertEqual(try stored(item).suggestions.map(\.title), ["Rechnung für Oktober schicken"])
        XCTAssertTrue(try stored(item).unsearchedClips.isEmpty)
        XCTAssertEqual(model.toast?.text, "Eine mögliche Aufgabe gefunden")

        Settings.shared.meetingTaskSuggestions = false
        model.select(model.archive.first { $0.id == off.id })
        await model.retry()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try stored(off).transcriptClips.count, 1)
        XCTAssertEqual(searched.count, 1, "Switched off, nothing is sent")
    }

    /// The whole way with the real window model: search, answer, save, and nothing lost when another meeting is open by then.
    func testSearchKeepsItsResultWithItsMeeting() async throws {
        let first = meeting()
        let second = MeetingSession(title: "Anderes", started: start.addingTimeInterval(-90_000))
        try useOwnFolder(with: first, second)

        let model = MeetingWindow()
        var asked = 0
        model.askAboutMeeting = { _, text in
            asked += 1
            XCTAssertTrue(text.contains("Rechnung für Oktober"))
            await MainActor.run { model.select(second) }
            return #"[{"title":"Rechnung für Oktober schicken","quote":"denk an die Rechnung für Oktober"}]"#
        }
        model.select(first)
        XCTAssertEqual(asked, 0, "Opening a meeting sends nothing")
        await model.searchAllTasks()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(model.session?.id, second.id)
        XCTAssertTrue(try stored(second).suggestions.isEmpty)
        XCTAssertEqual(try stored(first).suggestions.map(\.title), ["Rechnung für Oktober schicken"])

        model.select(model.archive.first { $0.id == first.id })
        let id = try XCTUnwrap(model.session?.suggestions.first?.id)
        model.answerSuggestion(id, isTask: true)
        XCTAssertEqual(try stored(first).tasks.map(\.id), [id])

        model.askAboutMeeting = { _, _ in throw ChatEngine.Failure.message("Hermes ist nicht verbunden.") }
        await model.searchAllTasks()
        XCTAssertEqual(model.taskSearchProblem, "Hermes ist nicht verbunden.")
        XCTAssertNil(model.error, "A failed search doesn't raise the red banner")
        XCTAssertNil(model.searchingTasks)
    }

    /// With the real Hermes and an invented conversation: BLUEY_LIVE_TASKS=1
    func testLiveSearchFindsTheTasks() async throws {
        guard ProcessInfo.processInfo.environment["BLUEY_LIVE_TASKS"] == "1" else { throw XCTSkip("Set BLUEY_LIVE_TASKS=1 for the live test.") }
        let hermes = HermesGateway()
        AIServices.hermes = hermes
        defer { withExtendedLifetime(hermes) {} }
        var meeting = MeetingSession(title: "Wochenplanung", started: start)
        let lines: [(MeetingAudio.Source, String)] = [
            (.microphone, "Guten Morgen, wie war dein Wochenende?"),
            (.system, "Schön, wir waren wandern. Wollen wir kurz die Woche durchgehen? Die neue Startseite soll am Donnerstag live gehen."),
            (.microphone, "Ja, dann mache ich bis Mittwoch die Texte fertig."),
            (.system, "Super. Um den Server kümmere ich mich. Und denk bitte an die Rechnung für Oktober, die fehlt der Buchhaltung noch."),
            (.microphone, "Stimmt, die Rechnung mache ich heute noch. Den Kaffee habe ich übrigens schon bestellt."),
            (.system, "Irgendwann könnte man auch mal über ein neues Logo nachdenken."),
        ]
        meeting.clips = lines.enumerated().map { index, line in
            .init(source: line.0, filename: "clip-\(index).m4a", started: start.addingTimeInterval(Double(index) * 20), transcript: line.1)
        }
        func search() async throws -> Int {
            let answer = try await MeetingTaskSearch.ask(MeetingTaskSearch.question(for: meeting),
                                                         about: MeetingTaskSearch.excerpt(of: meeting, clips: meeting.transcriptClips, notes: false))
            print("LIVE", answer)
            return meeting.suggest(MeetingTaskParser.parse(answer))
        }
        let first = try await search()
        let titles = meeting.suggestions.map { $0.title.lowercased() }
        XCTAssertEqual(first, 2, "Texts and invoice, but not the server, the coffee or the logo: \(titles)")
        XCTAssertTrue(titles.contains { $0.contains("text") } && titles.contains { $0.contains("rechnung") }, "\(titles)")
        XCTAssertTrue(meeting.suggestions.allSatisfy { $0.sourceClip != nil }, "Every suggestion points to its place in the transcript")
        for task in meeting.suggestions { meeting.answerSuggestion(task.id, isTask: false) }
        let again = try await search()
        XCTAssertEqual(again, 0, "A no stays a no")
    }
}
