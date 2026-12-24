import XCTest
@testable import GooglyShared

final class TaskRouteTests: XCTestCase {
    func testAnOlderClientDoesntLoseWhereATaskGoes() throws {
        var todo = TodoItem(title: "Warenkorb")
        todo.route = TaskRoute(place: .hermes, reason: "Recherche")
        var mac = WorkspaceSnapshot()
        mac.todos = [todo]
        var old = todo
        old.route = nil
        old.title = "Warenkorb reparieren"
        old.updatedAt = todo.updatedAt.addingTimeInterval(5)
        var incoming = WorkspaceSnapshot()
        incoming.todos = [old]
        XCTAssertTrue(mac.merge(incoming))
        XCTAssertEqual(mac.todos.first?.title, "Warenkorb reparieren")
        XCTAssertEqual(mac.todos.first?.route?.reason, "Recherche")
    }

    func testYourDecisionRemembersTheProposal() {
        let shop = TaskProject(name: "Shop", path: "/shop")
        let proposed = TaskRoute(place: .hermes)
        let mine = proposed.changed(to: .t3, project: shop)
        XCTAssertTrue(mine.isCorrected)
        XCTAssertEqual(mine.guess, "Hermes")
        XCTAssertFalse(mine.changed(to: .hermes).isCorrected, "Back to what was proposed is no correction")
        XCTAssertFalse(TaskRoute(place: .me).canStart)
        XCTAssertFalse(TaskRoute(place: .t3).canStart)
        XCTAssertTrue(mine.canStart)
    }

    func testRoutesSurviveTheTripToThePhone() throws {
        var snapshot = WorkspaceSnapshot()
        var todo = TodoItem(title: "A")
        todo.route = TaskRoute(place: .t3, project: TaskProject(name: "Shop", path: "/shop"), reason: "Code")
        todo.route?.state = .waiting
        snapshot.todos = [todo]
        snapshot.sorting = TaskSorting()
        snapshot.sorting?.lesson = "Gelernt"
        let back = try WorkspaceCoding.decoder.decode(WorkspaceSnapshot.self, from: WorkspaceCoding.encoder.encode(snapshot))
        XCTAssertEqual(back.todos.first?.route, todo.route)
        XCTAssertEqual(back.sorting?.lesson, "Gelernt")
        let bare = try JSONDecoder().decode(TaskRoute.self, from: Data(#"{"place":"hermes"}"#.utf8))
        XCTAssertEqual(bare.state, .proposed)
        XCTAssertNil(bare.bot)
    }

    func testBots() throws {
        let hub = Data(##"{"bots": [{"id": "t3-coder", "name": "T3-Coder", "about": "", "avatar": "iVBORw=="}, {"id": "b", "name": "B", "about": "Baut.", "avatar": null}]}"##.utf8)
        let bots = try HermesBot.list(from: hub)
        XCTAssertEqual(bots, [HermesBot(id: "t3-coder", name: "T3-Coder", avatar: Data([0x89, 0x50, 0x4E, 0x47])), HermesBot(id: "b", name: "B", about: "Baut.")])
        XCTAssertNil(bots[0].about, "nothing to say is nothing to show")
        XCTAssertEqual(HermesBot.id(in: bots[0].model), "t3-coder")
        XCTAssertEqual(["hermes", "hermes:b", "hermes:", "gpt-5", "computer"].map(HermesBot.isHermes), [true, true, false, false, false])
        XCTAssertEqual(HermesBot.path("v1/runs", bot: "t3-coder"), "p/t3-coder/v1/runs")
        XCTAssertEqual(HermesBot.path("v1/runs", bot: nil), "v1/runs")
        XCTAssertEqual(HermesBot.path("v1/runs", bot: "../x"), "p/%2E%2E%2Fx/v1/runs")

        var mac = WorkspaceSnapshot(), phone = WorkspaceSnapshot()
        mac.bots = bots
        phone = try WorkspaceCoding.decoder.decode(WorkspaceSnapshot.self, from: WorkspaceCoding.encoder.encode(mac))
        XCTAssertEqual(phone.bots, bots)
        phone.merge(WorkspaceSnapshot())
        XCTAssertEqual(phone.bots, bots, "an update without bots keeps them")
        mac.bots = []
        phone.merge(mac)
        XCTAssertEqual(phone.bots, [])

        var route = TaskRoute(place: .hermes, bot: .init(id: "b", name: "B"))
        XCTAssertEqual(route.label, "B")
        XCTAssertTrue(route.canStart)
        XCTAssertEqual(try JSONDecoder().decode(TaskRoute.self, from: JSONEncoder().encode(route)), route)
        route = route.changed(to: .hermes)
        XCTAssertEqual(route.label, "Hermes")
        XCTAssertTrue(route.isCorrected)
    }

    func testAMessageBecomesATask() {
        let short = ChatMessage.task(from: "Steuer machen")
        XCTAssertEqual(short.title, "Steuer machen")
        XCTAssertEqual(short.notes, "")
        let long = ChatMessage.task(from: "## Bitte das Angebot schicken. Bis Freitag, an Müller.\nDanke")
        XCTAssertEqual(long.title, "Bitte das Angebot schicken.")
        XCTAssertTrue(long.notes.contains("Bis Freitag"))
        XCTAssertEqual(ChatMessage.task(from: String(repeating: "a", count: 400)).title.count, 120)
    }
}
