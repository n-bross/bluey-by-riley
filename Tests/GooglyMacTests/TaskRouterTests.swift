import XCTest
import SQLite3
import GooglyShared
@testable import GooglyMac

@MainActor
final class TaskRouterTests: XCTestCase {
    private let shop = TaskProject(name: "Shop", path: "/tmp/projects/webshop")
    private let blog = TaskProject(name: "Mein Blog", path: "/tmp/projects/blog")
    private var folder: URL!
    private var settings: UserDefaults!
    private var store: WorkspaceStore!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("router-" + UUID().uuidString)
        settings = UserDefaults(suiteName: folder.lastPathComponent)
        store = WorkspaceStore(folder: folder)
    }

    override func tearDown() async throws {
        settings.removePersistentDomain(forName: folder.lastPathComponent)
        try? FileManager.default.removeItem(at: folder)
    }

    private func router(_ answers: @escaping (String) throws -> String) -> TaskRouter {
        let router = TaskRouter(store: store, settings: settings, ask: { request, _ in try answers(request) },
                                startInT3: { _, _, _ in XCTFail("Nothing starts without a go"); return nil },
                                t3Status: { _ in .init(state: .running) }, projects: { [shop, blog] in [shop, blog] })
        router.pause = (0.02, 0.05, 0.02)
        return router
    }

    private func add(_ todos: TodoItem...) {
        var partial = WorkspaceSnapshot()
        partial.todos = todos
        store.apply(partial)
    }

    private func todo(_ title: String) -> TodoItem? { store.snapshot.todos.first { $0.title == title } }

    private func wait(_ what: String, until done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), what)
    }

    func testHermesProposesAndNothingStartsByItself() async {
        let router = router { request in
            XCTAssertTrue(request.contains("- Shop (/tmp/projects/webshop)"))
            return """
            Klar: [{"n": 1, "to": "t3", "project": "shop", "reason": "Fehler im Warenkorb"}, {"n": 2, "to": "hermes", "reason": "Recherche"},
            {"n": 3, "to": "me", "reason": "Nummer raussuchen"}]
            """
        }
        add(TodoItem(title: "Warenkorb reparieren"), TodoItem(title: "Flüge vergleichen"), TodoItem(title: "Oma anrufen"), TodoItem(title: "Alt", done: true))
        router.start()
        await wait("sorted") { self.todo("Oma anrufen")?.route != nil }
        XCTAssertEqual(todo("Warenkorb reparieren")?.route?.project, shop)
        XCTAssertEqual(todo("Warenkorb reparieren")?.route?.state, .proposed)
        XCTAssertEqual(todo("Flüge vergleichen")?.route?.place, .hermes)
        XCTAssertEqual(todo("Oma anrufen")?.route?.reason, "Nummer raussuchen")
        XCTAssertNil(todo("Alt")?.route, "What's done needs no place")
        XCTAssertEqual(store.snapshot.sorting?.projects, [shop, blog])
    }

    func testAGoStartsItFollowsItAndTeachesHermes() async {
        var lessons: [String] = []
        var status = T3CodeBridge.ThreadStatus(state: .running)
        var started: [(String, String, TaskProject)] = []
        let router = router { request in
            if request.contains("skill_manage") { lessons.append(request); return "Shop-Fehler gehen an Shop.\nMehr." }
            return #"[{"n": 1, "to": "hermes", "reason": "?"}]"#
        }
        router.startInT3 = { started.append(($0, $1, $2)); return "thread-1" }
        router.t3Status = { id in XCTAssertEqual(id, "thread-1"); return status }
        add(TodoItem(title: "Warenkorb reparieren", notes: "Betrag stimmt nicht"))
        router.start()
        await wait("sorted") { self.todo("Warenkorb reparieren")?.route != nil }

        let model = WorkspaceModel(snapshot: store.snapshot)
        let backend = LocalWorkspaceBackend(store: store)
        model.backend = backend
        model.route(todo("Warenkorb reparieren")!, to: .t3, project: shop)
        await wait("correction taught") { lessons.count == 1 && self.todo("Warenkorb reparieren")?.route?.taught == 1 }
        XCTAssertTrue(lessons[0].contains("dein Vorschlag war: Hermes"))
        XCTAssertEqual(store.snapshot.sorting?.lesson, "Shop-Fehler gehen an Shop.")
        XCTAssertTrue(started.isEmpty)

        model.receive(store.snapshot)
        model.start(model.snapshot.todos[0])
        await wait("running") { self.todo("Warenkorb reparieren")?.route?.state == .running }
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.2, shop)
        XCTAssertTrue(started.first?.1.contains("Betrag stimmt nicht") == true)

        status = .init(state: .waiting, link: "https://app.t3.codes/threads/1")
        await wait("waiting") { self.todo("Warenkorb reparieren")?.route?.state == .waiting }
        status = .init(state: .finished, link: "https://app.t3.codes/threads/1", lastReply: " Der Betrag stimmt jetzt. ")
        await wait("finished and taught") { self.todo("Warenkorb reparieren")?.route?.taught == 2 }
        XCTAssertEqual(todo("Warenkorb reparieren")?.route?.result, "Der Betrag stimmt jetzt.")
        XCTAssertEqual(todo("Warenkorb reparieren")?.route?.link, "https://app.t3.codes/threads/1")
        XCTAssertFalse(todo("Warenkorb reparieren")!.done, "You tick it off yourself")
        XCTAssertEqual(lessons.count, 2)
    }

    func testAProblemIsShownAndDoesntAskAgainAndAgain() async {
        var asked = 0
        let router = router { _ in asked += 1; throw ChatEngine.Failure.message("Hermes schläft.") }
        add(TodoItem(title: "Etwas"))
        router.start()
        await wait("problem") { self.store.snapshot.sorting?.problem == "Hermes schläft." }
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(asked, 1)
        XCTAssertNil(todo("Etwas")?.route)
        router.ask = { _, _ in #"[{"n":1,"to":"me","reason":"Zettel holen"}]"# }
        router.retry()
        await wait("sorted after a retry") { self.todo("Etwas")?.route?.place == .me }
        XCTAssertNil(store.snapshot.sorting?.problem)
    }

    func testStartingByItselfStopsAtThree() async {
        var started = 0
        settings.set(true, forKey: "taskAutoStart")
        let router = router { _ in "[" + (1...5).map { #"{"n":\#($0),"to":"t3","project":"Shop","reason":"x"}"# }.joined(separator: ",") + "]" }
        router.startInT3 = { _, _, _ in started += 1; return "t\(started)" }
        add(TodoItem(title: "1"), TodoItem(title: "2"), TodoItem(title: "3"), TodoItem(title: "4"), TodoItem(title: "5"))
        router.start()
        await wait("three run") { self.store.snapshot.todos.filter { $0.route?.state == .running }.count == 3 }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(started, TaskRouter.atOnce)
        XCTAssertEqual(store.snapshot.todos.filter { $0.route?.state == .proposed }.count, 2)
    }

    func testAFailedStartSaysWhy() async {
        let router = router { _ in #"[{"n":1,"to":"t3","project":"Shop","reason":"x"}]"# }
        router.startInT3 = { _, _, _ in throw T3CodeBridge.Failure.cliNotFound }
        var item = TodoItem(title: "Kaputt")
        item.route = TaskRoute(place: .t3, project: shop)
        item.route?.state = .requested
        settings.set(false, forKey: "taskSorting")
        add(item)
        router.start()
        await wait("failed") { self.todo("Kaputt")?.route?.state == .failed }
        XCTAssertTrue(todo("Kaputt")?.route?.result?.contains("CLI") == true)
        XCTAssertTrue(todo("Kaputt")!.route!.canStart, "Can be tried again")
    }

    func testAnswersOnlyNameRealProjects() {
        let projects = [shop, blog]
        XCTAssertNil(TaskRouter.parse("Ich weiß nicht.", count: 1, projects: projects))
        XCTAssertNil(TaskRouter.parse("[]", count: 1, projects: projects))
        let routes = TaskRouter.parse(#"[{"n":"1","to":"T3","project":"webshop"},{"n":2,"to":"t3","project":"Erfunden"},{"n":9,"to":"me"},{"n":3,"to":"mars"}]"#,
                                      count: 3, projects: projects)
        XCTAssertEqual(routes?.count, 2)
        XCTAssertEqual(routes?[0]?.project, shop, "The folder's name works too")
        XCTAssertNil(routes?[1]?.project)
        XCTAssertEqual(routes?[1]?.canStart, false, "First you pick a project")
        XCTAssertEqual(TaskRouter.project(named: "mein blog", in: projects), blog)
    }

    func testThreadStatus() {
        func state(_ json: String) -> TaskRoute.State? { T3CodeBridge.parseStatus(json)?.state }
        XCTAssertEqual(state(#"{"thread":{"status":"running","pendingRequestCount":0}}"#), .running)
        XCTAssertEqual(state(#"{"thread":{"status":"running","pendingRequestCount":1}}"#), .waiting)
        XCTAssertEqual(state(#"{"thread":{"status":"interrupted"}}"#), .failed)
        XCTAssertNil(state("nope"))
        let done = T3CodeBridge.parseStatus(#"{"thread":{"status":"completed","link":"https://x"},"messages":[{"role":"assistant","text":"Fertig."}]}"#)
        XCTAssertEqual(done, .init(state: .finished, link: "https://x", lastReply: "Fertig."))
    }

    /// The Mac's real Hermes sorts and learns with invented tasks and projects: BLUEY_LIVE_TASKS=1. It uses its own
    /// hidden conversation and a skill it removes afterwards; nothing is started.
    func testRealHermesSortsAndLearns() async throws {
        guard ProcessInfo.processInfo.environment["BLUEY_LIVE_TASKS"] == "1" else { throw XCTSkip("Set BLUEY_LIVE_TASKS=1 for the live test.") }
        let gateway = HermesGateway()
        let session = "keramik-test-verteilen", skill = "keramik-test-verteilen"
        let skillFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes/skills/" + skill)
        defer { try? FileManager.default.removeItem(at: skillFolder) }
        func ask(_ request: String, _ instructions: String) async throws -> String {
            let request = request.replacingOccurrences(of: TaskRouter.skill, with: skill)
                .replacingOccurrences(of: "Merke dir dauerhafte Dinge", with: "Das ist ein Test: Ändere dein Gedächtnis nicht. Sonst würdest du dir hier dauerhafte Dinge merken")
            let reply = try await gateway.runSync(request, instructions: instructions.replacingOccurrences(of: TaskRouter.skill, with: skill),
                                                  session: session, timeoutSeconds: 240)
            print("---\n\(reply)")
            return reply
        }
        let router = router { _ in "" }
        router.ask = ask
        add(TodoItem(title: "Im Warenkorb wird die Mehrwertsteuer doppelt berechnet"), TodoItem(title: "Drei Hotels in Lissabon unter 100 Euro heraussuchen"),
            TodoItem(title: "Oma zum Geburtstag anrufen"), TodoItem(title: "Neuen Beitrag über Zimtschnecken veröffentlichen"))
        router.start()
        for _ in 0..<2400 where store.snapshot.todos.contains(where: { $0.route == nil }) && store.snapshot.sorting?.problem == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(store.snapshot.sorting?.problem)
        for todo in store.snapshot.todos { print("\(todo.title) → \(todo.route?.label ?? "-"): \(todo.route?.reason ?? "")") }
        XCTAssertEqual(todo("Im Warenkorb wird die Mehrwertsteuer doppelt berechnet")?.route?.project, shop)
        XCTAssertEqual(todo("Drei Hotels in Lissabon unter 100 Euro heraussuchen")?.route?.place, .hermes)
        XCTAssertEqual(todo("Oma zum Geburtstag anrufen")?.route?.place, .me)

        let post = try XCTUnwrap(todo("Neuen Beitrag über Zimtschnecken veröffentlichen"))
        store.updateTodo(post.id) { $0.route = $0.route?.changed(to: .me); $0.route?.guess = "T3 Code · Mein Blog" }
        for _ in 0..<2400 where store.snapshot.sorting?.lesson == nil { try await Task.sleep(for: .milliseconds(100)) }
        print("Gelernt:", store.snapshot.sorting?.lesson ?? "-")
        XCTAssertNotNil(store.snapshot.sorting?.lesson)
        XCTAssertTrue(FileManager.default.fileExists(atPath: skillFolder.appendingPathComponent("SKILL.md").path))
    }

    func testProjectsComeFromT3sOwnListLastUsedFirst() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("t3.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE projection_projects (project_id TEXT, title TEXT, workspace_root TEXT, updated_at TEXT, deleted_at TEXT, archived_at TEXT);
            CREATE TABLE orchestration_v2_projection_threads (project_id TEXT, updated_at TEXT, deleted_at TEXT);
            INSERT INTO projection_projects VALUES ('a','Alt','/a','2026-01-01',NULL,NULL),('b','Neu','/b','2026-01-01',NULL,NULL),
              ('c','Weg','/c','2026-01-01','2026-02-01',NULL),('d','Leer','/d','2026-01-01',NULL,NULL);
            INSERT INTO orchestration_v2_projection_threads VALUES ('a','2026-03-01',NULL),('b','2026-05-01',NULL),('a','2026-06-01','2026-06-02');
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        XCTAssertEqual(T3CodeBridge.registeredProjects(database: file).map(\.name), ["Neu", "Alt", "Leer"])
        XCTAssertEqual(T3CodeBridge.registeredProjects(database: folder.appendingPathComponent("fehlt.sqlite")), [])
    }

    // MARK: Chats in Hermes

    func testTitlesGoBothWays() {
        typealias History = HermesHistory
        XCTAssertEqual(History.titleStep(mine: "Kannst du mal", theirs: "Server prüfen", agreed: "Kannst du mal"), .adopt("Server prüfen"))
        XCTAssertEqual(History.titleStep(mine: "Mein Name", theirs: "Server prüfen", agreed: "Server prüfen"), .push("Mein Name"))
        XCTAssertEqual(History.titleStep(mine: "Gleich", theirs: "Gleich", agreed: "Alt"), .none)
        XCTAssertEqual(History.titleStep(mine: "Gleich", theirs: nil, agreed: "Gleich"), .none)
        XCTAssertEqual(History.titleStep(mine: "Doppelt", theirs: "Doppelt · ab12", agreed: "Doppelt"), .none)
    }

    func testAnOldChatMovesOverWithWhatWasSaid() {
        var failed = ChatMessage(role: .assistant, text: "halb")
        failed.status = .failed
        XCTAssertNil(HermesGateway.transcript(of: []))
        XCTAssertNil(HermesGateway.transcript(of: [failed]))
        XCTAssertEqual(HermesGateway.transcript(of: [ChatMessage(role: .user, text: "Hallo"), ChatMessage(role: .assistant, text: "Hi"), failed]),
                       "Bisher in diesem Chat:\n\nNutzer: Hallo\n\nHermes: Hi")
    }

    func testAChatLeavesHermesArchiveAndTakesItsName() async {
        let chat = ChatThread(id: UUID(), title: "Läuft Tailscale?", model: "hermes")
        var full = chat
        full.messages = [ChatMessage(role: .user, text: "Läuft Tailscale?")]
        var partial = WorkspaceSnapshot()
        partial.threads = [full]
        store.apply(partial)
        var sent: [[String: Any]] = []
        let history = HermesHistory(store: store, settings: settings, session: { id, bot in
            XCTAssertEqual(id, "bluey-mac-" + chat.id.uuidString.lowercased())
            XCTAssertNil(bot)
            return .init(title: "Tailscale auf dem VPS", archived: true)
        }, change: { _, _, fields in sent.append(fields); return true })
        await history.syncAll()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["archived"] as? Bool, false)
        XCTAssertEqual(sent.first?["pinned"] as? Bool, true, "Hermes' own clean-up leaves pinned chats alone")
        XCTAssertEqual(store.snapshot.threads.first?.title, "Tailscale auf dem VPS")
        store.rename(chat.id, to: "VPS")
        await history.syncAll()
        XCTAssertEqual(sent.count, 2, "what is archived in Hermes later stays archived")
        XCTAssertEqual(sent.last?["title"] as? String, "VPS")
    }

    // MARK: Hermes' bots

    private let coder = HermesBot(id: "t3-coder", name: "T3-Coder", about: "Vergibt Programmieraufträge.")
    private let builder = HermesBot(id: "builder", name: "Builder")

    func testATaskCanGoToABot() async {
        store.setBots([builder, coder])
        let router = router { request in
            XCTAssertTrue(request.contains("- T3-Coder: Vergibt Programmieraufträge."))
            XCTAssertFalse(request.contains("Builder"), "Hermes can't know what a bot without a description is for")
            return #"[{"n":1,"to":"bot","bot":"t3-coder","reason":"Dafür ist er da"},{"n":2,"to":"bot","bot":"Erfunden"}]"#
        }
        add(TodoItem(title: "Skript schreiben"), TodoItem(title: "Etwas"))
        router.start()
        await wait("sorted") { self.todo("Etwas")?.route != nil }
        XCTAssertEqual(todo("Skript schreiben")?.route?.bot?.id, "t3-coder")
        XCTAssertEqual(todo("Skript schreiben")?.route?.label, "T3-Coder")
        XCTAssertEqual(todo("Etwas")?.route?.label, "Hermes", "An invented bot is Hermes itself")

        // You pick another bot: Hermes learns from that, and the chat is with the bot.
        let model = WorkspaceModel(snapshot: store.snapshot)
        let backend = LocalWorkspaceBackend(store: store)
        model.backend = backend
        model.route(todo("Skript schreiben")!, to: .hermes, bot: builder)
        XCTAssertEqual(todo("Skript schreiben")?.route?.isCorrected, true)
        XCTAssertTrue(TaskRouter.lesson(todo("Skript schreiben")!).contains("Ziel: Builder"))
        store.enableHermes(HermesGateway(historyFile: folder.appendingPathComponent("runs.json")))
        model.start(todo("Skript schreiben")!)
        await wait("started") { self.todo("Skript schreiben")?.route?.chatID != nil }
        XCTAssertEqual(store.snapshot.threads.first?.model, "hermes:builder")
        XCTAssertNotEqual(store.snapshot.defaultModel, "hermes:builder")
        store.snapshot.threads.forEach { store.stop($0.id) }
    }

    func testAChatWithABotIsLookedUpThere() async {
        var chat = ChatThread(title: "Moin", model: builder.model)
        chat.messages = [ChatMessage(role: .user, text: "Moin")]
        var partial = WorkspaceSnapshot()
        partial.threads = [chat]
        store.apply(partial)
        var asked: [String?] = []
        let history = HermesHistory(store: store, settings: settings, session: { _, bot in asked.append(bot); return .init(title: nil, archived: false) },
                                    change: { _, bot, _ in asked.append(bot); return true })
        await history.syncAll()
        XCTAssertEqual(asked, ["builder", "builder"])
    }

    func testBotsBelongToTheMac() {
        store.setBots([builder])
        var fromPhone = WorkspaceSnapshot()
        fromPhone.bots = []
        store.apply(fromPhone)
        XCTAssertEqual(store.snapshot.bots, [builder])
        XCTAssertEqual(WorkspaceStore(folder: folder).snapshot.bots, nil, "written a moment later")
        store.save()
        XCTAssertEqual(WorkspaceStore(folder: folder).snapshot.bots, [builder], "there right away at the next start")
        XCTAssertEqual(WorkspaceModel(snapshot: store.snapshot).modelName("hermes:builder"), "Builder")
        XCTAssertEqual(WorkspaceModel(snapshot: store.snapshot).modelName("hermes:weg"), "weg")
    }
}
