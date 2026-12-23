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
