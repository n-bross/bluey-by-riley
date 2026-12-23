import XCTest
@testable import GooglyShared

final class BotDetailsTests: XCTestCase {
    func testReadsTheHubsAnswerEvenWithPartsMissing() throws {
        let json = """
        {"id": "planer", "name": "Planer", "about": "", "soul": "Du planst.", "model": "m", "provider": null, "utc_offset": 3600,
         "memory": {"notes": "Mag Tee", "user": "", "on": false, "notes_limit": 2200, "user_limit": 1375, "provider": "honcho"},
         "problem": "Hermes antwortet gerade nicht.", "skills": null, "servers": [], "usage": {"chats": 1, "calls": 2, "tokens": 3},
         "tools": [{"name": "web", "label": "Web Search", "enabled": true, "ready": true, "tools": ["web_search"]},
                   {"name": "neu", "label": "Something New", "enabled": false, "ready": false, "tools": []}],
         "jobs": [{"id": "a", "name": "Früh", "prompt": "Wetter", "when": "0 7 * * *", "enabled": true, "next": "2026-12-24T07:00:00.744391+01:00", "last": null, "status": null, "error": null}]}
        """
        let bot = try JSONDecoder().decode(BotDetails.self, from: Data(json.utf8))
        XCTAssertNil(bot.skills)
        XCTAssertEqual(bot.servers, [])
        XCTAssertEqual(bot.tools?.map(\.words.title), ["Websuche", "Something New"])
        XCTAssertEqual(BotDetails.date(bot.jobs?.first?.next), Date(timeIntervalSince1970: 1_798_092_000))
        XCTAssertNil(BotDetails.date("morgen"))
    }

    private func bot(soul: String = "Alt", notes: String = "Mag Tee") -> BotDetails {
        BotDetails(id: "planer", name: "Planer", about: "", soul: soul, model: "m", provider: "p",
                   memory: .init(notes: notes, user: "", on: true, notes_limit: 2200, user_limit: 1375), utc_offset: 0)
    }

    func testOnlyWhatYouChangedIsSent() {
        var draft = BotDraft(bot())
        XCTAssertTrue(draft.changes(from: bot()).isEmpty)
        draft.soul = "Neu"
        draft.about = "Plant."
        let body = draft.changes(from: bot())
        XCTAssertEqual(Set(body.keys), ["soul", "about", "was"])
        XCTAssertEqual(body["was"] as? [String: String], ["soul": "Alt"])
    }

    func testABotReadAgainKeepsYourWordsAndItsOwn() {
        var draft = BotDraft(bot())
        draft.soul = "Meins"
        let new = bot(soul: "Von woanders", notes: "Mag Kaffee")
        draft.follow(from: bot(), to: new)
        XCTAssertEqual(draft.soul, "Meins")
        XCTAssertEqual(draft.notes, "Mag Kaffee")
        XCTAssertEqual(draft.changes(from: new)["was"] as? [String: String], ["soul": "Von woanders"])
    }

    func testSchedulesBecomeCronLines() {
        XCTAssertEqual(BotSchedule(rhythm: .daily, hour: 7, minute: 5).cron(), "5 7 * * *")
        XCTAssertEqual(BotSchedule(rhythm: .weekdays, hour: 7).cron(), "0 7 * * 1-5")
        XCTAssertEqual(BotSchedule(rhythm: .weekly, hour: 18, minute: 30, weekday: 7).cron(), "30 18 * * 0")
        XCTAssertEqual(BotSchedule(rhythm: .hourly, minute: 15).cron(), "15 * * * *")
    }

    /// 07:00 is meant on your clock, also when Hermes runs on a server in another time zone.
    func testSchedulesFollowYourClock() {
        XCTAssertEqual(BotSchedule(hour: 7).cron(ahead: -3600), "0 6 * * *")
        XCTAssertEqual(BotSchedule(rhythm: .weekly, hour: 0, minute: 30, weekday: 1).cron(ahead: -3600), "30 23 * * 0")
        XCTAssertEqual(BotSchedule(rhythm: .weekdays, hour: 23).cron(ahead: 7200), "0 1 * * 2,3,4,5,6")
        for ahead in [-39600, -3600, 0, 19800, 46800] {
            for rhythm in BotSchedule.Rhythm.allCases {
                for hour in [0, 7, 23] {
                    var schedule = BotSchedule(rhythm: rhythm, hour: hour, minute: 45, weekday: rhythm == .weekly ? 7 : 1)
                    if rhythm == .hourly { schedule.hour = 8 }
                    XCTAssertEqual(BotSchedule(cron: schedule.cron(ahead: ahead), ahead: ahead), schedule, "\(ahead) \(rhythm) \(hour)")
                }
            }
        }
    }

    func testSchedulesInPlainWords() {
        XCTAssertEqual(BotSchedule.text(for: "0 7 * * *"), "Jeden Tag um 07:00")
        XCTAssertEqual(BotSchedule.text(for: "0 7 * * 1-5"), "Montag bis Freitag um 07:00")
        XCTAssertEqual(BotSchedule.text(for: "30 7 * * 1"), "Jeden Montag um 07:30")
        XCTAssertEqual(BotSchedule.text(for: "0 * * * *"), "Jede volle Stunde")
        XCTAssertEqual(BotSchedule.text(for: "every 120m"), "Alle 2 Stunden")
        XCTAssertEqual(BotSchedule.text(for: "every 45m"), "Alle 45 Minuten")
        XCTAssertEqual(BotSchedule.text(for: "every 1440m"), "Jeden Tag")
        for other in ["*/5 9-17 * * *", "0 7 1 * *", "0 7 * * 1,3", "0 7 * * MON", "0 7 * * 9", "99 7 * * *", "once at 2026-12-24 07:00", ""] {
            XCTAssertEqual(BotSchedule.text(for: other), other)
        }
    }
}
