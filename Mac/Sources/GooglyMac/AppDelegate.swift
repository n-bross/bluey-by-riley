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
    private let controlWindow = BlueyControlWindow()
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
            window.addWorkspaceTodo = { [weak self] title, notes in
                guard let self else { return }
                var partial = WorkspaceSnapshot()
                partial.todos = [TodoItem(title: title, notes: notes)]
                self.workspace.apply(partial)
            }
            window.addWorkspaceNote = { [weak self] title, body in
                guard let self else { return }
                var partial = WorkspaceSnapshot()
                partial.notes = [NoteItem(title: title, body: body)]
                self.workspace.apply(partial)
            }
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
    private lazy var workspaceWindow = WorkspaceWindow(store: workspace)


    func applicationDidFinishLaunching(_ notification: Notification) {
        Fonts.registerBundled()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = MenuIcon.make()
        statusItem.button?.toolTip = "Bluey"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        overlay.onFace = { [weak self] face in
            guard let self else { return }
            self.server.send(face)
            self.web.send(face: face)
            self.workspaceWindow.animator.receive(face, at: Date().timeIntervalSinceReferenceDate)
            self.avatarWindow.update(face)
            if self.settings.notchMode { self.notch.face(face) }
        }
        overlay.onLook = { [weak self] point in self?.avatarWindow.look(at: point) }
        if settings.showAvatarWindow { avatarWindow.show() }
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
            self.workspaceWindow.model.hermesApprovals = self.bridge.hermes.waitingForYou.compactMap { run, prompt in
                guard let threadID = run.workspaceThreadID else { return nil }
                return WorkspaceHermesApproval(threadID: threadID, runID: run.id, prompt: prompt)
            }
        }
        bridge.deliverNote = { [weak self] note in self?.notch.deliver(note) ?? false }
        if #available(macOS 15, *) {
            bridge.meetingContext = { [weak self] in self?.meetings?.hermesContextSummary() }
        }
        notch.model.openSettings = { [weak self] in self?.showSettings(.focus) }  // from the notch's Pomodoro controls
        if ProcessInfo.processInfo.environment["GOOGLY_DEMO_SETTINGS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.openSettings() }
        }
        applyNotchMode()
        startWorkspace()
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
                WorkspacePhoneLink.handle(packet, store: self.workspace, reply: reply)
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
        codex.warmUp()

        registerShortcuts()
        if settings.hidden { applyHidden() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateNotchPresence() }
        }
    }

    /// Todos, notes, chats and the pomodoro: shared with the phone, the web app and the Bluey window.
    private func startWorkspace() {
        workspace.chatContext = { [weak self] in
            guard let session = self?.focus.current, session.status != .ended else { return "" }
            return "Laufende Bluey-Fokus-Session: \(session.task) (\(session.status.rawValue), noch \(Int(session.remaining / 60)) Min.)"
        }
        workspace.listen(snapshot: { [weak self] snapshot in
            self?.server.broadcast(Packet(command: "wsState", text: WorkspaceCoding.string(snapshot)))
        }, delta: { [weak self] delta in
            self?.server.broadcast(Packet(command: "chatDelta", text: WorkspaceCoding.string(delta)))
        })
        workspace.onPomodoroChange = { [weak self] old, new in self?.pomodoroChanged(from: old, to: new) }
        workspace.enableHermes(bridge.hermes)
        workspace.start()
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
        workspaceWindow.openWebApp = { [weak self] in self?.openWebApp() }
        workspaceWindow.pairPhone = { [weak self] in self?.pairingPanel.show() }
        if #available(macOS 15, *) {
            workspaceWindow.openMeetings = { [weak self] in self?.openMeetings() }
            // Lazy: the meeting archive loads the first time Notes ▸ Meetings is shown.
            workspaceWindow.model.meetingsPane = { [weak self] header, search in
                self?.meetings?.embeddedView(header: header, search: search) ?? AnyView(EmptyView())
            }
        }
        workspaceWindow.model.focusCommand = { [weak self] command, task, minutes in
            self?.runFocusCommand(command, ["task": task, "minutes": minutes]) ?? ""
        }
        workspaceWindow.openSettingsWindow = { [weak self] in self?.openSettings() }
        workspaceWindow.model.answerHermesApproval = { [gateway = bridge.hermes] approval, answer in
            let result = await gateway.respond(runID: approval.runID, promptID: approval.prompt.id, choice: answer)
            guard ["Allowed.", "Denied.", "Answer sent to Hermes."].contains(result) else {
                throw WorkspaceError(result)
            }
        }
        workspaceWindow.model.loadHermesModels = { [gateway = bridge.hermes] in try await gateway.modelCatalog() }
        workspaceWindow.model.currentFocus = focus.current
        workspaceWindow.model.focusHistory = focus.history
        startHuion()
        if CommandLine.arguments.contains("--window") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.workspaceWindow.show() }
        }
    }

    /// Connects the Huion Note X10 (USB + BLE), handwriting OCR, Bluey Hub sync, and the Screen Annotator.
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
                // Standalone video timer: save a timecode-named copy to ~/Documents/Bluey Notes/Huion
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
        uiHuion.syncNoteToHub = { note in
            try await HuionOCR.syncToHub(note: note)
        }
        uiHuion.exportDrawing = { drawing, name in
            HuionArchive.save(drawing: drawing, namePrefix: name)?.svg
        }

        // Offline BLE page import -> local archive + Bluey Note + background AI OCR + Bluey Hub sync.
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

            // Run AI handwriting OCR + Bluey Hub sync asynchronously so transfer stays fast.
            let ocrModel = self.workspace.snapshot.defaultModel ?? ChatEngine.fallbackModel
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let res = try? await HuionOCR.transcribe(drawing, model: ocrModel),
                   var note = self.workspaceWindow.model.note(noteID) {
                    if !res.title.isEmpty { note.title = res.title }
                    note.body = res.markdown
                    self.workspaceWindow.model.update(note)
                    if let hubID = try? await HuionOCR.syncToHub(note: note) {
                        note.hubNoteID = hubID
                        self.workspaceWindow.model.update(note)
                    }
                }
            }
            return archived != nil
        }

        // Screen Annotator -> Bluey Chat, Hermes, Bluey Note, or automatic Meeting timeline snapshot.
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
        screenAnnotator.onSendToBluey = { [weak self] png, prompt in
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

    /// Bluey cheers when a pomodoro phase ends and, if asked, watches the screen during focus phases.
    private func pomodoroChanged(from old: PomodoroState?, to new: PomodoroState?) {
        guard let new else { return }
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

    @objc private func openWorkspace() { workspaceWindow.show() }

    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: { $0.scheme == "bluey-control" && $0.host == "open" }) {
            openControlWindow()
        }
    }

    @objc func openControlWindow() {
        let openMeetings: (() -> Void)?
        if #available(macOS 15, *) {
            openMeetings = { [weak self] in self?.openMeetings() }
        } else {
            openMeetings = nil
        }
        controlWindow.show {
            BlueyControlView(
                animator: workspaceWindow.animator,
                openSection: { [weak self] in self?.workspaceWindow.show(tab: $0) },
                toggleListening: { [weak self] in self?.toggleAwake() },
                isListening: { [weak self] in
                    guard let self else { return false }
                    return self.server.phoneNames.isEmpty ? self.notch.isListening : self.host.awake
                },
                openLive: { [weak self] in
                    guard let self else { return }
                    self.workspaceWindow.show(tab: .chat)
                    let model = self.workspaceWindow.model
                    model.openHermesScreen?(model.selectedWorkspaceThread)
                },
                openMeetings: openMeetings,
                stopActions: { [weak self] in self?.stopActions() },
                openSettings: { [weak self] in self?.openSettings() }
            )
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
        panel.prompt = "Add"
        panel.message = "Folders Codex can work in when you ask Bluey"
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
        case .typeToBluey: typeToBluey()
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

    private func pomodoroMenu() -> NSMenuItem {
        let menu = NSMenu()
        let p = focus.pomodoro
        let summary = NSMenuItem(title: p.summary, action: nil, keyEquivalent: "")
        summary.isEnabled = false
        menu.addItem(summary)
        if p.enabled {
            let rounds = NSMenuItem(title: "Rounds done this cycle: \(focus.completedRounds) of \(p.roundsBeforeLongBreak)", action: nil, keyEquivalent: "")
            rounds.isEnabled = false
            menu.addItem(rounds)
        }
        menu.addItem(.separator())
        let on = item("Pomodoro Breaks", #selector(togglePomodoro))
        on.state = p.enabled ? .on : .off
        menu.addItem(on)
        for (index, preset) in PomodoroRhythm.presets.enumerated() {
            let m = item(preset.name, #selector(setPomodoroPreset(_:)))
            m.tag = index
            m.state = p.enabled && p.sameRhythm(preset.settings) ? .on : .off
            menu.addItem(m)
        }
        menu.addItem(item("Custom Times…", #selector(customPomodoro)))
        menu.addItem(.separator())
        let breaks = item("Start Breaks Automatically", #selector(toggleAutoBreaks))
        breaks.state = p.autoStartBreaks ? .on : .off
        menu.addItem(breaks)
        let next = item("Start Next Round Automatically", #selector(toggleAutoNext))
        next.state = p.autoStartFocus ? .on : .off
        menu.addItem(next)
        if focus.rest == nil, p.enabled { menu.addItem(item("Take a Break Now", #selector(takeBreak))) }
        let root = NSMenuItem(title: "Pomodoro", action: nil, keyEquivalent: "")
        root.submenu = menu
        return root
    }

    @objc private func togglePomodoro() { var p = focus.pomodoro; p.enabled.toggle(); focus.setPomodoro(p) }
    @objc private func toggleAutoBreaks() { var p = focus.pomodoro; p.autoStartBreaks.toggle(); focus.setPomodoro(p) }
    @objc private func toggleAutoNext() { var p = focus.pomodoro; p.autoStartFocus.toggle(); focus.setPomodoro(p) }
    @objc private func takeBreak() { host.showReply(focus.takeBreak()) }
    @objc private func skipBreak() { host.showReply(focus.skipBreak()) }
    @objc private func setPomodoroPreset(_ item: NSMenuItem) {
        guard PomodoroRhythm.presets.indices.contains(item.tag) else { return }
        var p = PomodoroRhythm.presets[item.tag].settings
        p.autoStartBreaks = focus.pomodoro.autoStartBreaks
        p.autoStartFocus = focus.pomodoro.autoStartFocus
        focus.setPomodoro(p)
    }

    @objc private func customPomodoro() {
        NSApp.activate(ignoringOtherApps: true)
        let p = focus.pomodoro
        let alert = NSAlert()
        alert.messageText = "Pomodoro Timer"
        alert.informativeText = "Minutes for focus, short break and long break, and how many rounds come before the long break."
        let labels = ["Focus (min)", "Break (min)", "Long break (min)", "Rounds before long break"]
        let values = [p.focusMinutes, p.shortBreakMinutes, p.longBreakMinutes, Double(p.roundsBeforeLongBreak)]
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        var fields: [NSTextField] = []
        for (i, label) in labels.enumerated() {
            let y = CGFloat(90 - i * 30)
            let l = NSTextField(labelWithString: label)
            l.frame = NSRect(x: 0, y: y + 2, width: 200, height: 20)
            let f = NSTextField(string: String(Int(values[i])))
            f.frame = NSRect(x: 210, y: y, width: 80, height: 24)
            box.addSubview(l); box.addSubview(f); fields.append(f)
        }
        alert.accessoryView = box
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var s = p
        s.enabled = true
        s.focusMinutes = Double(fields[0].stringValue) ?? p.focusMinutes
        s.shortBreakMinutes = Double(fields[1].stringValue) ?? p.shortBreakMinutes
        s.longBreakMinutes = Double(fields[2].stringValue) ?? p.longBreakMinutes
        s.roundsBeforeLongBreak = Int(fields[3].stringValue) ?? p.roundsBeforeLongBreak
        host.showReply(focus.setPomodoro(s))
    }

    /// The notch bar is for laptop-only moments: it steps aside while the phone is connected or an
    /// external monitor is in use (he's visible there instead).
    private func updateNotchPresence() {
        let present = settings.notchMode && settings.showNotchEyes && server.phoneNames.isEmpty
            && !NotchController.externalDisplayConnected
        notch.setSuppressed(!present)
        overlay.setHome(atTop: present)
    }

    @objc private func typeToBluey() {
        if settings.hidden { toggleHidden() }
        // Without the notch (mode off or eyes off) typing goes to the chat in the Bluey window.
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

    /// On launch, asks for whatever he still needs (so Bluey shows up in those Settings lists),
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

    /// Meetings live in Notes ▸ Meetings; the separate window is only a pop-out from there.
    @objc func openMeetings() {
        guard #available(macOS 15, *), meetings != nil else { return }
        workspaceWindow.model.pendingShowMeetings = true
        workspaceWindow.show(tab: .notes)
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
        focus.pause("Stopped with ⌃⌥S")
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
        alert.messageText = "His Personality"
        alert.informativeText = "Describe who he is and how he talks. How he looks at and points at your screen stays built in."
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
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Reset to Default")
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
        alert.messageText = "OpenAI API Key"
        alert.informativeText = "Saved privately on this Mac (not in the project files). The phone only ever gets short-lived keys."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = Keychain.get(.openai) == nil ? "sk-…" : "Key saved. Paste a new one to replace it."
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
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
        let where_ = phones.isEmpty ? (settings.notchMode ? "Bluey ist in der Notch" : "Wartet auf das iPhone …")
                                    : "iPhone verbunden: \(phones.joined(separator: ", "))"
        let status = NSMenuItem(title: settings.hidden ? "Bluey ist ausgeblendet" : where_, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Bluey öffnen…", action: #selector(openWorkspace), keyEquivalent: "o")
        open.keyEquivalentModifierMask = [.control, .option]
        open.target = self
        menu.addItem(open)
        menu.addItem(item("Bluey-Steuerung öffnen …", #selector(openControlWindow)))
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
        menu.addItem(shortcutItem("Bluey schreiben …", #selector(typeToBluey), .typeToBluey))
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
        menu.addItem(item("Notizen- & Nachrichten-Ordner öffnen", #selector(openNotes)))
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
        menu.addItem(shortcutItem(settings.hidden ? "Bluey einblenden" : "Bluey ausblenden", #selector(toggleHidden), .hide))
        menu.addItem(shortcutItem("Aktionen stoppen", #selector(stopActions), .stop))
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
        menu.addItem(submenu("Avatar testen", testMenu))
        menu.addItem(.separator())
        let prefs = NSMenuItem(title: "Einstellungen …", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        menu.addItem(NSMenuItem(title: "Bluey beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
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
        model.computerControlChanged = { [weak self] in self?.restartIfAwake() }  // his tools change with it
        model.activityRunning = { [weak self] in self?.bridge.activityRunning ?? false }
        model.startActivityWatch = {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/ActivityWatch.app"), configuration: NSWorkspace.OpenConfiguration())
        }
        model.servicesChanged = { [weak self] in
            self?.workspace.refreshModels()
            self?.restartIfAwake()
        }
        model.openWebApp = { [weak self] in self?.openWebApp() }
        model.macTools = macTools
        model.openNotesFolder = { [weak self] in self?.openNotes() }
        if #available(macOS 15, *) {
            model.meetingRecordVideo = ({ [weak self] in self?.meetings?.recordVideo ?? true },
                                        { [weak self] in self?.meetings?.recordVideo = $0 })
            model.meetingAutoScreenshots = ({ [weak self] in self?.meetings?.autoScreenshots ?? true },
                                            { [weak self] in self?.meetings?.autoScreenshots = $0 })
        }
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
    @objc private func syncHuionOffline() { huion.syncOfflinePages(pin: nil) }
    @objc private func toggleHuionBLE() { if huion.bleState.isConnected { huion.disconnectBLE() } else { huion.connectBLE() } }
    @objc private func startHuionBLELivePen() { huion.startBLELivePen() }
    @objc private func toggleStandaloneVideoTimer() {
        standaloneVideoTimerStartedAt = (standaloneVideoTimerStartedAt == nil) ? Date() : nil
        syncRecordingClock()
    }
    @objc private func openHuionArchive() {
        try? FileManager.default.createDirectory(at: HuionArchive.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(HuionArchive.folder)
    }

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
        menu.addItem(item("Notizen mit Stift öffnen…", #selector(openHuionNotesTab)))
        menu.addItem(item(standaloneVideoTimerStartedAt != nil ? "Video-Zeitstempel stoppen" : "Video-Zeitstempel starten",
                          #selector(toggleStandaloneVideoTimer)))
        menu.addItem(item("Offline-Seiten synchronisieren (BLE)", #selector(syncHuionOffline)))
        menu.addItem(item(huion.bleState.isConnected ? "Bluetooth trennen" : "Per Bluetooth verbinden", #selector(toggleHuionBLE)))
        if huion.bleState.isConnected {
            menu.addItem(item("BLE Live-Stift aktivieren", #selector(startHuionBLELivePen)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Huion-Exportordner öffnen", #selector(openHuionArchive)))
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

/// The little blueberry blob with eyes for the menu bar.
enum MenuIcon {
    static func make() -> NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 18), flipped: true) { rect in
            let body = NSBezierPath(ovalIn: NSRect(x: 1, y: 2, width: 20, height: 16))
            NSGradient(colors: Palette.gradient.map { NSColor(hex: $0) })?.draw(in: body, angle: -60)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: 5, y: 6, width: 5.5, height: 5.5)).fill()
            NSBezierPath(ovalIn: NSRect(x: 11.5, y: 6, width: 5.5, height: 5.5)).fill()
            NSColor(hex: Palette.ink).setFill()
            NSBezierPath(ovalIn: NSRect(x: 6.3, y: 6.8, width: 3, height: 3)).fill()
            NSBezierPath(ovalIn: NSRect(x: 12.8, y: 6.8, width: 3, height: 3)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
