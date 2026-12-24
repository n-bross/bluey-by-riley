import XCTest
import GooglyShared
@testable import GooglyMac

/// Makes a bot on a hub, changes everything about it once and deletes it again. Skipped unless asked for; meant for a
/// Hermes that's only there for trying things out:
///   BLUEY_BOT_HUB=http://127.0.0.1:8798 BLUEY_BOT_HUB_KEY=… swift test --filter BotCenterLiveTests
@MainActor
final class BotCenterLiveTests: XCTestCase {
    func testABotsWholeLife() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["BLUEY_BOT_HUB"] else { throw XCTSkip("Set BLUEY_BOT_HUB for the live test.") }
        let center = BotCenter()
        var lists = 0
        center.hub = { (url, env["BLUEY_BOT_HUB_KEY"] ?? "") }
        center.onBots = { _ in lists += 1 }
        await center.refresh()
        XCTAssertTrue(center.canChange, center.problems[""] ?? "")
        let before = center.bots

        let picture = try XCTUnwrap(BotPicture.face(BotFace(form: .cloud, color: BotFace.colors[2])).png)
        try await center.create(name: "Öffi Tester", about: "Nur ein Versuch.", soul: "", avatar: picture, copyOf: nil)
        let id = center.selected
        XCTAssertEqual(center.current.name, "Öffi Tester")
        XCTAssertEqual(center.current.avatar, picture)
        XCTAssertEqual(center.bots.count, before.count + 1)
        XCTAssertEqual(lists, before.isEmpty ? 1 : 2)

        await center.load(id)
        var bot = try XCTUnwrap(center.details[id], center.problems[id] ?? "")
        XCTAssertNil(bot.problem)
        XCTAssertTrue(bot.soul.contains("Öffi Tester"))
        XCTAssertEqual(bot.jobs, [])
        XCTAssertFalse((bot.skills ?? []).isEmpty)

        var draft = BotDraft(bot)
        draft.about = "Versucht alles."
        draft.soul = "Sei kurz."
        draft.notes = "Mag Tee"
        draft.user = "Heißt Demo"
        center.drafts[id] = draft
        XCTAssertTrue(center.isChanged(id))
        try await center.save(id)
        XCTAssertNil(center.drafts[id])
        bot = try XCTUnwrap(center.details[id])
        XCTAssertEqual([bot.about, bot.soul, bot.memory.notes, bot.memory.user], ["Versucht alles.", "Sei kurz.", "Mag Tee", "Heißt Demo"])
        XCTAssertEqual(center.current.about, "Versucht alles.")

        // Someone else changes the text you're working on: yours isn't sent, and stays.
        try await center.change(id, ["soul": "Von woanders"])
        center.drafts[id] = { var d = draft; d.soul = "Meins"; return d }()
        let other = BotCenter(); other.hub = center.hub
        try await other.change(id, ["soul": "Noch neuer"])
        do { try await center.save(id); XCTFail("overwrote it") } catch { XCTAssertTrue(error.localizedDescription.contains("geändert"), error.localizedDescription) }
        XCTAssertEqual(center.drafts[id]?.soul, "Meins")
        XCTAssertEqual(center.details[id]?.soul, "Noch neuer")
        try await center.save(id)
        XCTAssertEqual(center.details[id]?.soul, "Meins")

        let skill = try XCTUnwrap(bot.skills?.first), tool = try XCTUnwrap(bot.tools?.first)
        try await center.turn(.skills, skill.name, on: !skill.enabled, for: id)
        try await center.turn(.tools, tool.name, on: !tool.enabled, for: id)
        try await center.change(id, ["memory_on": false])
        bot = try XCTUnwrap(center.details[id])
        XCTAssertEqual(bot.skills?.first?.enabled, !skill.enabled)
        XCTAssertEqual(bot.tools?.first?.enabled, !tool.enabled)
        XCTAssertFalse(bot.memory.on)
        do { try await center.turn(.skills, "gibt-es-nicht", on: true, for: id); XCTFail("took it") } catch {}
        let text = try await center.skillText(of: id, skill.name)
        XCTAssertFalse(text.isEmpty)

        let ahead = bot.utc_offset - TimeZone.current.secondsFromGMT()
        try await center.addJob(to: id, name: "Früh", prompt: "Guten Morgen", when: BotSchedule(rhythm: .weekdays, hour: 7).cron(ahead: ahead))
        let job = try XCTUnwrap(center.details[id]?.jobs?.first)
        XCTAssertEqual(BotSchedule.text(for: job.when, ahead: ahead), "Montag bis Freitag um 07:00")
        let next = try XCTUnwrap(BotDetails.date(job.next))
        XCTAssertEqual(Calendar.current.component(.hour, from: next), 7, "on this Mac's clock")
        try await center.job(job.id, .pause, of: id)
        XCTAssertEqual(center.details[id]?.jobs?.first?.enabled, false)
        try await center.deleteJob(job.id, of: id)
        XCTAssertEqual(center.details[id]?.jobs, [])

        let chats = try await center.chats(of: id)
        XCTAssertTrue(chats.chats.isEmpty && !chats.more)
        _ = try await center.log(of: id, errors: false)

        try await center.delete(id)
        XCTAssertEqual(center.bots, before)
        XCTAssertEqual(center.selected, BotCenter.hermes.id)
        await center.load(id)
        XCTAssertNotNil(center.problems[id])
    }
}
