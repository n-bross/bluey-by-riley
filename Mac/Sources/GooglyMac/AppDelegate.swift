import AppKit
import SwiftUI
import Carbon.HIToolbox
import Combine
import GooglyShared

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = Settings.shared
    private let overlay = CursorOverlay()
    private let server = PhoneServer()
    private var statusItem: NSStatusItem!
    private let codex = CodexController()
    private let focus = FocusCompanion(steering: FocusSteering())
    private let pairingPanel = PairingPanel()
    private let avatarWindow = AvatarWindow()
    private let quickNotes = QuickNotesWindow()
    private let huion = HuionBridge()
    private lazy var screenAnnotator = ScreenAnnotator(huion: huion)
    private var huionCancellables: Set<AnyCancellable> = []
    private var meetingRecordingStartedAt: Date?
    private var standaloneVideoTimerStartedAt: Date?
    private lazy var meetingWindow: Any? = {
        if #available(macOS 15, *) {
            let window = MeetingWindow()
            window.onRecordingStateChanged = { [weak self] recording, startedAt in
                guard let self else { return }
                self.meetingRecordingStartedAt = recording ? startedAt : nil
                self.syncRecordingClock()
            }
            window.onOpenNote = { [weak self] noteID in
                guard let self else { return }
                self.workspaceWindow.model.huion.pendingSelectNoteID = noteID
                self.workspaceWindow.show(tab: .notes)
            }
            window.onOpenSettings = { [weak self] in self?.showSettings(.meetings) }
            window.onNewInkNote = { [weak self] in
                guard let self else { return }
                let id = self.workspaceWindow.model.addNote(drawing: InkDrawing(), source: "huion-live")
                self.workspaceWindow.model.huion.pendingSelectNoteID = id
                self.workspaceWindow.show(tab: .notes)
            }
            window.onOpenScreenAnnotator = { [weak self] in
                self?.screenAnnotator.show()
            }
            window.workspace = self.workspaceWindow.model
            window.onOpenChat = { [weak self] chat in
                self?.workspaceWindow.model.selectedWorkspaceThread = chat
                self?.workspaceWindow.show(tab: .chat)
            }
            self.workspace.listen(snapshot: { [weak window] _ in window?.todosChanged() }, delta: { _ in })
            window.onNotes = { [weak self] in self?.workspace.setMeetings($0) }
            return window
        }
        return nil
    }()

    private var meetingDetector: Any?

    @available(macOS 15, *)
    private var meetings: MeetingWindow? { meetingWindow as? MeetingWindow }
    private lazy var host = RealtimeHost(overlay: overlay, codex: codex)
    private lazy var bridge = HermesBridge(server: server, host: host, focus: focus)
    private lazy var notch = NotchController(host: host, focus: focus, hermes: bridge.hermes)
    private var presence: Timer?
    /// The talk shortcut is being held (talking on the Mac).
    private var macTalkHeld = false
    private let workspace = WorkspaceStore()
    private lazy var web = WebServer(store: workspace)
    /// Tasks, notes, the pomodoro and meeting notes also live in Keramik Hub, for the iPhone and Hermes.
    private lazy var sync = WorkspaceSync(isMac: true, send: { try await HubNotesAPI.call("workspace", method: "POST", data: $0) },
                                          mine: { [workspace] in workspace.snapshot }, receive: { [workspace] in workspace.apply($0) })
    private lazy var history = HermesHistory(store: workspace, session: { [gateway = bridge.hermes] in await gateway.session($0, bot: $1) },
                                             change: { [gateway = bridge.hermes] in await gateway.changeSession($0, bot: $1, $2) })
    /// Sorts your tasks with the Hermes that also answers your chats.
    private lazy var tasks: TaskRouter = {
        let gateway = bridge.hermes
        let router = TaskRouter(store: workspace, ask: { request, instructions in
            try await gateway.runSync(request, instructions: instructions, session: TaskRouter.session, timeoutSeconds: 300,
                                      viaHub: HubSettings.configured, listed: true)
        })
        router.nameSession = { _ = await gateway.changeSession(TaskRouter.session, ["title": TaskRouter.sessionTitle, "archived": false]) }
        router.needsYou = { chat in gateway.waitingForYou.contains { $0.run.workspaceThreadID == chat } }
        return router
    }()
    private lazy var workspaceWindow = WorkspaceWindow(store: workspace)


    func applicationDidFinishLaunching(_ notification: Notification) {
        let atLogin = LaunchClock.atLogin
        LaunchClock.mark("ready to start")
        Fonts.registerBundled()
        Settings.shared.appearance.apply()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = MenuIcon.make()
        statusItem.button?.toolTip = "Keramik"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        overlay.onFace = { [weak self] face in
            guard let self else { return }
            self.server.send(face)
            self.avatarWindow.update(face)
            if self.settings.notchMode { self.notch.face(face) }
        }
        overlay.onLook = { [weak self] point in self?.avatarWindow.look(at: point) }
        overlay.start()
        macTools.announce = { [weak self] text in self?.notch.announce(text) }
        showDemoBubbleIfAsked()
        checkPermissions()
        if let path = ProcessInfo.processInfo.environment["GOOGLY_DEMO_TRANSCRIBE"], let audio = FileManager.default.contents(atPath: path) {
            // Transcribes an audio file into a throwaway notes folder, prints the lines and quits.
            Task {
                do {
                    let result = try await MeetingNotes.transcribe(audio: audio, session: "demo0000", index: 1, sessionStarted: Date())
                    for s in result.segments { print("[\(s.start)] \(s.speaker): \(s.text)") }
                    try? FileManager.default.removeItem(at: result.folder)
                } catch { print("failed:", error) }
                exit(0)
            }
        }
        if let question = ProcessInfo.processInfo.environment["GOOGLY_DEMO_RESEARCH"] {
            host.demoResearch(question, out: ProcessInfo.processInfo.environment["GOOGLY_DEMO_OUT"] ?? "/tmp/googly-report")
        }
        host.focus = focus
        focus.onChange = { [weak self] state in
            guard let data = try? JSONEncoder().encode(state), let text = String(data: data, encoding: .utf8) else { return }
            self?.server.broadcast(Packet(command: "focusState", text: text))
            self?.notch.update(focus: state.current, sync: state)
            self?.web.sendFocus(state)
            self?.workspaceWindow.model.currentFocus = state.current
            self?.workspaceWindow.model.focusHistory = state.history
        }
        focus.onNudge = { [weak self] message, target in
            guard let self else { return }
            self.host.focusNudge(message, target: target)
            self.server.broadcast(Packet(command: "focusChirp", text: message))
            self.avatarWindow.react("stop")
            if self.server.phoneNames.isEmpty, self.settings.notchMode { self.notch.voice.focusChirp() }
        }
        focus.onPomodoro = { [weak self] message in
            // Off to a break / break's over: his bubble, a chirp on every device, and the notch drops open.
            guard let self else { return }
            self.host.focusNudge(message, target: nil)
            self.server.broadcast(Packet(command: "focusChirp", text: message))
            if self.settings.notchMode {
                self.notch.announce(message)
                if self.server.phoneNames.isEmpty { self.notch.voice.focusChirp() }
            }
        }
        focus.startService()
        AIServices.hermes = bridge.hermes
        bridge.start()
        bridge.journal.meetingsHistory = { [weak self] in
            if #available(macOS 15, *) { return self?.meetings?.allTimeSummaries ?? [] }
            return []
        }
        bridge.onHermesChange = { [weak self] in
            guard let self else { return }
            self.notch.refreshHermes()
            self.tasks.check()
            self.workspaceWindow.model.hermesApprovals = self.bridge.hermes.waitingForYou.compactMap { run, prompt in
                guard let threadID = run.workspaceThreadID else { return nil }
                return WorkspaceHermesApproval(threadID: threadID, runID: run.id, prompt: prompt)
            }
        }
        bridge.deliverNote = { [weak self] note in self?.notch.deliver(note) ?? false }
        if #available(macOS 15, *) {
            bridge.meetingContext = { [weak self] in self?.meetings?.hermesContextSummary() }
        }
        notch.model.openSettings = { [weak self] in self?.showSettings(.focus) }  // the notch's timer button
        if ProcessInfo.processInfo.environment["GOOGLY_DEMO_SETTINGS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.openSettings() }
        }
        startWorkspace()
        // You opened the app, so its window comes first; the notch, the robot and Codex follow once it's drawn.
        if !atLogin { workspaceWindow.show() }
        LaunchClock.afterFirstFrame { [weak self] in self?.startExtras() }
        if #available(macOS 15, *) {
            let detector = TeamsMeetingDetector()
            meetingDetector = detector
            detector.start { [weak self] in self?.meetings }
        }
        if CommandLine.arguments.contains("--pair") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.pairingPanel.show() }
        }
        server.onPhonesChanged = { [weak self] names in
            self?.refreshIcon()
            guard let self else { return }
            // A newly connected phone learns where the hub is (so it also works away from the Mac).
            if !names.isEmpty, let hub = HubSettings.phonePayload { self.server.broadcast(Packet(command: "hubConfig", text: hub)) }
            // In notch mode the Mac itself keeps focus going; otherwise losing the phone pauses it.
            if names.isEmpty, !self.settings.notchMode { self.focus.disconnected() }
            if names.isEmpty, self.host.awake, !self.notch.isListening { self.host.setAwake(false) }
            self.updateNotchPresence()
        }
        server.onRequest = { [weak self] packet, reply in
            guard let self else { return }
            if WorkspacePhoneLink.handles(packet.command) {
                WorkspacePhoneLink.handle(packet, store: self.workspace, transcript: { id in
                    guard #available(macOS 15, *) else { return nil }
                    return self.meetings?.archive.first { $0.id == id }?.transcript
                }, reply: reply)
            } else if packet.command?.hasPrefix("focus") == true {
                self.focus.heartbeat()
                let args = packet.text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
                var result = ""
                switch packet.command {
                case "focusStart": result = self.focus.start(task: args["task"] as? String ?? "", minutes: args["minutes"] as? Double)
                case "focusBreak": result = self.focus.takeBreak()
                case "focusSkipBreak": result = self.focus.skipBreak()
                case "focusPomodoro":
                    if let json = args["pomodoro"] as? String, let s = try? JSONDecoder().decode(PomodoroRhythm.self, from: Data(json.utf8)) {
                        result = self.focus.setPomodoro(s)
                    } else { result = "Couldn't read those Pomodoro settings." }
                case "focusPause": result = self.focus.pause()
                case "focusResume": result = self.focus.resume()
                case "focusEnd": result = self.focus.end()
                case "focusTestNudge": result = self.focus.testNudge()
                case "focusDeveloperMode":
                    if let enabled = args["developerMode"] as? Bool { result = self.focus.setDeveloperMode(enabled) }
                    else { result = "Specify whether Developer Mode is on or off." }
                case "focusSync": self.focus.sync()
                default: break
                }
                reply(Packet(command: "focusReply", callID: packet.callID, text: result))
            } else if !self.bridge.handle(packet, reply: reply) { self.host.handle(packet, reply: reply) }
        }
        server.start()
        host.onChange = { [weak self] in self?.refreshIcon() }
        codex.onEvent = { [weak self] event in self?.codexEvent(event) }

        registerShortcuts()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateNotchPresence() }
        }
    }

    /// Everything that isn't the window: the notch, the floating robot, the Huion tablet and Codex.
    private func startExtras() {
        applyNotchMode()
        startHuion()
        if settings.showAvatarWindow { avatarWindow.show() }
        if settings.hidden { applyHidden() }
        codex.warmUp()
        if #available(macOS 15, *) {
            // The meetings themselves load when you open them; the iPhone's notes shouldn't wait for that.
            Task { [workspace] in workspace.setMeetings(await Task.detached(priority: .utility) { MeetingSession.savedNotes() }.value) }
        }
        LaunchClock.mark("everything running")
    }

    /// Tasks in the Mac's apps are offered in chats while computer control is on; switching it off stops a running one.
    private func applyComputerUse() {
        guard settings.computerControl, ComputerUse.isInstalled else {
            codex.stopComputer()
            workspace.computer = nil
            return
        }
        workspace.computer = { [codex] in try await codex.runComputerTask($0, chat: $1, earlier: $2, onStep: $3) }
    }

    /// Asked for by voice: runs as a chat, and he says how it went.
    private func startComputerTask(_ task: String) -> String {
        do {
            let chat = try workspace.send(ChatRequest(threadID: nil, text: task, model: ChatModelInfo.computer.id))
            Task {
                guard let answer = await workspace.answer(in: chat), answer.status != .stopped else { return }
                let text = answer.status == .failed ? answer.error ?? "Das hat nicht geklappt." : answer.text
                codexEvent(.finished(note: "The task in the Mac's apps (\"\(CodexController.short(task, 160))\") \(answer.status == .failed ? "failed" : "is done"). Result: \(CodexController.short(text, 900))",
                                     line: CodexController.short(text, 160)))
            }
            return "Started. It works in the background and reports back when it's done. Say so in a few words."
        } catch {
            return error.localizedDescription
        }
    }

    /// Todos, notes, chats and the pomodoro: shared with the phone, the web app and the Keramik window.
    private func startWorkspace() {
        workspace.chatContext = { [weak self] in
            guard let session = self?.focus.current, session.status != .ended else { return "" }
            return "Laufende Keramik-Fokus-Session: \(session.task) (\(session.status.rawValue), noch \(Int(session.remaining / 60)) Min.)"
        }
        workspace.listen(snapshot: { [weak self] snapshot in
            self?.server.broadcast(Packet(command: "wsState", text: WorkspaceCoding.string(snapshot)))
        }, delta: { [weak self] delta in
            self?.server.broadcast(Packet(command: "chatDelta", text: WorkspaceCoding.string(delta)))
        })
        workspace.listen(snapshot: { [weak self] _ in self?.sync.changed() }, delta: { _ in })
        sync.start(every: 20)
        workspace.onPomodoroChange = { [weak self] old, new in self?.pomodoroChanged(from: old, to: new) }
        focus.onRhythmChange = { [weak self] rhythm in self?.copyRhythmToWorkspace(rhythm) }
        workspace.enableHermes(bridge.hermes)
        applyComputerUse()
        host.startComputerTask = { [weak self] in self?.startComputerTask($0) ?? "" }
        RealtimeHost.bots = { [weak self] in self?.workspace.snapshot.bots ?? [] }
        workspace.start()
        history.start()
        tasks.start()
        workspaceWindow.model.retrySorting = { [weak self] in self?.tasks.retry() }
        copyRhythmToWorkspace(focus.pomodoro)
        web.focusState = { [weak self] in
            guard let self else { return nil }
            return FocusSync(current: self.focus.current, history: self.focus.history, revision: 0, developerMode: self.focus.developerMode)
        }
        web.focusCommand = { [weak self] command, args in self?.runFocusCommand(command, args) ?? "" }
        web.meetings = { [weak self] path, query in
            guard #available(macOS 15, *), let meetings = self?.meetings else { return nil }
            return MeetingAPI.respond(path: path, query: query, snapshot: meetings.apiSnapshot)
        }
        web.start()
        workspaceWindow.phoneName = { [weak self] in self?.server.phoneNames.first }
        if #available(macOS 15, *) {
            // Lazy: the meeting archive loads the first time Meetings is shown.
            workspaceWindow.model.meetingsPane = { [weak self] part, search in
                self?.meetings?.embeddedView(part, search: search) ?? AnyView(EmptyView())
            }
            workspaceWindow.model.newMeeting = { [weak self] in self?.meetings?.startNewTimedMeeting() }
        }
        workspaceWindow.model.focusCommand = { [weak self] command, task, minutes in
            self?.runFocusCommand(command, ["task": task, "minutes": minutes]) ?? ""
        }
        workspaceWindow.openSettingsWindow = { [weak self] in self?.openSettings() }
        workspaceWindow.openPomodoroSettings = { [weak self] in self?.showSettings(.focus) }
        workspaceWindow.model.answerHermesApproval = { [gateway = bridge.hermes] approval, answer in
            let result = await gateway.respond(runID: approval.runID, promptID: approval.prompt.id, choice: answer)
            guard ["Allowed.", "Denied.", "Answer sent to Hermes."].contains(result) else {
                throw WorkspaceError(result)
            }
        }
        workspaceWindow.model.loadHermesModels = { [gateway = bridge.hermes] in try await gateway.modelCatalog(bot: $0) }
        workspaceWindow.model.currentFocus = focus.current
        workspaceWindow.model.focusHistory = focus.history
    }

    /// Connects the Huion Note X10 (USB + BLE), handwriting OCR, Keramik Hub sync, and the Screen Annotator.
    private func startHuion() {
        let uiHuion = workspaceWindow.model.huion
        uiHuion.isAvailable = true
        uiHuion.orientation = huion.orientation
        uiHuion.deleteAfterSync = huion.deleteAfterOfflineSync

        func pushStatus() {
            uiHuion.usbConnected = huion.usbConnected
            uiHuion.bleConnected = huion.bleState.isConnected
            uiHuion.isConnected = huion.isAnyDeviceConnected
            uiHuion.statusText = huion.isSyncingOffline ? huion.bleState.label : huion.statusHeadline
            uiHuion.isSyncingOffline = huion.isSyncingOffline
            uiHuion.syncMessage = huion.syncSummary
            uiHuion.pinRequired = huion.pinRequired
            uiHuion.deleteAfterSync = huion.deleteAfterOfflineSync
            uiHuion.orientation = huion.orientation
        }

        huion.$usbConnected.sink { _ in Task { @MainActor in pushStatus() } }.store(in: &huionCancellables)
        huion.$bleState.sink { _ in Task { @MainActor in pushStatus() } }.store(in: &huionCancellables)
        huion.$batteryPercent.sink { _ in Task { @MainActor in pushStatus() } }.store(in: &huionCancellables)
        huion.$isSyncingOffline.sink { _ in Task { @MainActor in pushStatus() } }.store(in: &huionCancellables)
        huion.$syncSummary.sink { _ in Task { @MainActor in pushStatus() } }.store(in: &huionCancellables)
        huion.$pinRequired.sink { _ in Task { @MainActor in pushStatus() } }.store(in: &huionCancellables)
        huion.$deleteAfterOfflineSync.sink { _ in Task { @MainActor in pushStatus() } }.store(in: &huionCancellables)
        huion.$orientation.sink { _ in Task { @MainActor in pushStatus() } }.store(in: &huionCancellables)

        huion.onNotePenSample = { [weak uiHuion] sample in
            uiHuion?.liveSample = sample
            uiHuion?.liveSampleSeq &+= 1
        }

        // Physical "New Page" button on the Huion Note X10 -> open a fresh ink page immediately!
        huion.onNewPageRequested = { [weak self] in
            guard let self else { return }
            if self.screenAnnotator.isVisible {
                self.screenAnnotator.snapshotForRecordingIfNeeded()
                if !self.screenAnnotator.model.strokes.isEmpty {
                    let drawing = InkDrawing(aspectRatio: 16.0 / 9.0, paper: .dark, strokes: self.screenAnnotator.model.strokes)
                    _ = HuionArchive.save(drawing: drawing, namePrefix: "screen-page")
                    _ = self.workspaceWindow.model.addNote(title: "Bildschirm-Notiz", body: "", drawing: drawing, source: "screen-annotation")
                }
                self.screenAnnotator.model.clear()
                return
            }
            // Preserve the last used paper style if any recent ink note exists.
            let paper = self.workspace.snapshot.visibleNotes.first(where: { $0.drawing != nil })?.drawing?.paper ?? .paper
            let newID = self.workspaceWindow.model.addNote(drawing: InkDrawing(paper: paper), source: "huion-live")
            self.workspaceWindow.model.huion.pendingSelectNoteID = newID
            self.workspaceWindow.model.huion.newPageRequestSeq &+= 1
            self.workspaceWindow.show(tab: .notes)
        }

        uiHuion.connectBLE = { [weak self] in self?.huion.connectBLE() }
        uiHuion.disconnectBLE = { [weak self] in self?.huion.disconnectBLE() }
        uiHuion.startBLELivePen = { [weak self] in self?.huion.startBLELivePen() }
        uiHuion.syncOffline = { [weak self] pin in self?.huion.syncOfflinePages(pin: pin) }
        uiHuion.openScreenAnnotator = { [weak self] in self?.screenAnnotator.toggle() }
        uiHuion.openArchiveFolder = {
            try? FileManager.default.createDirectory(at: HuionArchive.folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(HuionArchive.folder)
        }
        if #available(macOS 15, *) {
            uiHuion.openMeetingWindow = { [weak self] in self?.meetings?.show() }
        }
        uiHuion.toggleVideoTimer = { [weak self] in
            guard let self else { return }
            if self.standaloneVideoTimerStartedAt == nil {
                self.standaloneVideoTimerStartedAt = Date()
            } else {
                self.standaloneVideoTimerStartedAt = nil
            }
            self.syncRecordingClock()
        }
        uiHuion.onNoteDrawingUpdated = { [weak self] note in
            guard let self, let drawing = note.drawing, !drawing.isEmpty else { return }
            let offset = drawing.videoTimeRange?.start ?? self.activeRecordingOffset()
            if #available(macOS 15, *), let meetings = self.meetings, meetings.recording {
                meetings.recordDrawing(
                    source: "Notiz",
                    noteID: note.id,
                    drawing: drawing,
                    offsetSeconds: offset,
                    ocrText: note.body.isEmpty ? nil : note.body
                )
            } else if let offset {
                // Standalone video timer: save a timecode-named copy to the notes folder
                let stamp = InkDrawing.formatFileTime(offset)
                _ = HuionArchive.save(drawing: drawing, namePrefix: "video-\(stamp)-notiz")
            }
        }
        uiHuion.setOrientation = { [weak self] orient in self?.huion.orientation = orient }
        uiHuion.setDeleteAfterSync = { [weak self] flag in self?.huion.deleteAfterOfflineSync = flag }
        uiHuion.transcribeDrawing = { [weak self] drawing in
            let model = self?.workspace.snapshot.defaultModel ?? ChatEngine.fallbackModel
            let res = try await HuionOCR.transcribe(drawing, model: model)
            return (res.title, res.markdown, res.todos)
        }
        uiHuion.exportDrawing = { drawing, name in
            HuionArchive.save(drawing: drawing, namePrefix: name)?.svg
        }

        // Offline BLE page import -> local archive + Keramik Note + background AI OCR.
        huion.onOfflinePageImported = { [weak self] pageIndex, drawing in
            guard let self else { return false }
            let archived = HuionArchive.save(drawing: drawing, namePrefix: "page-\(pageIndex + 1)")
            let noteID = self.workspaceWindow.model.addNote(
                title: "Huion Seite \(pageIndex + 1)",
                body: "",
                drawing: drawing,
                source: "huion-offline"
            )
            self.workspace.save()

            // Run AI handwriting OCR asynchronously so transfer stays fast.
            let ocrModel = self.workspace.snapshot.defaultModel ?? ChatEngine.fallbackModel
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let res = try? await HuionOCR.transcribe(drawing, model: ocrModel),
                   var note = self.workspaceWindow.model.note(noteID) {
                    if !res.title.isEmpty { note.title = res.title }
                    note.body = res.markdown
                    self.workspaceWindow.model.update(note)
                }
            }
            return archived != nil
        }

        // Screen Annotator -> Keramik Chat, Hermes, Keramik Note, or automatic Meeting timeline snapshot.
        screenAnnotator.onMeetingDrawingSnapshot = { [weak self] offset, drawing, png in
            guard let self, !drawing.isEmpty else { return }
            if #available(macOS 15, *), let meetings = self.meetings, meetings.recording {
                meetings.recordDrawing(
                    source: "Bildschirm",
                    noteID: nil,
                    drawing: drawing,
                    compositePNG: png,
                    offsetSeconds: offset
                )
            } else {
                let stamp = InkDrawing.formatFileTime(offset)
                _ = HuionArchive.save(drawing: drawing, namePrefix: "video-\(stamp)-bildschirm")
                if let png {
                    let dir = HuionArchive.folder
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try? png.write(to: dir.appendingPathComponent("video-\(stamp)_bildschirm.png"), options: .atomic)
                }
            }
        }
        screenAnnotator.onSendToKeramik = { [weak self] png, prompt in
            guard let self else { return }
            do {
                let att = try self.workspace.storeAttachment(png, name: "bildschirm-markierung.png", mime: "image/png")
                _ = try self.workspace.send(ChatRequest(threadID: nil, text: prompt, attachments: [att]))
                self.workspaceWindow.show(tab: .chat)
            } catch {
                self.host.showReply("Konnte den markierten Bildschirm nicht senden: \(error.localizedDescription)")
            }
        }
        screenAnnotator.onSendToHermes = { [weak self] _, prompt in
            guard let self else { return }
            self.host.showReply("Hab deine Bildschirm-Markierung an Hermes geschickt.")
            Task { await self.bridge.hermes.send(prompt) }
        }
        screenAnnotator.onSaveAsNote = { [weak self] drawing, png in
            guard let self else { return }
            let saved = HuionArchive.save(drawing: drawing, namePrefix: "screen")
            var body = ""
            if let png {
                let dir = HuionArchive.folder
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
                let shotURL = dir.appendingPathComponent("screen_\(f.string(from: Date())).png")
                if (try? png.write(to: shotURL, options: .atomic)) != nil {
                    body = "Screenshot: `\(shotURL.path)`"
                }
            } else if let svg = saved?.svg {
                body = "SVG: `\(svg.path)`"
            }
            _ = self.workspaceWindow.model.addNote(
                title: "Bildschirm-Notiz",
                body: body,
                drawing: drawing,
                source: "screen-annotation"
            )
            self.workspaceWindow.show(tab: .notes)
        }

        huion.start()
        pushStatus()
        syncRecordingClock()
    }

    private func activeRecordingOffset() -> Double? {
        guard let started = meetingRecordingStartedAt ?? standaloneVideoTimerStartedAt else { return nil }
        return max(0, Date().timeIntervalSince(started))
    }

    private func syncRecordingClock() {
        let activeDate = meetingRecordingStartedAt ?? standaloneVideoTimerStartedAt
        let label = meetingRecordingStartedAt != nil ? "Call-Aufnahme" : (standaloneVideoTimerStartedAt != nil ? "Video-Timer" : nil)
        workspaceWindow.model.huion.recordingStartedAt = activeDate
        workspaceWindow.model.huion.recordingLabel = label
        screenAnnotator.setRecordingStartedAt(activeDate)
    }

    private func runFocusCommand(_ command: String, _ args: [String: Any]) -> String {
        switch command {
        case "focusStart": return focus.start(task: args["task"] as? String ?? "", minutes: args["minutes"] as? Double)
        case "focusPause": return focus.pause()
        case "focusResume": return focus.resume()
        case "focusEnd": return focus.end()
        default: return ""
        }
    }

    /// Keramik cheers when a pomodoro phase ends and, if asked, watches the screen during focus phases.
    private func pomodoroChanged(from old: PomodoroState?, to new: PomodoroState?) {
        guard let new else { return }
        copyWorkspaceLengthsToRhythm(new.settings)
        let finishedNaturally = old.map { o in
            o.isRunning && o.phase != new.phase &&
                abs(new.updatedAt.timeIntervalSince(o.startedAt!.addingTimeInterval(o.pausedRemaining ?? o.duration))) < 0.01
        } ?? false
        if finishedNaturally, let old {
            let line = old.phase == .focus ? "Runde geschafft! Zeit für eine kleine Pause." : "Pause vorbei. Bereit für die nächste Runde?"
            host.showReply(line)
            server.broadcast(Packet(command: "codexChirp", text: line))
        }
        guard new.settings.watchScreen || focus.hasSession else { return }
        let focusing = new.phase == .focus
        if focusing && new.isRunning && old?.phaseID != new.phaseID && new.settings.watchScreen {
            if focus.hasSession { _ = focus.end() }
            let label = new.label.isEmpty ? "Pomodoro-Fokus" : new.label
            _ = focus.start(task: label, minutes: max(1, new.remaining(at: Date()) / 60))
        } else if focusing && new.isPaused && old?.isRunning == true {
            focus.pause("Pomodoro pausiert")
        } else if focusing && new.isRunning && old?.isPaused == true {
            _ = focus.resume()
        } else if !focusing && old?.phase == .focus && focus.hasSession {
            _ = focus.end()
        }
    }

    // One Pomodoro rhythm everywhere: Settings ▸ Fokus, the Pomodoro tab (Mac, iPhone, web),
    // the notch and Keramik's focus breaks all use the same lengths. These two keep them in step.

    private func copyRhythmToWorkspace(_ r: PomodoroRhythm) {
        var state = workspace.snapshot.pomodoro ?? PomodoroState()
        let s = state.settings
        guard s.focusMinutes != r.focusMinutes || s.shortBreakMinutes != r.shortBreakMinutes
                || s.longBreakMinutes != r.longBreakMinutes || s.roundsPerLongBreak != r.roundsBeforeLongBreak else { return }
        state.settings.focusMinutes = r.focusMinutes
        state.settings.shortBreakMinutes = r.shortBreakMinutes
        state.settings.longBreakMinutes = r.longBreakMinutes
        state.settings.roundsPerLongBreak = r.roundsBeforeLongBreak
        state.updatedAt = max(Date(), state.updatedAt.addingTimeInterval(0.001))
        var partial = WorkspaceSnapshot()
        partial.pomodoro = state
        workspace.apply(partial)
    }

    private func copyWorkspaceLengthsToRhythm(_ s: PomodoroSettings) {
        var r = focus.pomodoro
        guard s.focusMinutes != r.focusMinutes || s.shortBreakMinutes != r.shortBreakMinutes
                || s.longBreakMinutes != r.longBreakMinutes || s.roundsPerLongBreak != r.roundsBeforeLongBreak else { return }
        r.focusMinutes = s.focusMinutes
        r.shortBreakMinutes = s.shortBreakMinutes
        r.longBreakMinutes = s.longBreakMinutes
        r.roundsBeforeLongBreak = s.roundsPerLongBreak
        focus.setPomodoro(r)
    }

    /// "Keramik schaut mit" belongs to the Pomodoro tab's state; Settings ▸ Fokus shows it too.
    private var pomodoroWatchesScreen: Bool {
        get { workspace.snapshot.pomodoro?.settings.watchScreen ?? false }
        set {
            var state = workspace.snapshot.pomodoro ?? PomodoroState()
            guard state.settings.watchScreen != newValue else { return }
            state.settings.watchScreen = newValue
            state.updatedAt = max(Date(), state.updatedAt.addingTimeInterval(0.001))
            var partial = WorkspaceSnapshot()
            partial.pomodoro = state
            workspace.apply(partial)
        }
    }

    @objc private func openWorkspace() { workspaceWindow.show() }

    func application(_ application: NSApplication, open urls: [URL]) {
        // Old links to the removed control window open the Keramik window, which has everything it had.
        if urls.contains(where: { $0.scheme == "bluey-control" && $0.host == "open" }) {
            workspaceWindow.show()
        }
    }

    @objc private func openWebApp() { NSWorkspace.shared.open(web.url) }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        workspaceWindow.show()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if #available(macOS 15, *), let meetings {
            if meetings.recording || meetings.changingCapture {
                Task {
                    await meetings.stop()
                    while meetings.changingCapture { try? await Task.sleep(for: .milliseconds(50)) }
                    await meetings.stop()
                    sender.reply(toApplicationShouldTerminate: true)
                }
                return .terminateLater
            } else if meetings.isTrackingTime {
                meetings.finishTimer()
            }
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        huion.stop()
        screenAnnotator.hide()
        notch.stop()
        workspace.save()
        focus.shutdown()
        codex.shutdown()
    }

    /// A Codex job finished or wants a yes. Awake, he hears about it and says so himself (bubble, chirp,
    /// and it lands in the phone's session history). Asleep, the bubble shows here and the phone chirps.
    private func codexEvent(_ event: CodexController.Event) {
        let (note, line, isApproval): (String, String, Bool) = {
            switch event {
            case .finished(let note, let line): return (note, line, false)
            case .approval(let note, let line): return (note, line, true)
            }
        }()
        if notch.deliver(note) { return }
        if host.awake, !server.phoneNames.isEmpty {
            server.broadcast(Packet(command: "codexNote", text: note))
            return
        }
        Task { @MainActor in
            // Approvals need the exact ask; finished jobs get a proper one-liner from him.
            let text = isApproval ? line : (await CodexLine.write(note) ?? line)
            self.host.showReply(text)
            self.server.broadcast(Packet(command: "codexChirp", text: text))
        }
    }

    @objc private func addCodexFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Hinzufügen"
        panel.message = "Ordner, in denen Codex arbeiten darf, wenn du Keramik fragst"
        guard panel.runModal() == .OK else { return }
        CodexProjects.added = CodexProjects.added + panel.urls.map(\.path).filter { !CodexProjects.added.contains($0) }
    }

    @objc private func openCodexJob(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { codex.open(threadID: id) }
    }

    @objc private func openCodex() { NSWorkspace.shared.open(URL(string: "codex://")!) }

    // MARK: Shortcuts and hiding

    /// (Re-)registers every global shortcut from Settings ▸ Shortcuts. Returns the ones macOS refused.
    @discardableResult
    func registerShortcuts() -> [ShortcutAction] {
        HotKeys.shared.unregisterAll()
        var refused: [ShortcutAction] = []
        for action in ShortcutAction.allCases {
            guard let shortcut = ShortcutStore.get(action) else { continue }
            let ok: Bool
            switch action {
            case .talk:
                // Hold to talk on the Mac; with a phone connected it wakes the phone (like double tapping it).
                ok = HotKeys.shared.register(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers, onRelease: { [weak self] in
                    guard let self, self.macTalkHeld else { return }
                    self.macTalkHeld = false
                    self.notch.endTalk()
                }) { [weak self] in
                    guard let self else { return }
                    if self.server.phoneNames.isEmpty, self.settings.notchMode {
                        if self.settings.hidden { self.toggleHidden() }
                        self.macTalkHeld = true
                        self.notch.beginTalk()
                    } else { self.toggleAwake() }
                }
            default:
                ok = HotKeys.shared.register(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in
                    self?.perform(action)
                }
            }
            if !ok { refused.append(action) }
        }
        return refused
    }

    private func perform(_ action: ShortcutAction) {
        switch action {
        case .talk: break
        case .typeToKeramik: typeToKeramik()
        case .newTask: newTask()
        case .hide: toggleHidden()
        case .wake: toggleAwake()
        case .stop: stopActions()
        case .pointHere: pointHere()
        case .followMouse: toggleFollow()
        case .stopPointing: overlay.goHome()
        case .notes: quickNotes.toggle()
        case .annotateScreen: screenAnnotator.toggle()
        case .meetingNotes: openMeetings()
        case .meetingRecord: toggleMeetingRecording()
        case .meetingToT3: openMeetingToT3()
        case .micMute: macTools.toggleMic()
        case .teamsMute: macTools.toggleTeams()
        }
    }

    /// Makes him disappear everywhere (notch, pointer, avatar window) or come back.
    @objc func toggleHidden() {
        settings.hidden.toggle()
        applyHidden()
    }

    private func applyHidden() {
        let hidden = settings.hidden
        overlay.setHidden(hidden)
        notch.setHidden(hidden)
        if hidden {
            avatarWindow.hide()
            if notch.isListening { notch.voice.sleep() }
        } else if settings.showAvatarWindow {
            avatarWindow.show()
        }
        statusItem.button?.alphaValue = hidden ? 0.45 : 1
    }

    private func refreshIcon() {
        statusItem.button?.appearsDisabled = server.phoneNames.isEmpty && !settings.notchMode
    }

    // MARK: Actions

    @objc private func pointHere() {
        let m = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first else { return }
        overlay.mode = .pinned(CGPoint(x: m.x - screen.frame.minX, y: screen.frame.maxY - m.y))
    }

    @objc private func toggleFollow() {
        settings.followMouse.toggle()
        overlay.goHome()
    }


    /// For checking the speech bubble's look: GOOGLY_DEMO_BUBBLE=top|middle|home shows a sample reply.
    private func showDemoBubbleIfAsked() {
        guard let where_ = ProcessInfo.processInfo.environment["GOOGLY_DEMO_BUBBLE"],
              let size = NSScreen.screens.first?.frame.size else { return }
        let y: CGFloat = where_ == "top" ? 40 : size.height * 0.55
        let thing = CGRect(x: size.width * 0.3, y: y, width: 90, height: 22)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if where_ != "home" {
                self.overlay.mode = .pinned(CGPoint(x: thing.midX, y: thing.maxY + 3))
                self.overlay.view.speechTarget = thing
            }
            self.overlay.view.caption = ProcessInfo.processInfo.environment["GOOGLY_DEMO_TEXT"]
                ?? "That's the prompt box, where you type your question. Cheeky little thing."
        }
        // GOOGLY_DEMO_OUT=path.png saves a picture of the overlay (on dark grey) and quits.
        if let out = ProcessInfo.processInfo.environment["GOOGLY_DEMO_OUT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                let view = self.overlay.view
                let scale: CGFloat = 1
                let w = Int(view.bounds.width * scale), h = Int(view.bounds.height * scale)
                guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
                ctx.setFillColor(NSColor(white: 0.12, alpha: 1).cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setFillColor(NSColor(white: 0.5, alpha: 1).cgColor)
                ctx.fill(CGRect(x: thing.minX, y: view.bounds.height - thing.maxY, width: thing.width, height: thing.height))
                ctx.scaleBy(x: scale, y: scale)
                view.layer?.presentation()?.render(in: ctx) ?? view.layer?.render(in: ctx)
                if let image = ctx.makeImage() {
                    let rep = NSBitmapImageRep(cgImage: image)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                exit(0)
            }
        }
    }
    @objc private func testAvatarMood(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { avatarWindow.test(mood: id) }
    }
    @objc private func testAvatarReaction(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { avatarWindow.react(id) }
    }
    @objc private func pairPhone() { pairingPanel.show() }
    @objc private func pauseFocus() { focus.pause() }
    @objc private func resumeFocus() { _ = focus.resume() }
    @objc private func endFocus() { _ = focus.end() }

    @objc private func toggleAwake() {
        if server.phoneNames.isEmpty, settings.notchMode {
            if notch.isListening { notch.voice.sleep() } else { notch.voice.wake() }
            return
        }
        server.broadcast(Packet(command: host.awake ? "sleep" : "wake"))
    }

    /// Pomodoro in the menu shows where you are and offers a break. Its settings live only in
    /// Settings ▸ Fokus, so there's one place to change them.
    private func pomodoroMenu() -> NSMenuItem {
        let menu = NSMenu()
        let p = focus.pomodoro
        let summary = NSMenuItem(title: p.enabled ? "\(Int(p.focusMinutes)) min Fokus · \(Int(p.shortBreakMinutes)) min Pause" : "Pomodoro ist aus", action: nil, keyEquivalent: "")
        summary.isEnabled = false
        menu.addItem(summary)
        if p.enabled {
            let rounds = NSMenuItem(title: "\(focus.completedRounds) von \(p.roundsBeforeLongBreak) Runden in diesem Zyklus geschafft", action: nil, keyEquivalent: "")
            rounds.isEnabled = false
            menu.addItem(rounds)
        }
        if focus.rest == nil, p.enabled {
            menu.addItem(.separator())
            menu.addItem(item("Jetzt Pause machen", #selector(takeBreak)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Pomodoro-Einstellungen …", #selector(openFocusSettings)))
        return submenu("Pomodoro", menu)
    }

    @objc private func takeBreak() { host.showReply(focus.takeBreak()) }
    @objc private func skipBreak() { host.showReply(focus.skipBreak()) }
    @objc private func openFocusSettings() { showSettings(.focus) }

    /// The notch bar is for laptop-only moments: it steps aside while the phone is connected or an
    /// external monitor is in use (he's visible there instead).
    private func updateNotchPresence() {
        let present = settings.notchMode && settings.showNotchEyes && server.phoneNames.isEmpty
            && !NotchController.externalDisplayConnected
        notch.setSuppressed(!present)
        overlay.setHome(atTop: present)
    }

    /// The task list with the cursor in its field: write it down, Hermes does the rest.
    @objc private func newTask() { workspaceWindow.writeTask() }

    @objc private func typeToKeramik() {
        if settings.hidden { toggleHidden() }
        // Without the notch (mode off or eyes off) typing goes to the chat in the Keramik window.
        if settings.notchMode, notch.openForTyping() { return }
        workspaceWindow.show(tab: .chat)
    }

    /// "Notch-Augen anzeigen" switched: takes effect immediately, no restart.
    private func applyNotchEyes() {
        notch.setEyesEnabled(settings.showNotchEyes)
        updateNotchPresence()
    }

    /// Notch mode: he sits in the notch, listens on the Mac, and the Mac keeps focus sessions alive itself.
    private func applyNotchMode() {
        presence?.invalidate(); presence = nil
        if settings.notchMode {
            notch.start()
            focus.sync()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.focus.heartbeat() }
            }
            RunLoop.main.add(timer, forMode: .common)
            presence = timer
            focus.heartbeat()
        } else {
            notch.stop()
            if server.phoneNames.isEmpty { focus.disconnected() }
        }
        updateNotchPresence()
        refreshIcon()
    }

    /// On launch, asks for whatever he still needs (so Keramik shows up in those Settings lists),
    /// and keeps a small status file so it's easy to check what's allowed.
    private func checkPermissions() {
        guard ProcessInfo.processInfo.environment["GOOGLY_DEMO_OUT"] == nil else { return }
        // Focus only needs Screen Recording. Accessibility is optional for explicit computer control.
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        let status = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Googly/status.txt")
        // Permissions rarely change; a write every 30 s (only when the text changed) keeps the file current enough.
        var last = ""
        let timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            let text = "accessibility=\(ComputerControl.isTrusted) screenRecording=\(CGPreflightScreenCaptureAccess()) computerControl=\(Settings.shared.computerControl)\n"
            guard text != last else { return }
            last = text
            try? text.write(to: status, atomically: true, encoding: .utf8)
        }
        timer.tolerance = 5
        timer.fire()
    }

    /// Meetings are a section of the Keramik window; the separate window is only a pop-out from there.
    @objc func openMeetings() {
        guard #available(macOS 15, *), meetings != nil else { return }
        workspaceWindow.show(tab: .meetings)
    }

    @objc private func toggleMeetingRecording() {
        if #available(macOS 15, *), let meetings {
            openMeetings()
            Task { await meetings.toggleRecording() }
        }
    }

    @objc private func openMeetingToT3() {
        if #available(macOS 15, *), let meetings {
            openMeetings()
            meetings.railTab = .tasks
            meetings.openT3Composer()
        }
    }
    @objc private func openNotes() {
        MeetingNotes.ensureLibraryFolders()
        NSWorkspace.shared.open(MeetingNotes.root)
    }

    @objc private func stopActions() {
        focus.pause("Gestoppt mit \(ShortcutStore.get(.stop)?.display ?? "dem Menü")")
        codex.stopComputer()
        host.stopActions()
    }

    @objc private func allowComputerControl() {
        ComputerControl.askForPermission()
        ComputerControl.openAccessibilitySettings()
    }

    /// Wakes him again so a new personality or set of tools takes effect right away.
    private func restartIfAwake() {
        guard host.awake else { return }
        server.broadcast(Packet(command: "sleep"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.server.broadcast(Packet(command: "wake")) }
    }

    @objc private func editPersonality() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Keramiks Persönlichkeit"
        alert.informativeText = "Beschreib, wer er ist und wie er redet. Wie er auf deinen Bildschirm schaut und zeigt, bleibt fest eingebaut."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 220))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: scroll.bounds)
        text.autoresizingMask = [.width]
        text.isRichText = false
        text.font = NSFont.systemFont(ofSize: 13)
        text.string = RealtimeHost.personality
        text.textContainerInset = NSSize(width: 6, height: 6)
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Sichern")
        alert.addButton(withTitle: "Abbrechen")
        alert.addButton(withTitle: "Zurücksetzen")
        alert.window.initialFirstResponder = text
        switch alert.runModal() {
        case .alertFirstButtonReturn: RealtimeHost.personality = text.string
        case .alertThirdButtonReturn: RealtimeHost.personality = ""
        default: return
        }
        restartIfAwake()
    }

    @objc private func editKeys() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "OpenAI-Schlüssel"
        alert.informativeText = "Bleibt privat auf diesem Mac. Das iPhone bekommt nur kurzlebige Schlüssel."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = Keychain.get(.openai) == nil ? "sk-…" : "Gespeichert. Zum Ersetzen neuen einfügen."
        alert.accessoryView = field
        alert.addButton(withTitle: "Sichern")
        alert.addButton(withTitle: "Abbrechen")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { Keychain.set(.openai, key) }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // Where he is.
        let phones = server.phoneNames
        let where_ = phones.isEmpty ? (settings.notchMode ? "Keramik ist in der Notch" : "Wartet auf das iPhone …")
                                    : "iPhone verbunden: \(phones.joined(separator: ", "))"
        let status = NSMenuItem(title: settings.hidden ? "Keramik ist ausgeblendet" : where_, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Keramik öffnen…", action: #selector(openWorkspace), keyEquivalent: "o")
        open.keyEquivalentModifierMask = [.control, .option]
        open.target = self
        menu.addItem(open)
        let webItem = NSMenuItem(title: "Web-App öffnen (\(web.url.host ?? "127.0.0.1"):\(web.port))", action: #selector(openWebApp), keyEquivalent: "")
        webItem.target = self
        menu.addItem(webItem)
        menu.addItem(.separator())

        // Focus and Pomodoro.
        if let session = focus.current, session.status != .ended {
            let title = NSMenuItem(title: "Fokus: \(session.task) · \(FocusSession.clock(session.remaining))", action: nil, keyEquivalent: "")
            title.isEnabled = false; menu.addItem(title)
            menu.addItem(item(session.status == .running ? "Fokus pausieren" : "Fokus fortsetzen", session.status == .running ? #selector(pauseFocus) : #selector(resumeFocus)))
            menu.addItem(item("Fokus beenden", #selector(endFocus)))
        }
        if let rest = focus.rest {
            let r = NSMenuItem(title: "\(rest.title): noch \(FocusSession.clock(rest.remaining))", action: nil, keyEquivalent: "")
            r.isEnabled = false; menu.addItem(r)
            menu.addItem(item("Pause überspringen", #selector(skipBreak)))
        }
        menu.addItem(pomodoroMenu())
        menu.addItem(.separator())

        // Talking to him.
        menu.addItem(shortcutItem("Keramik schreiben …", #selector(typeToKeramik), .typeToKeramik))
        menu.addItem(shortcutItem("Neue Aufgabe …", #selector(newTask), .newTask))
        let listening = phones.isEmpty ? notch.isListening : host.awake
        let wake = shortcutItem(listening ? "Zuhören beenden" : "Zuhören starten", #selector(toggleAwake), .wake)
        wake.isEnabled = !phones.isEmpty || settings.notchMode
        menu.addItem(wake)
        menu.addItem(bridge.menuItem(target: self))
        if CodexController.isInstalled {
            let codexMenu = NSMenu()
            for job in codex.jobs.suffix(8).reversed() {
                let j = item("\(job.project): \(CodexController.short(job.prompt, 40)) (\(job.status))", #selector(openCodexJob(_:)))
                j.representedObject = job.threadID
                codexMenu.addItem(j)
            }
            if !codex.jobs.isEmpty { codexMenu.addItem(.separator()) }
            codexMenu.addItem(item("Projektordner hinzufügen …", #selector(addCodexFolder)))
            codexMenu.addItem(item("Codex öffnen", #selector(openCodex)))
            menu.addItem(submenu(codex.approvals.isEmpty ? "Codex" : "Codex wartet auf dich", codexMenu))
        }
        menu.addItem(shortcutItem("Schnellnotizen", #selector(toggleQuickNotes), .notes))
        menu.addItem(shortcutItem(screenAnnotator.isVisible ? "Bildschirm-Zeichnen beenden" : "Auf Bildschirm zeichnen",
                                  #selector(toggleScreenAnnotator), .annotateScreen))
        menu.addItem(huionMenu())
        if #available(macOS 15, *), let meetings {
            let openTitle: String
            if let badge = meetings.activeTimerBadgeText {
                openTitle = meetings.recording ? "Meetings · Aufnahme (\(badge))" : "Meetings · Timer (\(badge))"
            } else {
                openTitle = "Meetings öffnen…"
            }
            menu.addItem(shortcutItem(openTitle, #selector(openMeetings), .meetingNotes))
            menu.addItem(shortcutItem(meetings.recording ? "Meeting-Aufnahme stoppen" : "Meeting-Aufnahme starten",
                                      #selector(toggleMeetingRecording), .meetingRecord))
            menu.addItem(shortcutItem("Meeting-Aufgabe an T3 Code…", #selector(openMeetingToT3), .meetingToT3))
        }
        menu.addItem(.separator())

        // Mac-Tools: microphone and Teams mute.
        macTools.start()
        let mic = shortcutItem(macTools.micMuted == true ? "Mikrofon einschalten (\(macTools.micName))" : "Mikrofon stummschalten (\(macTools.micName))",
                               #selector(toggleMicMute), .micMute)
        mic.state = macTools.micMuted == true ? .on : .off
        menu.addItem(mic)
        let teamsTitle: String
        switch macTools.teamsState {
        case .muted: teamsTitle = "Teams-Mikrofon einschalten"
        case .unmuted: teamsTitle = "Teams stummschalten"
        default: teamsTitle = "Teams stummschalten (\(macTools.teamsState.localizedDescription))"
        }
        let teams = shortcutItem(teamsTitle, #selector(toggleTeamsMute), .teamsMute)
        teams.state = macTools.teamsState == .muted ? .on : .off
        menu.addItem(teams)
        macTools.refreshTeams()  // async; the next menu shows the fresh state
        menu.addItem(.separator())

        // Control.
        menu.addItem(shortcutItem(settings.hidden ? "Keramik einblenden" : "Keramik ausblenden", #selector(toggleHidden), .hide))
        menu.addItem(shortcutItem("Aktionen stoppen", #selector(stopActions), .stop))
        // Developer tool: only shown while ⌥ is held when the menu opens.
        if NSEvent.modifierFlags.contains(.option) {
            menu.addItem(.separator())
            menu.addItem(avatarTestMenu())
        }
        menu.addItem(.separator())
        let prefs = NSMenuItem(title: "Einstellungen …", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        menu.addItem(NSMenuItem(title: "Keramik beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func avatarTestMenu() -> NSMenuItem {
        let testMenu = NSMenu()
        for mood in KeramikTest.moods {
            let m = NSMenuItem(title: mood.title, action: #selector(testAvatarMood(_:)), keyEquivalent: "")
            m.target = self; m.representedObject = mood.id; testMenu.addItem(m)
        }
        testMenu.addItem(.separator())
        for reaction in KeramikTest.reactions + [("", "")] + KeramikTest.activities + [("", "")] + KeramikTest.power {
            if reaction.id.isEmpty { testMenu.addItem(.separator()); continue }
            let r = NSMenuItem(title: reaction.title, action: #selector(testAvatarReaction(_:)), keyEquivalent: "")
            r.target = self; r.representedObject = reaction.id; testMenu.addItem(r)
        }
        return submenu("Avatar testen", testMenu)
    }

    /// A menu item that shows the action's current global shortcut.
    private func shortcutItem(_ title: String, _ action: Selector, _ shortcut: ShortcutAction) -> NSMenuItem {
        let key = ShortcutStore.get(shortcut)?.menuKey
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key?.key ?? "")
        item.keyEquivalentModifierMask = key?.modifiers ?? []
        item.target = self
        return item
    }

    private lazy var settingsModel: SettingsModel = {
        let model = SettingsModel(focus: focus, hermes: bridge.hermes)
        model.tasks = tasks
        model.journal = bridge.journal
        model.sendHubToPhone = { [weak self] in
            guard let self, let hub = HubSettings.phonePayload else { return "Hinterlege zuerst die Hub-Adresse." }
            guard !self.server.phoneNames.isEmpty else { return "Das iPhone erhält die Adresse bei der nächsten Verbindung." }
            self.server.broadcast(Packet(command: "hubConfig", text: hub))
            return "Gesendet an \(self.server.phoneNames.joined(separator: ", "))."
        }
        model.applyNotchMode = { [weak self] in self?.applyNotchMode() }
        model.applyNotchEyes = { [weak self] in self?.applyNotchEyes() }
        model.setAvatarWindow = { [weak self] on in
            guard let self else { return }
            if on, !self.settings.hidden { self.avatarWindow.show() } else { self.avatarWindow.hide() }
        }
        model.registerShortcuts = { [weak self] in self?.registerShortcuts() ?? [] }
        model.pairPhone = { [weak self] in self?.pairPhone() }
        model.editPersonality = { [weak self] in self?.editPersonality() }
        model.allowComputerControl = { [weak self] in self?.allowComputerControl() }
        model.computerControlChanged = { [weak self] in
            self?.applyComputerUse()
            self?.restartIfAwake()  // his tools change with it
        }
        model.activityRunning = { [weak self] in self?.bridge.activityRunning ?? false }
        model.startActivityWatch = {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/ActivityWatch.app"), configuration: NSWorkspace.OpenConfiguration())
        }
        model.servicesChanged = { [weak self] in
            self?.applyComputerUse()
            self?.workspace.refreshModels()
            self?.restartIfAwake()
        }
        model.macTools = macTools
        model.openNotesFolder = { [weak self] in self?.openNotes() }
        model.pomodoroWatchesScreen = ({ [weak self] in self?.pomodoroWatchesScreen ?? false },
                                       { [weak self] in self?.pomodoroWatchesScreen = $0 })
        return model
    }()
    private lazy var settingsWindow = SettingsWindowController(model: settingsModel)

    private lazy var macTools = MacToolsController()
    @objc private func toggleMicMute() { macTools.toggleMic() }
    @objc private func toggleTeamsMute() { macTools.toggleTeams() }

    @objc func openSettings() { settingsWindow.show() }
    func showSettings(_ section: SettingsSection) { settingsWindow.show(section: section) }
    @objc private func toggleQuickNotes() { quickNotes.toggle() }
    @objc private func toggleScreenAnnotator() { screenAnnotator.toggle() }
    @objc private func openHuionNotesTab() { workspaceWindow.show(tab: .notes) }
    private func huionMenu() -> NSMenuItem {
        let menu = NSMenu()
        let stateItem = NSMenuItem(title: huion.statusHeadline, action: nil, keyEquivalent: "")
        stateItem.isEnabled = false
        menu.addItem(stateItem)
        if let msg = huion.syncSummary, !msg.isEmpty {
            let m = NSMenuItem(title: msg, action: nil, keyEquivalent: "")
            m.isEnabled = false
            menu.addItem(m)
        }
        menu.addItem(.separator())
        // Bluetooth, offline sync, video timer and the export folder live in Notizen ▸ Huion.
        menu.addItem(item("Notizen mit Stift öffnen …", #selector(openHuionNotesTab)))
        return submenu(huion.isAnyDeviceConnected ? "Huion Note ✓" : "Huion Note", menu)
    }

    /// Menu item that shows its global shortcut (⌃⌥ + key) when given one.
    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = [.control, .option]
        item.target = self
        return item
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}

/// Keramik's face for the menu bar, tinted by macOS like every other icon there.
enum MenuIcon {
    static func make() -> NSImage {
        let image = NSImage(size: NSSize(width: 19, height: 14), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(RobotMark().path(in: rect).cgPath)
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Keramik"
        return image
    }
}
