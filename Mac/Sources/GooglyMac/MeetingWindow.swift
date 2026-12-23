import AppKit
import AVFoundation
import Charts
import CoreGraphics
import ImageIO
import GooglyShared
import SwiftUI

@available(macOS 15, *)
@MainActor
final class MeetingWindow: ObservableObject {
    typealias DrawingEvent = MeetingDrawingEvent
    typealias Session = MeetingSession

    struct ToastMessage: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var isError: Bool = false
        var openT3ProjectPath: String?
    }

    struct T3SendDraft: Identifiable {
        let id = UUID()
        var title: String
        var prompt: String
        var projectPath: String
        var worktreeBase: String = ""
        var linkedTaskID: UUID?
        var sourceQuote: String?
    }

    enum CenterTab: String, CaseIterable, Identifiable {
        case transcript = "Transkript"
        case notes = "Notizen"
        case files = "Ordner & Dateien"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .transcript: return "waveform.and.mic"
            case .notes: return "note.text"
            case .files: return "folder"
            }
        }
        var shortcutHint: String {
            switch self {
            case .transcript: return "⌘1"
            case .notes: return "⌘2"
            case .files: return "⌘3"
            }
        }
    }

    enum RailTab: String, CaseIterable, Identifiable {
        case tasks = "Aufgaben"
        case assistant = "Keramik fragen"
        var id: String { rawValue }
        var icon: String { self == .tasks ? "checklist" : "sparkles" }
    }

    private enum DefaultsKey {
        static let recordVideo = "bluey.meeting.recordVideo"
        static let autoScreenshots = "bluey.meeting.autoScreenshots"
    }

    /// Fires whenever recording starts `(true, startedAt)` or stops `(false, nil)`.
    var onRecordingStateChanged: ((Bool, Date?) -> Void)?
    var onOpenNote: ((UUID) -> Void)?
    var onNewInkNote: (() -> Void)?
    var onOpenScreenAnnotator: (() -> Void)?
    /// Opens Settings ▸ Meetings & Transkription.
    var onOpenSettings: (() -> Void)?

    @Published private(set) var session: Session?
    @Published private(set) var archive: [Session] = []
    @Published private(set) var now = Date()
    @Published private(set) var status = ""
    @Published private(set) var error: String?
    @Published private(set) var visualWarning: String?
    /// Transcription engine problem while the audio itself is still being saved (shown, never blocking).
    @Published private(set) var engineNotice: String?
    @Published var toast: ToastMessage?
    @Published private(set) var recording = false
    /// Recording keeps running but the meeting is on hold after long silence; new sound asks whether to go on.
    @Published private(set) var silencePaused = false
    private var askingToResume = false
    @Published private(set) var changingCapture = false
    @Published private(set) var transcribing = false
    @Published private(set) var answering = false
    @Published private(set) var takingScreenshot = false
    /// The meeting that is being searched for tasks right now.
    @Published private(set) var searchingTasks: UUID?
    /// Why the last search failed. Shown quietly in the task column, a recording goes on regardless.
    @Published private(set) var taskSearchProblem: String?
    /// The part of the transcript a task's quote points to.
    @Published var revealedClip: String?
    @Published private(set) var sendingToT3 = false
    @Published private(set) var sendingTaskID: UUID?
    @Published private(set) var answer = ""
    @Published private(set) var notesSaveState = ""

    @Published var centerTab: CenterTab = .transcript
    @Published var railTab: RailTab = .tasks
    @Published var showSidebar = true
    @Published var projects: [T3CodeProject] = []
    @Published var selectedProjectPath: String = ""
    @Published var openT3AfterSend: Bool = T3CodeBridge.openAppAfterSend {
        didSet { T3CodeBridge.openAppAfterSend = openT3AfterSend }
    }
    @Published var t3Draft: T3SendDraft?
    @Published var showTimeOverview = false
    @Published var showShortcutsHelp = false

    /// Focus triggers for keyboard shortcuts.
    @Published var focusQuestionToken = 0
    @Published var focusTaskToken = 0
    @Published var focusSearchToken = 0

    /// Optional hooks into Keramik's main workspace (wired by AppDelegate).
    /// Your task list. Tasks from a meeting live there too, so they get sorted and handed over like any other.
    var workspace: WorkspaceModel?
    var onOpenChat: (UUID) -> Void = { _ in }
    var addWorkspaceNote: ((String, String) -> Void)?

    @Published var recordVideo: Bool {
        didSet { UserDefaults.standard.set(recordVideo, forKey: DefaultsKey.recordVideo) }
    }
    @Published var autoScreenshots: Bool {
        didSet { UserDefaults.standard.set(autoScreenshots, forKey: DefaultsKey.autoScreenshots) }
    }
    @Published var selectedTarget: MeetingAudio.CaptureTarget = .display
    @Published private(set) var availableTargets: [MeetingAudio.CaptureTarget] = [.display]

    var busy: Bool { recording || changingCapture || transcribing || answering || sendingToT3 }
    var isTrackingTime: Bool { recording || session?.isTimerRunning == true }

    var activeTimerBadgeText: String? {
        guard let session, recording || session.isTimerRunning else { return nil }
        return MeetingDurationFormatter.stopwatch(session.trackedDuration(at: now))
    }

    var allTimeSummaries: [MeetingTimeSummaryEntry] {
        var list: [MeetingTimeSummaryEntry] = []
        var seen = Set<UUID>()
        if let session {
            list.append(session.timeSummary(at: now))
            seen.insert(session.id)
        }
        for item in archive where !seen.contains(item.id) {
            list.append(item.timeSummary(at: now))
        }
        return list.sorted { $0.started > $1.started }
    }

    var timeStats: MeetingTimeStats {
        MeetingTimeStats.compute(from: allTimeSummaries, now: now)
    }

    var selectedProject: T3CodeProject? {
        projects.first { $0.path == selectedProjectPath } ?? projects.first
    }

    private var window: NSWindow?
    private var recorder: MeetingAudio?
    private var captureTimer: Task<Void, Never>?
    private var clockTimer: Timer?
    private var collecting: Task<Void, Never>?
    private var transcription: Task<Void, Never>?
    private var notesSaveTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    private var failedClips = Set<String>()
    private var freshlyTranscribed = Set<UUID>()
    private var lastTaskSearch = Date.distantPast
    var transcribe: (URL) async throws -> String = { try await MeetingNotes.plain(fileURL: $0).map(\.text).joined(separator: " ") }
    /// Question and transcript go to the chosen AI; tests answer themselves.
    var askAboutMeeting: (String, String) async throws -> String = { try await MeetingTaskSearch.ask($0, about: $1) }
    private var lastSpeechDetected = Date()
    private var hasSyncedLibraryOnce = false
    private struct ArchiveStamp: Equatable { var modified: Date?; var size: Int? }
    private var archiveCache: [String: (stamp: ArchiveStamp, session: Session)] = [:]
    private var orphanChecked = Set<UUID>()
    private var hasLoadedArchive = false

    init() {
        let defaults = UserDefaults.standard
        recordVideo = defaults.object(forKey: DefaultsKey.recordVideo) as? Bool ?? true
        autoScreenshots = defaults.object(forKey: DefaultsKey.autoScreenshots) as? Bool ?? true
        MeetingNotes.ensureLibraryFolders()
        refreshProjects()
        reloadArchive(syncExports: false)
    }

    func show(openT3Composer: Bool = false) {
        if window == nil {
            let controller = NSHostingController(rootView: MeetingView(model: self))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1140, height: 740),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Keramik · Meetings"
            WorkspaceWindow.integrateTitleBar(window)
            window.minSize = NSSize(width: 860, height: 580)
            window.contentViewController = controller
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("BlueyMeetings")
            if !window.setFrameUsingName("BlueyMeetings") { window.center() }
            self.window = window
        }
        ensureEditMenu()
        prepareForDisplay()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if openT3Composer {
            railTab = .tasks
            self.openT3Composer()
        }
    }

    /// Everything the meeting UI needs fresh when it appears, in its own window or inside Notes.
    func prepareForDisplay() {
        refreshProjects()
        reloadArchive(syncExports: !hasSyncedLibraryOnce)
        hasSyncedLibraryOnce = true
        if session == nil, let latest = archive.first {
            session = latest
            syncSelectedProjectFromSession()
        }
        Task { await refreshTargets() }
        startClockIfNeeded()
    }

    /// True while the meetings section is on screen in the workspace window.
    var embeddedVisible = false

    /// The meetings section of the workspace window: its list goes into the sidebar, the open meeting beside it.
    /// `search` comes from the sidebar's search field.
    func embeddedView(_ part: WorkspaceModel.MeetingsPart, search: String) -> AnyView {
        AnyView(MeetingView(model: self, embed: MeetingEmbed(part: part, search: search, popOut: { [weak self] in self?.show() })))
    }

    func refreshTargets(preferWindowID: CGWindowID? = nil) async {
        let targets = await MeetingAudio.availableTargets()
        availableTargets = targets
        if let preferWindowID,
           let matched = targets.first(where: { $0.windowID == preferWindowID }) {
            selectedTarget = matched
        } else {
            selectedTarget = targets.first { $0.id == selectedTarget.id } ?? .display
        }
    }

    /// Ensures Copy/Paste/Undo/Select All work even when the main workspace window isn't open.
    private func ensureEditMenu() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let app = NSMenu()
        app.addItem(withTitle: "Keramik ausblenden", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Keramik beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = app
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Bearbeiten")
        edit.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        let windowItem = NSMenuItem(); main.addItem(windowItem)
        let windowMenu = NSMenu(title: "Fenster")
        windowMenu.addItem(withTitle: "Schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        NSApp.mainMenu = main
    }

    private func startClockIfNeeded() {
        guard clockTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isTrackingTime || self.window?.isVisible == true || self.embeddedVisible {
                    self.now = Date()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    func refreshProjects() {
        projects = T3CodeBridge.discoverProjects()
        if selectedProjectPath.isEmpty || !projects.contains(where: { $0.path == selectedProjectPath }) {
            selectedProjectPath = session?.t3ProjectPath ?? T3CodeBridge.lastProjectPath ?? projects.first?.path ?? ""
        }
    }

    func selectProject(_ path: String) {
        selectedProjectPath = path
        T3CodeBridge.rememberProject(path)
        if session != nil {
            session?.t3ProjectPath = path
            save()
        }
        refreshProjects()
    }

    func pickCustomProject() {
        guard let project = T3CodeBridge.pickProjectFolder() else { return }
        selectProject(project.path)
        showToast("T3-Projekt gewählt: \(project.name)")
    }

    private func syncSelectedProjectFromSession() {
        if let saved = session?.t3ProjectPath, !saved.isEmpty {
            if !projects.contains(where: { $0.path == saved }) {
                T3CodeBridge.rememberProject(saved)
                refreshProjects()
            }
            selectedProjectPath = saved
        }
    }

    // MARK: Session lifecycle & time tracking

    func select(_ target: Session?) {
        guard !busy else {
            showToast(recording ? "Stoppe zuerst die laufende Aufnahme." : "Warte, bis der laufende Vorgang abgeschlossen ist.", isError: true)
            return
        }
        flushPendingNoteSave()
        if let current = session, current.isTimerRunning, current.id != target?.id {
            session?.pauseTimer()
            save()
        }
        session = target
        todosChanged()
        syncSelectedProjectFromSession()
        failedClips.removeAll()
        error = nil
        taskSearchProblem = nil
        visualWarning = nil
        engineNotice = nil
        status = ""
        notesSaveState = ""
        // Read-only: opening a meeting never uploads its untranscribed audio to whatever provider is configured
        // now. Pending chunks wait for the explicit "Transkribieren" action (retry()).
    }

    func toggleRecording() async {
        if recording {
            await stop()
        } else {
            await start()
        }
    }

    /// Starts a new meeting with time tracking + notes without audio capture.
    func startNewTimedMeeting(title: String = "") {
        guard !busy else { return }
        flushPendingNoteSave()
        if session?.isTimerRunning == true {
            session?.pauseTimer()
            save()
        }
        let start = Date()
        var created = Session(
            title: title,
            started: start,
            trackedIntervals: [MeetingTimeInterval(start: start, end: nil)],
            t3ProjectPath: selectedProjectPath.isEmpty ? nil : selectedProjectPath
        )
        created.startTimer(at: start)
        session = created
        centerTab = .notes
        error = nil
        status = ""
        startClockIfNeeded()
        save()
        reloadArchive(syncExports: false)
        showToast("Zeiterfassung gestartet")
    }

    func toggleTimer() {
        guard !changingCapture else { return }
        if recording {
            Task { await stop() }
            return
        }
        if session == nil {
            startNewTimedMeeting()
            return
        }
        let timestamp = Date()
        session?.toggleTimer(at: timestamp)
        now = timestamp
        startClockIfNeeded()
        save()
        reloadArchive(syncExports: false)
        showToast(session?.isTimerRunning == true ? "Timer läuft weiter" : "Timer pausiert")
    }

    func finishTimer() {
        guard !recording, !changingCapture, session != nil else { return }
        let timestamp = Date()
        session?.finishTimer(at: timestamp)
        now = timestamp
        save()
        reloadArchive(syncExports: false)
        showToast("Meeting beendet · \(MeetingDurationFormatter.human(session?.trackedDuration(at: timestamp) ?? 0))")
    }

    func start(preferredWindowID: CGWindowID? = nil) async {
        guard !busy else { return }
        // The raw audio is always recorded; an engine that isn't ready only delays the transcript.
        engineNotice = TranscriptionService.readinessError().map {
            "\($0) Das Audio wird trotzdem vollständig gesichert und kann später transkribiert werden."
        }
        TranscriptionService.onNotice = { [weak self] notice in self?.engineNotice = notice }
        flushPendingNoteSave()
        changingCapture = true
        error = nil
        visualWarning = nil
        status = "Aufnahme wird gestartet …"
        if let preferredWindowID {
            await refreshTargets(preferWindowID: preferredWindowID)
        }
        let start = Date()
        let newSession = Session(
            started: start,
            trackedIntervals: [MeetingTimeInterval(start: start, end: nil)],
            t3ProjectPath: selectedProjectPath.isEmpty ? nil : selectedProjectPath
        )
        let visual = MeetingAudio.VisualConfig(
            recordVideo: recordVideo,
            autoScreenshots: autoScreenshots,
            target: selectedTarget
        )
        let recorder = MeetingAudio(
            folder: newSession.audioFolder,
            sessionFolder: newSession.folder,
            visual: visual,
            onScreenshot: { [weak self] shot in
                Task { @MainActor in
                    guard let self, self.session?.id == newSession.id else { return }
                    self.session?.screenshots.append(shot)
                    self.save()
                }
            },
            onVisualWarning: { [weak self] message in
                Task { @MainActor in
                    guard let self, self.session?.id == newSession.id || self.changingCapture else { return }
                    self.visualWarning = message
                }
            },
            onFailure: { [weak self] error in
                Task { @MainActor in
                    guard let self, self.session?.id == newSession.id, self.recording else { return }
                    await self.stop(failure: error.localizedDescription)
                }
            }
        )
        do {
            try await recorder.start()
            if session?.isTimerRunning == true {
                session?.pauseTimer(at: start)
                save()
            }
            var activeSession = newSession
            activeSession.captureTargetName = visual.enabled ? (recorder.resolvedTargetName ?? visual.target.displayName) : nil
            session = activeSession
            centerTab = .transcript
            failedClips.removeAll()
            lastSpeechDetected = Date()
            lastTaskSearch = Date()
            taskSearchProblem = nil
            silencePaused = false
            askingToResume = false
            self.recorder = recorder
            recording = true
            onRecordingStateChanged?(true, activeSession.started)
            status = ""
            now = start
            startClockIfNeeded()
            save()
            reloadArchive(syncExports: false)
            captureTimer = Task { [weak self] in
                while !Task.isCancelled {
                    let seconds = Settings.shared.meetingChunkSeconds
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                    await self?.collect()
                }
            }
        } catch {
            _ = try? await recorder.stop()
            _ = await recorder.flush(stopping: true)
            self.error = "Aufnahme konnte nicht starten. \(error.localizedDescription)"
            status = ""
        }
        changingCapture = false
    }

    func takeScreenshot() async {
        guard recording, let recorder, let sessionID = session?.id, !takingScreenshot else { return }
        takingScreenshot = true
        defer { takingScreenshot = false }
        let shot = await recorder.captureManualScreenshot()
        guard session?.id == sessionID else { return }
        if let shot {
            session?.screenshots.append(shot)
            save()
            showToast("Screenshot gespeichert")
        } else {
            visualWarning = "Screenshot konnte nicht erstellt werden."
        }
    }

    func stop(failure: String? = nil) async {
        guard recording, let recorder else { return }
        recording = false
        silencePaused = false
        askingToResume = false
        onRecordingStateChanged?(false, nil)
        changingCapture = true
        captureTimer?.cancel()
        captureTimer = nil
        if let failure { error = failure }
        status = "Aufnahme wird gespeichert …"
        do {
            if let videoFilename = try await recorder.stop() {
                session?.videoFilename = videoFilename
            }
        } catch {
            if self.error == nil { self.error = error.localizedDescription }
        }
        await collecting?.value
        await addClips(from: recorder, stopping: true)
        self.recorder = nil
        if session?.clips.contains(where: { $0.source == .system }) != true ||
            session?.clips.contains(where: { $0.source == .microphone }) != true {
            if error == nil {
                error = "Mindestens eine Tonquelle lieferte kein Audio. Prüfe Call-Ausgabe, Mikrofon und macOS-Berechtigungen."
            }
        }
        let finished = Date()
        session?.finishTimer(at: finished)
        now = finished
        save()
        status = ""
        changingCapture = false
        reloadArchive(syncExports: false)
        searchNewTasks()
    }

    private func collect() async {
        guard recording, let recorder else { return }
        if let collecting { await collecting.value; return }
        let task = Task { await addClips(from: recorder) }
        collecting = task
        await task.value
        collecting = nil
    }

    private func addClips(from recorder: MeetingAudio, stopping: Bool = false) async {
        let result = await recorder.flush(stopping: stopping)
        if !result.errors.isEmpty { error = result.errors.joined(separator: "\n") }
        var clips = result.clips
        if silencePaused && !stopping && !askingToResume {
            // On hold: drop silent chunks locally and wake up as soon as one carries sound.
            let folder = session?.audioFolder
            clips = clips.filter { clip in
                guard let folder else { return true }
                let url = folder.appendingPathComponent(clip.filename)
                guard let levels = AudioSilenceDetector.analyze(fileURL: url), levels.isSilent else { return true }
                try? FileManager.default.removeItem(at: url)
                return false
            }
            if !clips.isEmpty {
                askingToResume = true
                Task { await self.askToResumeAfterSilence() }
            }
        }
        guard !clips.isEmpty else { return }
        session?.clips.append(contentsOf: clips)
        save()
        beginTranscription()
    }

    private func pauseForSilence(minutes: Int) {
        guard recording, !silencePaused else { return }
        silencePaused = true
        session?.pauseTimer()
        save()
        showToast("Pause nach \(minutes) Min. Stille. Ich frage, sobald wieder jemand spricht.")
    }

    func resumeAfterSilence() {
        guard recording, silencePaused else { return }
        silencePaused = false
        askingToResume = false
        lastSpeechDetected = Date()
        session?.startTimer()
        save()
        showToast("Aufnahme läuft weiter")
        beginTranscription()
    }

    private func askToResumeAfterSilence() async {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Es wird wieder gesprochen"
        alert.informativeText = "Die Aufnahme war wegen Stille pausiert. Soll sie weitergehen?"
        alert.addButton(withTitle: "Weiter aufnehmen")
        alert.addButton(withTitle: "Aufnahme beenden")
        let answer = alert.runModal()
        guard recording, silencePaused else { return }
        if answer == .alertFirstButtonReturn {
            resumeAfterSilence()
        } else {
            await stop()
        }
    }

    func retry() async {
        guard !transcribing else { return }
        error = nil
        failedClips.removeAll()
        beginTranscription()
        await transcription?.value
    }

    private func beginTranscription() {
        // While on hold nothing is transcribed; the clips wait until the user decides to go on.
        guard !transcribing, !silencePaused, let session,
              session.clips.contains(where: { $0.transcript == nil && !failedClips.contains($0.id) }) else { return }
        transcribing = true
        transcription = Task {
            while let clip = self.session?.clips.first(where: { $0.transcript == nil && !failedClips.contains($0.id) }) {
                do {
                    let url = session.audioFolder.appendingPathComponent(clip.filename)
                    let text = try await transcribe(url).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { self.lastSpeechDetected = Date() }
                    if let index = self.session?.clips.firstIndex(where: { $0.id == clip.id }) {
                        self.session?.clips[index].transcript = text
                        freshlyTranscribed.insert(session.id)
                        save()
                    }
                } catch {
                    // A failed chunk says nothing about silence: never let it count towards the auto-stop.
                    self.lastSpeechDetected = Date()
                    failedClips.insert(clip.id)
                    self.error = "Ein Audioabschnitt konnte nicht transkribiert werden. \(error.localizedDescription)"
                }
            }
            transcription = nil
            transcribing = false
            reloadArchive(syncExports: false)
            searchNewTasks()
            let silentLimitMin = Settings.shared.meetingAutoStopSilentMinutes
            if self.recording, silentLimitMin > 0,
               Date().timeIntervalSince(self.lastSpeechDetected) >= Double(silentLimitMin * 60) {
                self.pauseForSilence(minutes: silentLimitMin)
            }
        }
    }

    // MARK: Notes & metadata editing

    func updateTitle(_ newTitle: String) {
        guard session != nil, session?.title != newTitle else { return }
        session?.title = newTitle
        scheduleNoteSave()
    }

    func updateManualNotes(_ text: String) {
        guard session != nil, session?.manualNotes != text else { return }
        session?.manualNotes = text
        notesSaveState = "Bearbeitet …"
        scheduleNoteSave()
    }

    func insertTimestampIntoNotes() {
        if session == nil { startNewTimedMeeting() }
        guard var current = session else { return }
        let clock = Date().formatted(date: .omitted, time: .shortened)
        let elapsed = MeetingDurationFormatter.stopwatch(current.trackedDuration(at: Date()))
        let prefix = current.manualNotes.isEmpty || current.manualNotes.hasSuffix("\n") ? "" : "\n"
        current.manualNotes += "\(prefix)[\(clock) · \(elapsed)] "
        session = current
        scheduleNoteSave()
    }

    private func scheduleNoteSave() {
        notesSaveTask?.cancel()
        notesSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.save()
            self?.notesSaveState = "Gespeichert"
            self?.reloadArchive(syncExports: false)
        }
    }

    private func flushPendingNoteSave() {
        guard notesSaveTask != nil else { return }
        notesSaveTask?.cancel()
        notesSaveTask = nil
        save()
    }

    // MARK: Tasks & AI extraction

    @discardableResult
    func addTask(title: String, details: String = "", sourceQuote: String? = nil) -> MeetingTask? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if session == nil { startNewTimedMeeting() }
        let task = MeetingTask(title: trimmed, details: details.trimmingCharacters(in: .whitespacesAndNewlines), sourceQuote: sourceQuote)
        session?.tasks.insert(task, at: 0)
        handOver(task.id)
        save()
        reloadArchive(syncExports: false)
        return task
    }

    func toggleTask(_ id: UUID) {
        guard let idx = session?.tasks.firstIndex(where: { $0.id == id }) else { return }
        session?.tasks[idx].done.toggle()
        if let task = session?.tasks[idx], let todo = workspace?.todo(task.todoID), todo.done != task.done { workspace?.toggle(todo) }
        save()
        reloadArchive(syncExports: false)
    }

    func deleteTask(_ id: UUID) {
        // What somebody is already working on stays in the task list, so its result isn't lost.
        if let todo = workspace?.todo(session?.tasks.first(where: { $0.id == id })?.todoID), todo.route?.isActive != true { workspace?.delete(todo) }
        session?.tasks.removeAll { $0.id == id }
        save()
        reloadArchive(syncExports: false)
    }

    /// Puts a task from the open meeting into your task list, once.
    func handOver(_ id: UUID) {
        guard let session, let workspace, let index = session.tasks.firstIndex(where: { $0.id == id }) else { return }
        let task = session.tasks[index]
        guard task.todoID == nil, !task.done else { return }
        let details = [
            task.details.isEmpty ? nil : task.details,
            "Aus dem Meeting „\(session.displayTitle)“ vom \(session.started.formatted(.dateTime.day().month().year().locale(Locale(identifier: "de_DE")))).",
            task.sourceQuote.map { "Gesagt wurde: „\($0)“" },
            session.t3ProjectPath.map { "Projekt des Meetings: \(URL(fileURLWithPath: $0).lastPathComponent)" },
            "Notizen und Transkript auf dem Mac: \(session.folder.path)",
        ].compactMap { $0 }.joined(separator: "\n")
        self.session?.tasks[index].todoID = workspace.addTodo(task.title, notes: details)
    }

    func addToTasks(_ id: UUID) {
        handOver(id)
        save()
        reloadArchive(syncExports: false)
    }

    /// Ticked off in the task list means ticked off here.
    func todosChanged() {
        guard let session, let workspace else { return }
        var changed = false
        for (index, task) in session.tasks.enumerated() {
            guard let todo = workspace.todo(task.todoID), todo.done != task.done else { continue }
            self.session?.tasks[index].done = todo.done
            changed = true
        }
        if changed { save() }
    }

    func saveNotesToKeramikWorkspace() {
        guard let session else { return }
        guard let addWorkspaceNote else {
            showToast("Keramik-Workspace nicht verfügbar.", isError: true)
            return
        }
        var parts: [String] = []
        let duration = MeetingDurationFormatter.human(session.trackedDuration(at: now))
        parts.append("Datum: \(session.started.formatted(date: .abbreviated, time: .shortened)) · Dauer: \(duration)")
        if !session.manualNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("## Notizen\n\(session.manualNotes)")
        }
        if !session.tasks.isEmpty {
            let taskLines = session.tasks.map { "- [\($0.done ? "x" : " ")] \($0.title)" }.joined(separator: "\n")
            parts.append("## Aufgaben\n\(taskLines)")
        }
        if !session.messages.isEmpty {
            let qa = session.messages.map { "\($0.role == .user ? "Du" : "Keramik"): \($0.text)" }.joined(separator: "\n\n")
            parts.append("## Rückfragen\n\(qa)")
        }
        addWorkspaceNote(session.displayTitle, parts.joined(separator: "\n\n"))
        showToast("In Keramik-Notizen gespeichert")
    }

    /// Yes or no to a suggested task.
    func answerSuggestion(_ id: UUID, isTask: Bool) {
        session?.answerSuggestion(id, isTask: isTask)
        if isTask { handOver(id) }
        save()
        reloadArchive(syncExports: false)
    }

    func acceptRejected(_ id: UUID) {
        session?.acceptRejected(id)
        handOver(id)
        save()
        reloadArchive(syncExports: false)
    }

    /// The button: goes through the whole open meeting again, notes included.
    func searchAllTasks() async {
        guard searchingTasks == nil, let session else { return }
        guard !session.transcriptClips.isEmpty || !session.manualNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("Noch kein Transkript und keine Notizen zum Durchsuchen.", isError: true)
            return
        }
        if await searchTasks(in: session, clips: session.transcriptClips, notes: true) == 0 {
            showToast("Keine neuen Aufgaben gefunden.")
        }
    }

    /// By itself: searches what was said since the last time. Only meetings that were transcribed just now take part;
    /// opening an old one never sends its text anywhere.
    private func searchNewTasks() {
        guard Settings.shared.meetingTaskSuggestions, searchingTasks == nil else { return }
        for id in freshlyTranscribed {
            guard let meeting = session?.id == id ? session : archive.first(where: { $0.id == id }) else {
                freshlyTranscribed.remove(id)
                continue
            }
            let live = session?.id == id && (recording || changingCapture || transcribing)
            if !live { freshlyTranscribed.remove(id) }
            let clips = meeting.unsearchedClips
            guard MeetingTaskSearch.isDue(newCharacters: clips.reduce(0) { $0 + ($1.transcript?.count ?? 0) },
                                          sinceLast: Date().timeIntervalSince(lastTaskSearch), live: live) else { continue }
            Task {
                guard let count = await searchTasks(in: meeting, clips: clips), count > 0, !live, session?.id == id else { return }
                showToast(count == 1 ? "Eine mögliche Aufgabe gefunden" : "\(count) mögliche Aufgaben gefunden")
            }
            return
        }
    }

    /// Returns how many new suggestions there are, nil if the search failed.
    private func searchTasks(in meeting: Session, clips: [MeetingAudio.Clip], notes: Bool = false) async -> Int? {
        guard searchingTasks == nil else { return nil }
        searchingTasks = meeting.id
        lastTaskSearch = Date()
        taskSearchProblem = nil
        defer {
            searchingTasks = nil
            searchNewTasks()
        }
        do {
            let answer = try await askAboutMeeting(MeetingTaskSearch.question(for: meeting),
                                                   MeetingTaskSearch.excerpt(of: meeting, clips: clips, notes: notes))
            let found = MeetingTaskParser.parse(answer)
            var added = 0
            change(meeting.id) {
                added = $0.suggest(found)
                $0.searchedClips.formUnion(clips.map(\.id))
            }
            return added
        } catch {
            // The recording goes on; the next search covers the same text again.
            taskSearchProblem = error.localizedDescription
            return nil
        }
    }

    /// Changes a meeting that may not be the open one any more.
    private func change(_ id: UUID, _ edit: (inout Session) -> Void) {
        if var open = session, open.id == id {
            edit(&open)
            session = open
            save()
        } else if var stored = archive.first(where: { $0.id == id }) {
            edit(&stored)
            try? JSONEncoder().encode(stored).write(to: stored.folder.appendingPathComponent("mac-call.json"), options: .atomic)
        }
        reloadArchive(syncExports: false)
    }

    // MARK: Sending to T3 Code

    func openT3Composer(for task: MeetingTask? = nil, titleOverride: String? = nil, excerpt: String? = nil) {
        refreshProjects()
        let savedPath = session?.t3ProjectPath
        let projectPath = (savedPath.flatMap { path in projects.contains(where: { $0.path == path }) ? path : nil })
            ?? selectedProject?.path
            ?? projects.first?.path
            ?? ""
        let meetingTitle = session?.displayTitle ?? "Meeting"
        let meetingDate = session?.started ?? Date()
        let durationText = MeetingDurationFormatter.human(session?.trackedDuration(at: now) ?? 0)
        let notesPath = session?.folder.appendingPathComponent("notes.md").path
        let transcriptPath = session.flatMap { s -> String? in
            let url = s.folder.appendingPathComponent("transkript.txt")
            return FileManager.default.fileExists(atPath: url.path) ? url.path : nil
        }

        let title: String
        let prompt: String
        if let task {
            title = task.title
            prompt = T3CodeBridge.buildPrompt(
                taskTitle: task.title,
                taskDetails: task.details,
                meetingTitle: meetingTitle,
                meetingDate: meetingDate,
                durationText: durationText,
                notesFilePath: notesPath,
                transcriptFilePath: transcriptPath,
                excerpt: task.sourceQuote ?? excerpt
            )
        } else if let excerpt, !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let fallbackTitle = titleOverride ?? String(excerpt.split(whereSeparator: \.isNewline).first ?? "Aufgabe aus Meeting").prefix(72).description
            title = fallbackTitle
            prompt = T3CodeBridge.buildPrompt(
                taskTitle: fallbackTitle,
                meetingTitle: meetingTitle,
                meetingDate: meetingDate,
                durationText: durationText,
                notesFilePath: notesPath,
                transcriptFilePath: transcriptPath,
                excerpt: excerpt
            )
        } else {
            let defaultTitle = titleOverride ?? "Aufgabe aus \(meetingTitle)"
            let openTasks = (session?.tasks ?? []).filter { !$0.done }.map { "- \($0.title)" }.joined(separator: "\n")
            let combinedDetails = [
                session?.manualNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? session?.manualNotes : nil,
                openTasks.isEmpty ? nil : "Offene Aufgaben:\n\(openTasks)",
            ].compactMap { $0 }.joined(separator: "\n\n")
            title = defaultTitle
            prompt = T3CodeBridge.buildPrompt(
                taskTitle: defaultTitle,
                taskDetails: combinedDetails,
                meetingTitle: meetingTitle,
                meetingDate: meetingDate,
                durationText: durationText,
                notesFilePath: notesPath,
                transcriptFilePath: transcriptPath,
                excerpt: session?.transcript.isEmpty == false ? String(session!.transcript.suffix(1800)) : nil
            )
        }

        t3Draft = T3SendDraft(
            title: title,
            prompt: prompt,
            projectPath: projectPath,
            linkedTaskID: task?.id,
            sourceQuote: task?.sourceQuote ?? excerpt
        )
    }

    func sendTaskDirectlyToT3(_ task: MeetingTask) async {
        refreshProjects()
        let projectPath = session?.t3ProjectPath ?? selectedProject?.path ?? ""
        guard !projectPath.isEmpty else {
            openT3Composer(for: task)
            return
        }
        guard let session else { return }
        sendingTaskID = task.id
        sendingToT3 = true
        error = nil
        defer {
            sendingTaskID = nil
            sendingToT3 = false
        }

        let durationText = MeetingDurationFormatter.human(session.trackedDuration(at: now))
        let notesPath = session.folder.appendingPathComponent("notes.md").path
        let transcriptURL = session.folder.appendingPathComponent("transkript.txt")
        let transcriptPath = FileManager.default.fileExists(atPath: transcriptURL.path) ? transcriptURL.path : nil
        let prompt = T3CodeBridge.buildPrompt(
            taskTitle: task.title,
            taskDetails: task.details,
            meetingTitle: session.displayTitle,
            meetingDate: session.started,
            durationText: durationText,
            notesFilePath: notesPath,
            transcriptFilePath: transcriptPath,
            excerpt: task.sourceQuote
        )

        do {
            let result = try await T3CodeBridge.sendTask(
                title: task.title,
                prompt: prompt,
                projectPath: projectPath,
                openApp: openT3AfterSend
            )
            markTaskSent(taskID: task.id, result: result)
            showToast("An T3 Code (\(result.projectName)) gesendet", openT3ProjectPath: result.projectPath)
        } catch {
            self.error = error.localizedDescription
            showToast("Konnte nicht an T3 Code senden", isError: true)
        }
    }

    func sendDraftToT3(_ draft: T3SendDraft) async -> Bool {
        sendingToT3 = true
        error = nil
        defer { sendingToT3 = false }
        do {
            let result = try await T3CodeBridge.sendTask(
                title: draft.title,
                prompt: draft.prompt,
                projectPath: draft.projectPath,
                worktreeBase: draft.worktreeBase.isEmpty ? nil : draft.worktreeBase,
                openApp: openT3AfterSend
            )
            if session == nil { startNewTimedMeeting(title: draft.title) }
            session?.t3ProjectPath = result.projectPath
            selectedProjectPath = result.projectPath
            if let linkedID = draft.linkedTaskID {
                markTaskSent(taskID: linkedID, result: result)
            } else {
                let task = MeetingTask(
                    title: draft.title.isEmpty ? "T3-Code-Aufgabe" : draft.title,
                    details: "",
                    sourceQuote: draft.sourceQuote,
                    sentToT3At: Date(),
                    t3ThreadID: result.threadID,
                    t3ProjectName: result.projectName,
                    t3ProjectPath: result.projectPath
                )
                session?.tasks.insert(task, at: 0)
                handOver(task.id)
                markTaskSent(taskID: task.id, result: result)
            }
            t3Draft = nil
            showToast("An T3 Code (\(result.projectName)) gesendet", openT3ProjectPath: result.projectPath)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func markTaskSent(taskID: UUID, result: T3CodeSendResult) {
        if let idx = session?.tasks.firstIndex(where: { $0.id == taskID }) {
            session?.tasks[idx].sentToT3At = Date()
            session?.tasks[idx].t3ThreadID = result.threadID
            session?.tasks[idx].t3ProjectName = result.projectName
            session?.tasks[idx].t3ProjectPath = result.projectPath
            session?.t3ProjectPath = result.projectPath
            if var todo = workspace?.todo(session?.tasks[idx].todoID) {
                let project = TaskProject(name: result.projectName, path: result.projectPath)
                var route = todo.route?.place == .t3 && todo.route?.project == project ? todo.route! : todo.route?.changed(to: .t3, project: project) ?? TaskRoute(place: .t3, project: project)
                route.state = .running
                route.threadID = result.threadID
                todo.route = route
                workspace?.update(todo)
            }
            save()
            reloadArchive(syncExports: false)
        }
    }

    func openVideo() {
        if let url = session?.videoURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        }
    }

    func openScreenshot(_ shot: MeetingAudio.Screenshot) {
        guard let session else { return }
        NSWorkspace.shared.open(session.folder.appendingPathComponent(shot.filename))
    }

    /// Context block for Hermes so it can inspect the live meeting transcript and screenshots directly.
    func hermesContextSummary() -> String? {
        if recording, let session {
            let started = session.started.formatted(date: .omitted, time: .shortened)
            let chunkSeconds = Settings.shared.meetingChunkSeconds
            var parts = [
                "Active meeting recording in progress (started \(started)).",
                "Live transcript & notes file (updated every ~\(chunkSeconds)s): \(session.notesURL.path)"
            ]
            if let target = session.captureTargetName {
                parts.append("Captured screen source: \(target).")
            }
            if !session.screenshots.isEmpty {
                let recentShots = session.screenshots.suffix(3).map { session.folder.appendingPathComponent($0.filename).path }
                parts.append("Captured meeting screenshots (\(session.screenshots.count) total, latest): \(recentShots.joined(separator: ", "))")
            }
            let tail = session.transcript.suffix(2200)
            if !tail.isEmpty {
                parts.append("Latest transcript excerpt:\n\(tail)")
            }
            return parts.joined(separator: "\n")
        }
        if let recent = session ?? archive.first {
            return "Meeting notes & transcripts folder: \(AppFolders.shown(MeetingNotes.root))/ (most recent: \(recent.notesURL.path))."
        }
        return "Meeting notes & transcripts folder: \(AppFolders.shown(MeetingNotes.root))/."
    }

    func openDrawingFile(_ filename: String) {
        guard let session else { return }
        let url = session.drawingsFolder.appendingPathComponent(filename)
        NSWorkspace.shared.open(url)
    }

    /// Saves a live Huion / screen drawing with its exact video timecode into the active meeting session.
    func recordDrawing(source: String, noteID: UUID?, drawing: InkDrawing, compositePNG: Data? = nil,
                       offsetSeconds: Double? = nil, ocrText: String? = nil) {
        guard recording, var session = self.session, !drawing.isEmpty else { return }
        let now = Date()
        let offset = max(0, offsetSeconds ?? drawing.videoTimeRange?.start ?? now.timeIntervalSince(session.started))
        try? FileManager.default.createDirectory(at: session.drawingsFolder, withIntermediateDirectories: true)

        // Coalesce rapid updates on the same note (within 15s) so one continuous sentence becomes one clean snapshot.
        let updateIndex: Int?
        if let noteID,
           let idx = session.drawings.lastIndex(where: { $0.noteID == noteID && $0.source == source }),
           now.timeIntervalSince(session.drawings[idx].timestamp) < 15 {
            updateIndex = idx
        } else {
            updateIndex = nil
        }

        let eventID = updateIndex.map { session.drawings[$0].id } ?? UUID()
        let timeStamp = InkDrawing.formatFileTime(offset)
        let slug = source.lowercased().replacingOccurrences(of: "[^a-z0-9]", with: "-", options: .regularExpression)
        let stem = "\(timeStamp)_\(slug)_\(eventID.uuidString.prefix(6).lowercased())"
        let svgName = updateIndex.map { session.drawings[$0].svgFilename } ?? "\(stem).svg"
        let pngName = updateIndex.flatMap { session.drawings[$0].pngFilename } ?? "\(stem).png"

        let svg = drawing.toSVG(width: 960, forceLightPaper: false)
        try? svg.write(to: session.drawingsFolder.appendingPathComponent(svgName), atomically: true, encoding: .utf8)

        let pngBytes = compositePNG ?? InkRenderer.pngData(for: drawing, width: 1400, forceLightPaper: false)
        var savedPNG: String?
        if let pngBytes, (try? pngBytes.write(to: session.drawingsFolder.appendingPathComponent(pngName), options: .atomic)) != nil {
            savedPNG = pngName
        }

        if let idx = updateIndex {
            session.drawings[idx].strokeCount = drawing.strokes.count
            session.drawings[idx].pngFilename = savedPNG
            if let ocrText, !ocrText.isEmpty { session.drawings[idx].ocrText = ocrText }
        } else {
            let event = DrawingEvent(
                id: eventID,
                timestamp: now,
                videoOffsetSeconds: offset,
                source: source,
                noteID: noteID,
                svgFilename: svgName,
                pngFilename: savedPNG,
                strokeCount: drawing.strokes.count,
                ocrText: ocrText
            )
            session.drawings.append(event)
        }
        self.session = session
        save()
    }

    func openInT3Code(projectPath: String? = nil) {
        let path = projectPath ?? selectedProject?.path
        Task { await T3CodeBridge.openInT3Code(projectPath: path) }
    }

    // MARK: Keramik Q&A

    func ask(_ question: String) async -> Bool {
        guard !answering, !changingCapture else { return false }
        if session == nil { startNewTimedMeeting() }
        answering = true
        answer = ""
        error = nil
        railTab = .assistant
        defer { answering = false; answer = "" }

        if recording {
            await collecting?.value
            await collect()
        }
        await transcription?.value

        let fullTranscript = session?.transcript ?? ""
        let manual = session?.manualNotes.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let session, !fullTranscript.isEmpty || !manual.isEmpty else {
            error = "Für die Rückfrage sind noch weder Transkript noch Notizen verfügbar."
            return false
        }

        let message = ChatMessage(role: .user, text: question)
        var contextText = ""
        if !manual.isEmpty { contextText += "Eigene Meeting-Notizen:\n\(manual)\n\n" }
        if !fullTranscript.isEmpty { contextText += "Call-Transkript:\n\(String(fullTranscript.suffix(195_000)))" }

        let attachmentBytes = Data(contextText.utf8)
        let attachment = ChatAttachment(name: "Meeting-Kontext.txt", mime: "text/plain", size: attachmentBytes.count)
        var questionWithContext = message
        questionWithContext.attachments = [attachment]

        do {
            let response = try await ChatEngine.stream(.init(
                messages: session.messages + [questionWithContext],
                model: ChatEngine.defaultModelID,
                webSearch: false,
                context: "Beantworte die Rückfrage auf Grundlage des beigefügten Call-Transkripts und der Meeting-Notizen. "
                    + "Nenne die Zeit aus dem Transkript und zitiere die relevante Stelle. "
                    + "Wenn der Call die Frage offenlässt oder das Transkript lückenhaft ist, sage das. "
                    + "Schlage bei einer offenen Frage einen kurzen Satz vor, den der Nutzer im Call sagen kann.",
                attachmentData: { $0 == attachment.id ? attachmentBytes : nil }
            ), onText: { [weak self] in self?.answer = $0 })
            guard !response.isEmpty else { throw ChatEngine.Failure.message("Keramik hat keine Antwort erhalten.") }
            self.session?.messages += [message, ChatMessage(role: .assistant, text: response)]
            save()
            reloadArchive(syncExports: false)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    // MARK: Folders & files

    func reveal() {
        revealSessionFolder()
    }

    func revealSessionFolder() {
        if let session {
            MeetingNotes.exportSessionFiles(session, now: now)
            NSWorkspace.shared.open(session.folder)
        } else {
            revealRootFolder()
        }
    }

    func revealRootFolder() {
        MeetingNotes.ensureLibraryFolders()
        MeetingNotes.writeTimeLog(allTimeSummaries, now: now)
        NSWorkspace.shared.open(MeetingNotes.root)
    }

    func revealNotesFolder() {
        MeetingNotes.ensureLibraryFolders()
        NSWorkspace.shared.open(MeetingNotes.notesFolder())
    }

    func revealMessagesFolder() {
        MeetingNotes.ensureLibraryFolders()
        NSWorkspace.shared.open(MeetingNotes.messagesFolder())
    }

    func revealTasksFolder() {
        MeetingNotes.ensureLibraryFolders()
        NSWorkspace.shared.open(MeetingNotes.tasksFolder())
    }

    func openTimeLog() {
        MeetingNotes.writeTimeLog(allTimeSummaries, now: now)
        NSWorkspace.shared.open(MeetingNotes.timeLogFile())
    }

    func openFile(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func revealFile(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func deleteSession(_ target: Session) {
        guard !busy || session?.id != target.id else {
            showToast(recording ? "Stoppe zuerst die laufende Aufnahme." : "Warte, bis der laufende Vorgang abgeschlossen ist.", isError: true)
            return
        }
        try? FileManager.default.trashItem(at: target.folder, resultingItemURL: nil)
        let suffix = "(\(target.shortTag)).md"
        for folder in [MeetingNotes.notesFolder(), MeetingNotes.messagesFolder(), MeetingNotes.tasksFolder()] {
            if let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                for file in files where file.lastPathComponent.hasSuffix(suffix) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
        if session?.id == target.id {
            session = archive.first { $0.id != target.id }
        }
        reloadArchive(syncExports: false)
        showToast("Meeting in den Papierkorb gelegt")
    }

    func showToast(_ text: String, isError: Bool = false, openT3ProjectPath: String? = nil) {
        toast = ToastMessage(text: text, isError: isError, openT3ProjectPath: openT3ProjectPath)
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: Persistence
    private func save() {
        guard let session else { return }
        do {
            try FileManager.default.createDirectory(at: session.folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(session).write(to: session.folder.appendingPathComponent("mac-call.json"), options: .atomic)
            var entries: [[String: Any]] = session.clips.compactMap { clip in
                guard let text = clip.transcript, !text.isEmpty else { return nil }
                return ["kind": "transcript", "speaker": clip.source.title, "text": text, "time": clip.started.timeIntervalSince1970]
            }
            entries += session.screenshots.map { shot in
                [
                    "kind": "screenshot",
                    "path": shot.filename,
                    "manual": shot.manual,
                    "text": shot.label ?? (shot.manual ? "Screenshot" : "Folie / Bildschirmänderung"),
                    "time": shot.captured.timeIntervalSince1970
                ]
            }
            entries += session.messages.map {
                ["kind": $0.role == .user ? "asked" : "reply", "text": $0.text, "time": $0.createdAt.timeIntervalSince1970]
            }
            entries += session.drawings.map { d in
                var entry: [String: Any] = [
                    "kind": "drawing",
                    "source": d.source,
                    "videoOffset": d.timecode,
                    "videoOffsetSeconds": d.videoOffsetSeconds,
                    "svg": "drawings/\(d.svgFilename)",
                    "text": (d.ocrText?.isEmpty == false ? d.ocrText! : "\(d.strokeCount) Striche"),
                    "time": d.timestamp.timeIntervalSince1970,
                ]
                if let png = d.pngFilename { entry["png"] = "drawings/\(png)" }
                return entry
            }
            var notes: [String: Any] = [
                "id": session.id.uuidString,
                "title": session.displayTitle,
                "started": session.started.timeIntervalSince1970,
                "durationSeconds": session.trackedDuration(at: now),
                "entries": entries.sorted { ($0["time"] as? Double ?? 0) < ($1["time"] as? Double ?? 0) },
                "transcribing": session.clips.filter { $0.transcript == nil }.count,
            ]
            notes["ended"] = session.ended?.timeIntervalSince1970
            notes["video"] = session.videoFilename
            notes["captureTarget"] = session.captureTargetName
            if let data = try? JSONSerialization.data(withJSONObject: notes, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: session.folder.appendingPathComponent("session.json"), options: .atomic)
            }
            MeetingNotes.exportSessionFiles(session, now: now)
            MeetingNotes.writeTimeLog(allTimeSummaries, now: now)
        } catch {
            self.error = "Das Meeting konnte nicht gespeichert werden. \(error.localizedDescription)"
        }
    }

    /// What the read-only meetings API (and through it the MCP server) sees right now.
    var apiSnapshot: MeetingAPI.Snapshot {
        MeetingAPI.Snapshot(live: session, recording: recording, transcribing: transcribing,
                            error: engineNotice ?? error, archive: archive, now: Date())
    }

    func reloadArchive(syncExports: Bool = false) {
        MeetingNotes.ensureLibraryFolders()
        let folders = (try? FileManager.default.contentsOfDirectory(at: MeetingNotes.root, includingPropertiesForKeys: nil)) ?? []
        let liveID = recording || changingCapture ? session?.id : nil
        var recovered = 0
        var seenFiles = Set<String>()
        let firstLoad = !hasLoadedArchive
        hasLoadedArchive = true
        archive = folders.compactMap { folder in
            guard !MeetingNotes.libraryFolderNames.contains(folder.lastPathComponent) else { return nil }
            let file = folder.appendingPathComponent("mac-call.json")
            // Reloads happen after nearly every action: only decode files that changed since the last one.
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            guard let values else { return nil }
            let stamp = ArchiveStamp(modified: values.contentModificationDate, size: values.fileSize)
            seenFiles.insert(file.path)
            var item: Session
            if let hit = archiveCache[file.path], hit.stamp == stamp {
                item = hit.session
            } else {
                guard let data = try? Data(contentsOf: file),
                      let decoded = try? JSONDecoder().decode(Session.self, from: data) else { return nil }
                item = decoded
                archiveCache[file.path] = (stamp, decoded)
            }
            // A recording that is still running has open audio files that simply aren't flushed yet.
            // Orphans only come from a crash before this launch, so each meeting is checked once.
            if item.id != liveID, !orphanChecked.contains(item.id) {
                orphanChecked.insert(item.id)
                let count = item.recoverOrphanClips()
                // On the first load nothing records yet, so a running timer on a recording is a leftover.
                let snapshot = item
                let closed = firstLoad && item.closeInterruptedTimer(clipEnd: snapshot.audioEnd(of:))
                if count > 0 || closed, let fixed = try? JSONEncoder().encode(item) {
                    try? fixed.write(to: file, options: .atomic)
                    recovered += count
                    archiveCache[file.path] = nil
                }
            }
            return item
        }.sorted { $0.started > $1.started }
        archiveCache = archiveCache.filter { seenFiles.contains($0.key) }
        if recovered > 0 {
            if let current = session, current.id != liveID, let updated = archive.first(where: { $0.id == current.id }) {
                session = updated  // recovered chunks are transcribed only on request ("Transkribieren")
            }
            showToast("\(recovered) Audioabschnitt\(recovered == 1 ? "" : "e") nach einem Abbruch wiederhergestellt.")
        }

        if syncExports {
            let exported = [MeetingNotes.notesFolder(), MeetingNotes.messagesFolder()].flatMap {
                ((try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? []).map(\.lastPathComponent)
            }
            for item in archive {
                let tagSuffix = "(\(item.shortTag)).md"
                if !exported.contains(where: { $0.hasSuffix(tagSuffix) }) {
                    MeetingNotes.exportSessionFiles(item, now: now)
                }
            }
        }
        MeetingNotes.writeTimeLog(allTimeSummaries, now: now)
    }
}

// MARK: - Palette

/// The meeting view uses the workspace palette, so it looks the same inside Notes and as a pop-out.
private enum MeetingStyle {
    static let canvas = Theme.background
    static let sidebar = Theme.panel
    static let surface = Theme.surface
    static let surfaceRaised = Theme.raised
    static let border = Theme.line
    static let borderStrong = Theme.line
    static let ink = Theme.text
    static let inkMuted = Theme.soft
}

// MARK: - Thumbnails

/// Small, downsampled previews loaded off the main thread. The meeting folder lives in ~/Documents, which
/// iCloud may have offloaded: reading a full screenshot there can wait on a download, and doing that for
/// every screenshot while drawing the view froze Keramik.
final class MeetingThumbnailCache: @unchecked Sendable {
    static let shared = MeetingThumbnailCache()
    private let cache = NSCache<NSURL, NSImage>()

    private init() { cache.countLimit = 300 }

    func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL, maxPixels: Int) async -> NSImage? {
        if let hit = cached(url) { return hit }
        let image = await Task.detached(priority: .utility) { () -> NSImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}

private struct MeetingThumbnail: View {
    let url: URL
    let size: CGSize
    var fit = false
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(MeetingStyle.surfaceRaised)
            if let image = image ?? MeetingThumbnailCache.shared.cached(url) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: fit ? .fit : .fill)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .task(id: url) {
            image = await MeetingThumbnailCache.shared.load(url, maxPixels: Int(max(size.width, size.height) * 2))
        }
    }
}

// MARK: - Main Meeting View

/// Which half of the meeting view sits in the workspace window instead of its own window.
struct MeetingEmbed {
    var part: WorkspaceModel.MeetingsPart
    var search: String
    var popOut: () -> Void
}

@available(macOS 15, *)
private struct MeetingView: View {
    @ObservedObject var model: MeetingWindow
    var embed: MeetingEmbed? = nil
    @State private var sidebarSearch = ""
    @State private var transcriptSearch = ""
    @State private var speakerFilter: SpeakerFilter = .all
    @State private var newTaskTitle = ""
    @State private var question = ""
    @State private var titleDraft = ""
    @State private var notesDraft = ""
    @State private var loadedSessionID: UUID?
    @State private var showCaptureSettings = false
    /// Below this width the task/Keramik rail slides over the transcript instead of taking a column.
    @State private var width = 1200.0
    @AppStorage(ColumnWidth.sidebar.key) private var sidebarWidth = ColumnWidth.sidebar.standard
    @AppStorage(ColumnWidth.meetingRail.key) private var railWidth = ColumnWidth.meetingRail.standard
    private var shownSidebar: Double { ColumnWidth.fitting(sidebarWidth, in: ColumnWidth.sidebar.range, available: width) }
    /// Room for the meeting and its rail.
    private var paneWidth: Double { width - (showsOwnSidebar ? shownSidebar : 0) }
    /// Over the transcript the rail may cover more of it than beside it.
    private var railRoom: Double { compact ? paneWidth + ColumnWidth.content - 80 : paneWidth }
    private var shownRail: Double { ColumnWidth.fitting(railWidth, in: ColumnWidth.meetingRail.range, available: railRoom) }
    @State private var railOpenCompact = false
    private var compact: Bool { paneWidth < 820 }
    /// Only the separate window has its own sidebar.
    private var showsOwnSidebar: Bool { embed == nil && model.showSidebar }

    @Environment(\.paneLeadingInset) private var leadingInset
    @FocusState private var questionFocused: Bool
    @FocusState private var taskInputFocused: Bool
    @FocusState private var searchFocused: Bool

    enum SpeakerFilter: String, CaseIterable, Identifiable {
        case all = "Alle"
        case microphone = "Du"
        case system = "Call"
        var id: String { rawValue }
    }

    private var filteredArchive: [MeetingSession] {
        var list = model.archive
        if let active = model.session, !list.contains(where: { $0.id == active.id }) {
            list.insert(active, at: 0)
        }
        let q = (embed?.search ?? sidebarSearch).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return list }
        return list.filter { item in
            item.displayTitle.localizedCaseInsensitiveContains(q)
                || item.manualNotes.localizedCaseInsensitiveContains(q)
                || item.transcript.localizedCaseInsensitiveContains(q)
                || item.tasks.contains { $0.title.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        if embed?.part == .list { sidebarBody } else { window }
    }

    private var railDivider: some View {
        ColumnDivider(title: "Breite der Aufgabenspalte", shown: shownRail, width: $railWidth,
                      standard: ColumnWidth.meetingRail.standard, range: ColumnWidth.meetingRail.range, available: railRoom, edge: .leading)
    }

    private var window: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                if showsOwnSidebar {
                    sidebar
                    ColumnDivider(title: "Breite der Seitenleiste", shown: shownSidebar, width: $sidebarWidth,
                                  standard: ColumnWidth.sidebar.standard, range: ColumnWidth.sidebar.range, available: width)
                }
                ZStack(alignment: .trailing) {
                    centerPane
                        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    if compact && railOpenCompact {
                        rightRail
                            .frame(width: shownRail)
                            .overlay(alignment: .leading) { railDivider }
                            .shadow(color: .black.opacity(0.18), radius: 18, x: -6)
                            .transition(.move(edge: .trailing))
                    }
                }
                .clipped()
                if !compact {
                    railDivider
                    rightRail
                        .frame(width: shownRail)
                }
            }
            .background(MeetingStyle.canvas)
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }

            if let toast = model.toast {
                toastBanner(toast)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.22), value: model.toast?.id)
        .animation(.snappy(duration: 0.2), value: model.showSidebar)
        .animation(.snappy(duration: 0.22), value: railOpenCompact)
        .background(shortcutCommands)
        .onAppear {
            syncDraftsFromSession()
            if embed != nil {
                model.embeddedVisible = true
                model.prepareForDisplay()
            }
        }
        .onDisappear { if embed != nil { model.embeddedVisible = false } }
        .onChange(of: model.session?.id) { _, _ in syncDraftsFromSession() }
        .onChange(of: model.session?.manualNotes) { _, newValue in
            if let newValue, newValue != notesDraft { notesDraft = newValue }
        }
        .onChange(of: model.focusQuestionToken) { _, _ in
            railOpenCompact = true
            model.railTab = .assistant
            questionFocused = true
        }
        .onChange(of: model.focusTaskToken) { _, _ in
            railOpenCompact = true
            model.railTab = .tasks
            taskInputFocused = true
        }
        .onChange(of: model.focusSearchToken) { _, _ in
            model.showSidebar = true
            searchFocused = true
        }
        .sheet(item: $model.t3Draft) { draft in
            T3SendSheet(model: model, draft: draft)
        }
        .sheet(isPresented: $model.showTimeOverview) {
            MeetingTimeOverviewSheet(model: model)
        }
        .sheet(isPresented: $model.showShortcutsHelp) {
            MeetingShortcutsSheet()
        }
    }

    private func syncDraftsFromSession() {
        loadedSessionID = model.session?.id
        titleDraft = model.session?.title ?? ""
        notesDraft = model.session?.manualNotes ?? ""
    }

    /// Hidden keyboard shortcut triggers so every meeting workflow is reachable from the keyboard.
    private var shortcutCommands: some View {
        Group {
            Button("") { Task { await model.toggleRecording() } }
                .keyboardShortcut("r", modifiers: .command)
            Button("") { model.toggleTimer() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            // In the workspace window, ⌘N, ⌘F, ⌘B and ⌘1… belong to the sidebar and its sections.
            if embed == nil {
                Button("") { model.startNewTimedMeeting() }
                    .keyboardShortcut("n", modifiers: .command)
                Button("") { model.centerTab = .transcript }
                    .keyboardShortcut("1", modifiers: .command)
                Button("") { model.centerTab = .notes }
                    .keyboardShortcut("2", modifiers: .command)
                Button("") { model.centerTab = .files }
                    .keyboardShortcut("3", modifiers: .command)
                Button("") { model.focusSearchToken += 1 }
                    .keyboardShortcut("f", modifiers: .command)
                Button("") { model.showSidebar.toggle() }
                    .keyboardShortcut("b", modifiers: .command)
            }
            Button("") { model.focusTaskToken += 1 }
                .keyboardShortcut("t", modifiers: .command)
            Button("") { model.openT3Composer() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("") { model.focusQuestionToken += 1 }
                .keyboardShortcut("l", modifiers: .command)
            Button("") { model.revealRootFolder() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("") { model.showShortcutsHelp.toggle() }
                .keyboardShortcut("/", modifiers: .command)
        }
        .labelsHidden()
        .frame(width: 0, height: 0)
        .opacity(0.001)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                PaneIconButton(title: "Seitenleiste ausblenden (⌘B)", symbol: "sidebar.left") { model.showSidebar = false }
                Text("Meetings").font(.ui(14).weight(.semibold)).foregroundStyle(MeetingStyle.ink)
                Spacer(minLength: 0)
                PaneIconButton(title: "Kurzbefehle (⌘/)", symbol: "keyboard") { model.showShortcutsHelp = true }
            }
            .padding(.leading, 80)  // clears the traffic lights
            .padding(.trailing, 10)
            .frame(height: MacChrome.barHeight)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(MeetingStyle.inkMuted)
                TextField("Suchen", text: $sidebarSearch)
                    .textFieldStyle(.plain)
                    .font(.ui(14))
                    .focused($searchFocused)
                    .onExitCommand { sidebarSearch = "" }
                if sidebarSearch.isEmpty {
                    PaneIconButton(title: "Neues Meeting, nur Zeit (⌘N)", symbol: "stopwatch") { model.startNewTimedMeeting() }
                        .disabled(model.busy)
                } else {
                    PaneIconButton(title: "Suche leeren", symbol: "xmark.circle.fill") { sidebarSearch = "" }
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .frame(height: 40)
            sidebarBody
        }
        .frame(width: shownSidebar)
        .background(MeetingStyle.sidebar)
    }

    /// Record, tracked time and all meetings. The same list in the separate window and in the workspace sidebar.
    private var sidebarBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionLabel("Meetings")
                Spacer()
                Menu {
                    Button("Notizordner (⌘⇧O)", systemImage: "folder") { model.revealRootFolder() }
                    Button("Notizen", systemImage: "doc.text") { model.revealNotesFolder() }
                    Button("Nachrichten", systemImage: "bubble.left.and.bubble.right") { model.revealMessagesFolder() }
                    Button("Zeiterfassung", systemImage: "clock") { model.openTimeLog() }
                    if let embed {
                        Divider()
                        Button("In eigenem Fenster öffnen", systemImage: "macwindow.on.rectangle", action: embed.popOut)
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 13)).foregroundStyle(MeetingStyle.inkMuted)
                        .frame(width: 28, height: 22).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Ordner und Fenster").accessibilityLabel("Ordner und Fenster")
            }
            .padding(.leading, 10)
            .padding(.top, 8)
            .padding(.bottom, 4)

            Button { Task { await model.toggleRecording() } } label: {
                HStack(spacing: 8) {
                    Circle().fill(model.recording ? .white : Theme.redFill).frame(width: 9, height: 9)
                    Text(model.recording ? "Aufnahme stoppen" : "Aufnahme starten").font(.ui(13).weight(.medium))
                    Spacer(minLength: 0)
                    Text(model.recording ? (model.activeTimerBadgeText ?? "⌘R") : "⌘R").font(.ui(12)).monospacedDigit()
                        .foregroundStyle(model.recording ? .white : MeetingStyle.inkMuted)
                }
                .foregroundStyle(model.recording ? .white : MeetingStyle.ink)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(model.recording ? Theme.redFill : MeetingStyle.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { if !model.recording { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MeetingStyle.border) } }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.changingCapture || (!model.recording && model.busy))

            SidebarRow { model.showTimeOverview = true } content: {
                let stats = model.timeStats
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                    Text("Heute \(MeetingDurationFormatter.human(stats.todaySeconds)) · Woche \(MeetingDurationFormatter.human(stats.weekSeconds))").lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 10))
                }
                .font(.ui(12)).foregroundStyle(MeetingStyle.inkMuted)
                .frame(height: 30)
            }
            .help("Zeitübersicht der letzten 7 Tage")
            .padding(.vertical, 4)

            ScrollView {
                LazyVStack(spacing: 2) {
                    if filteredArchive.isEmpty {
                        Text((embed?.search ?? sidebarSearch).isEmpty ? "Noch keine Meetings." : "Keine Treffer.")
                            .font(.ui(12.5))
                            .foregroundStyle(MeetingStyle.inkMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                    }
                    ForEach(filteredArchive) { sidebarSessionRow($0) }
                }
                .padding(.bottom, 12)
            }
        }
        .padding(.horizontal, 8)
    }

    private func sessionCounts(_ item: MeetingSession, open: Int, words: Bool) -> some View {
        func text(_ count: Int, _ one: String, _ many: String) -> String { words ? "\(count) \(count == 1 ? one : many)" : "\(count)" }
        return HStack(spacing: 10) {
            if !item.suggestions.isEmpty {
                Label(text(item.suggestions.count, "Vorschlag", "Vorschläge"), systemImage: "sparkles")
                    .foregroundStyle(Theme.accentLight)
                    .help("Vorgeschlagene Aufgaben ohne Antwort")
            }
            if open > 0 { Label(text(open, "Aufgabe", "Aufgaben"), systemImage: "checklist") }
            if !item.messages.isEmpty { Label("\(item.messages.count)", systemImage: "bubble.left") }
        }
        .lineLimit(1)
    }

    private func sidebarSessionRow(_ item: MeetingSession) -> some View {
        let isSelected = model.session?.id == item.id
        let isLiveRecording = isSelected && model.recording
        let isLiveTimer = isSelected && item.isTimerRunning && !model.recording
        let duration = item.trackedDuration(at: isSelected ? model.now : Date())

        return SidebarRow(selected: isSelected) { model.select(item) } content: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isLiveRecording || isLiveTimer {
                        Circle().fill(isLiveRecording ? Theme.red : Theme.green).frame(width: 7, height: 7)
                    } else {
                        Image(systemName: "waveform")
                    }
                    Text(item.started.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Locale(identifier: "de_DE"))))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(isLiveRecording || isLiveTimer ? MeetingDurationFormatter.stopwatch(duration) : MeetingDurationFormatter.human(duration))
                        .monospacedDigit()
                        .foregroundStyle(isLiveRecording ? Theme.red : (isLiveTimer ? Theme.green : MeetingStyle.inkMuted))
                }
                .font(.ui(12)).foregroundStyle(MeetingStyle.inkMuted)
                Text(item.displayTitle).font(.ui(13.5).weight(.medium)).foregroundStyle(MeetingStyle.ink).lineLimit(1)
                let open = item.tasks.filter { !$0.done }.count
                if open > 0 || !item.messages.isEmpty || !item.suggestions.isEmpty {
                    // In a narrow sidebar only the numbers stay.
                    ViewThatFits(in: .horizontal) {
                        sessionCounts(item, open: open, words: true)
                        sessionCounts(item, open: open, words: false)
                    }
                    .font(.ui(12)).foregroundStyle(MeetingStyle.inkMuted)
                }
            }
            .padding(.vertical, 8)
        }
        .contextMenu {
            Button { model.revealFile(item.folder) } label: { Label("Im Finder öffnen", systemImage: "folder") }
            Button(role: .destructive) { model.deleteSession(item) } label: { Label("In Papierkorb legen", systemImage: "trash") }
        }
    }

    // MARK: Center Pane

    private var centerPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            centerHeader

            if !model.status.isEmpty || model.transcribing || model.visualWarning != nil || model.error != nil
                || model.engineNotice != nil || model.silencePaused {
                statusStrip
            }
            if let session = model.session, model.recording || session.audioClips.contains(where: { $0.transcript == nil }) {
                AudioBackupBar(session: session, recording: model.recording, transcribing: model.transcribing,
                               transcribe: { Task { await model.retry() } })
            }

            if model.session == nil {
                emptySessionState
            } else {
                centerTabBar
                switch model.centerTab {
                case .transcript:
                    transcriptView
                case .notes:
                    manualNotesView
                case .files:
                    filesBrowserView
                }
            }
        }
        .background(MeetingStyle.canvas)
    }

    private var captureControls: some View {
        HStack(spacing: 10) {
            if model.recording {
                ViewThatFits(in: .horizontal) {
                    recordingActions
                    recordingActions.labelStyle(.iconOnly)
                }
            } else {
                Button("Aufnahmeoptionen", systemImage: "slider.horizontal.3") { showCaptureSettings.toggle() }
                    .labelStyle(RowLabelStyle(labeled: !compact))
                    .font(.ui(12.5)).foregroundStyle(MeetingStyle.inkMuted)
                    .buttonStyle(.plain)
                    .fixedSize()
                    .disabled(model.changingCapture)
                    .help("\(model.recordVideo ? "Mit Bildschirmvideo" : (model.autoScreenshots ? "Mit Folien-Screenshots" : "Nur Audio")) · \(Settings.shared.transcriptionProvider.shortBadge)")
                    .popover(isPresented: $showCaptureSettings) {
                        captureSettings
                    }
            }
        }
        .controlSize(.small)
    }

    private var recordingActions: some View {
        HStack(spacing: 10) {
            Button("Screenshot", systemImage: "camera") { Task { await model.takeScreenshot() } }
                .disabled(model.takingScreenshot)
                .help("Screenshot speichern")
            Button("Stift-Notiz", systemImage: "pencil.and.scribble") { model.onNewInkNote?() }
                .help("Stift-Notiz öffnen")
            Button("Bildschirm markieren", systemImage: "scribble.variable") { model.onOpenScreenAnnotator?() }
                .help("Bildschirm markieren")
        }
    }

    private var captureSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Bildschirmvideo aufnehmen", isOn: $model.recordVideo)
            Toggle("Folien-Screenshots speichern", isOn: $model.autoScreenshots)
            HStack {
                Picker("Bildquelle", selection: $model.selectedTarget) {
                    ForEach(model.availableTargets) { target in
                        Text(target.displayName).tag(target)
                    }
                }
                Button("Fensterliste aktualisieren", systemImage: "arrow.clockwise") {
                    Task { await model.refreshTargets() }
                }
                .labelStyle(.iconOnly)
                .help("Fensterliste aktualisieren")
            }
            Text("Keramik nimmt Mac-Audio und Mikrofon auf. Die Transkription läuft über den gewählten Anbieter. Informiere die Teilnehmenden vor dem Start.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let open = model.onOpenSettings {
                Button("Transkription & weitere Einstellungen …") {
                    showCaptureSettings = false
                    open()
                }
                .buttonStyle(.link)
            }
        }
        .padding(14)
        .frame(width: 330)
        .disabled(model.recording || model.changingCapture)
    }

    private var centerHeader: some View {
        HStack(spacing: 12) {
            if embed == nil && !model.showSidebar {
                PaneIconButton(title: "Seitenleiste einblenden (⌘B)", symbol: "sidebar.left") { model.showSidebar = true }
            }
            if let session = model.session {
                HStack(spacing: 8) {
                    if !compact {
                        Text("Meetings").foregroundStyle(MeetingStyle.inkMuted).fixedSize()
                        Text("/").foregroundStyle(MeetingStyle.inkMuted.opacity(0.6))
                    }
                    TextField(session.displayTitle, text: $titleDraft)
                        .textFieldStyle(.plain)
                        .fontWeight(.medium)
                        .foregroundStyle(MeetingStyle.ink)
                        .onChange(of: titleDraft) { _, newValue in
                            if loadedSessionID == session.id {
                                model.updateTitle(newValue)
                            }
                        }
                }
                .font(.ui(14))
                .frame(minWidth: 120, alignment: .leading)
                .layoutPriority(1)
                .help(session.started.formatted(.dateTime.weekday(.wide).day().month().year().hour().minute().locale(Locale(identifier: "de_DE"))))
            } else {
                Text("Meetings").font(.ui(14).weight(.medium)).foregroundStyle(MeetingStyle.ink)
            }

            Spacer(minLength: 8)

            // Live Stopwatch & Pause/Resume Control
            if let session = model.session {
                let elapsed = session.trackedDuration(at: model.now)
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.recording ? Theme.red : (session.isTimerRunning ? Theme.green : MeetingStyle.inkMuted.opacity(0.4)))
                        .frame(width: 7, height: 7)
                    Text(MeetingDurationFormatter.stopwatch(elapsed))
                        .font(.code(13).weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .monospacedDigit()
                    if model.recording {
                        Button { Task { await model.toggleRecording() } } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Theme.redFill, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.changingCapture)
                        .help("Aufnahme stoppen (⌘R)")
                        .accessibilityLabel("Aufnahme stoppen")
                    } else {
                        Button { model.toggleTimer() } label: {
                            Image(systemName: session.isTimerRunning ? "pause.fill" : "play.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(session.isTimerRunning ? Theme.yellow : Theme.green)
                                .frame(width: 22, height: 22)
                                .background(Theme.card, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help(session.isTimerRunning ? "Timer pausieren (⌘⇧P)" : "Timer fortsetzen (⌘⇧P)")
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, 5)
                .frame(height: 30)
                .fixedSize()  // the title truncates, never the running time
                .background(MeetingStyle.surface, in: Capsule())
                .overlay(Capsule().stroke(model.recording ? Theme.red.opacity(0.45) : (session.isTimerRunning ? Theme.green.opacity(0.4) : MeetingStyle.border)))
            }

            // Direct Send to T3 Code CTA
            Button { model.openT3Composer() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 11))
                    if !compact { Text("An T3 Code").font(.ui(13).weight(.medium)) }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .fixedSize()
                .background(Theme.blue, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Aufgabe oder Meeting-Kontext direkt an T3 Code senden (⌘⇧T)")
            .accessibilityLabel("An T3 Code senden")

            if compact {
                PaneIconButton(title: railOpenCompact ? "Aufgaben & Keramik ausblenden" : "Aufgaben & Keramik einblenden",
                               symbol: "sidebar.right", selected: railOpenCompact) { railOpenCompact.toggle() }
                    .overlay(alignment: .topTrailing) { if hasSuggestions, !railOpenCompact { suggestionDot.padding(3) } }
            }
        }
        .padding(.leading, 20 + (embed == nil ? (model.showSidebar ? 0 : 60) : leadingInset))
        .padding(.trailing, 14)
        .frame(height: MacChrome.barHeight)
    }

    private var statusStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !model.status.isEmpty || model.transcribing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(Theme.accentLight)
                    Text(!model.status.isEmpty ? model.status : "Audio wird im Hintergrund transkribiert …")
                        .font(.ui(12))
                        .foregroundStyle(MeetingStyle.inkMuted)
                }
            }
            if model.silencePaused {
                HStack(spacing: 8) {
                    Image(systemName: "pause.circle.fill").foregroundStyle(Theme.yellow)
                    Text("Pausiert wegen Stille. Sobald wieder jemand spricht, frage ich, ob es weitergeht.")
                        .font(.ui(12))
                        .foregroundStyle(Theme.yellow)
                    Button("Jetzt weiter") { model.resumeAfterSilence() }
                        .controlSize(.small)
                }
            }
            if let notice = model.engineNotice {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.badge.exclamationmark").foregroundStyle(Theme.yellow)
                    Text(notice)
                        .font(.ui(12))
                        .foregroundStyle(Theme.yellow)
                        .textSelection(.enabled)
                }
            }
            if let warning = model.visualWarning {
                HStack(spacing: 8) {
                    Image(systemName: "video.slash").foregroundStyle(Theme.yellow)
                    Text(warning)
                        .font(.ui(12))
                        .foregroundStyle(Theme.yellow)
                        .textSelection(.enabled)
                }
            }
            if let err = model.error {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.peach)
                    Text(err)
                        .font(.ui(12))
                        .foregroundStyle(Theme.peach)
                        .textSelection(.enabled)
                    Spacer()
                    if !model.transcribing && model.session?.clips.contains(where: { $0.transcript == nil }) == true {
                        Button("Erneut versuchen") { Task { await model.retry() } }
                            .font(.ui(11).weight(.semibold))
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(MeetingStyle.surface.opacity(0.65))
        .overlay(alignment: .bottom) { Divider().overlay(MeetingStyle.border) }
    }

    private var centerTabBar: some View {
        HStack(spacing: 6) {
            ForEach(MeetingWindow.CenterTab.allCases) { tab in
                let selected = model.centerTab == tab
                Button { model.centerTab = tab } label: {
                    Text(tab.rawValue).font(.ui(13).weight(selected ? .medium : .regular)).lineLimit(1).fixedSize()
                        .foregroundStyle(selected ? MeetingStyle.ink : MeetingStyle.inkMuted)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(selected ? Theme.cardStrong : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(embed == nil ? "\(tab.rawValue) (\(tab.shortcutHint))" : tab.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 8)
            if model.centerTab == .notes, !model.notesSaveState.isEmpty {
                Text(model.notesSaveState)
                    .font(.ui(11))
                    .foregroundStyle(MeetingStyle.inkMuted)
            }
            if model.session?.videoURL != nil {
                Button { model.openVideo() } label: {
                    Label("Video", systemImage: "play.rectangle")
                        .labelStyle(RowLabelStyle(labeled: !compact))
                        .font(.ui(11.5))
                        .foregroundStyle(Theme.accentLight)
                }
                .buttonStyle(.plain)
                .help("Aufgenommenes Bildschirmvideo abspielen")
            }
            if model.centerTab == .files {
                Button { model.revealSessionFolder() } label: {
                    Label("Im Finder", systemImage: "folder").font(.ui(12.5)).foregroundStyle(MeetingStyle.inkMuted)
                        .frame(height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Ordner dieses Meetings im Finder öffnen, mit Audio und Transkript")
            }
            captureControls
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    // MARK: Center Tab 1 — Transcript

    private var transcriptView: some View {
        let allClips = model.session?.transcriptClips ?? []
        let filteredClips = allClips.filter { clip in
            switch speakerFilter {
            case .all: break
            case .microphone: if clip.source != .microphone { return false }
            case .system: if clip.source != .system { return false }
            }
            let q = transcriptSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty {
                return (clip.transcript ?? "").localizedCaseInsensitiveContains(q)
            }
            return true
        }

        return VStack(spacing: 0) {
            // Transcript filter & search bar
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(SpeakerFilter.allCases) { f in
                        Button { speakerFilter = f } label: {
                            Text(f.rawValue)
                                .font(.ui(12.5).weight(speakerFilter == f ? .medium : .regular))
                                .foregroundStyle(speakerFilter == f ? Theme.text : MeetingStyle.inkMuted)
                                .padding(.horizontal, 9)
                                .frame(height: 26)
                                .background(speakerFilter == f ? Theme.cardStrong : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(MeetingStyle.inkMuted)
                    TextField("Im Transkript suchen", text: $transcriptSearch)
                        .textFieldStyle(.plain)
                        .font(.ui(13))
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                if !allClips.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.session?.transcript ?? "", forType: .string)
                        model.showToast("Transkript kopiert")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 13))
                            .foregroundStyle(MeetingStyle.inkMuted)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Gesamtes Transkript kopieren")
                    .accessibilityLabel("Gesamtes Transkript kopieren")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 18)
            .padding(.bottom, 10)

            if let session = model.session, !session.screenshots.isEmpty || !session.drawings.isEmpty {
                sessionMediaStrip(session)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
            }

            if allClips.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: model.recording ? "waveform" : "mic.badge.plus")
                        .font(.system(size: 28))
                        .foregroundStyle(model.recording ? Theme.red : Theme.accentLight)
                    Text(model.recording ? "Keramik hört zu …" : "Noch kein Transkript")
                        .font(.heading(19))
                        .foregroundStyle(Theme.text)
                    let chunkSeconds = Settings.shared.meetingChunkSeconds
                    let provider = Settings.shared.transcriptionProvider.shortBadge
                    Text(model.recording
                         ? "Audio wird alle \(chunkSeconds) Sekunden automatisch gespeichert und transkribiert (\(provider)). Du kannst schon unter „Notizen“ mitschreiben."
                         : "Starte mit ⌘R eine Aufnahme (Mac-Audio + Mikrofon, \(provider)) oder wechsle mit ⌘2 in deine eigenen Notizen. Informiere Teilnehmende vor einer Aufnahme.")
                        .font(.ui(13))
                        .foregroundStyle(MeetingStyle.inkMuted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else if filteredClips.isEmpty {
                VStack(spacing: 8) {
                    Text("Kein Abschnitt passt zu diesem Filter.")
                        .font(.ui(13))
                        .foregroundStyle(MeetingStyle.inkMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filteredClips) { clip in
                            TranscriptBubbleRow(
                                clip: clip,
                                audioURL: model.session?.audioURL(for: clip),
                                revealed: model.revealedClip == clip.id,
                                onAddTask: {
                                    let text = clip.transcript ?? ""
                                    let shortTitle = String(text.prefix(88))
                                    _ = model.addTask(title: shortTitle, sourceQuote: "[\(clip.started.formatted(date: .omitted, time: .standard))] \(clip.source.title): \(text)")
                                    model.railTab = .tasks
                                    model.showToast("Als Aufgabe übernommen")
                                },
                                onSendToT3: {
                                    let text = clip.transcript ?? ""
                                    model.openT3Composer(excerpt: "[\(clip.started.formatted(date: .omitted, time: .standard))] \(clip.source.title): \(text)")
                                },
                                onCopy: {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(clip.transcript ?? "", forType: .string)
                                    model.showToast("Abschnitt kopiert")
                                }
                            )
                        }
                    }
                    .frame(maxWidth: MacChrome.contentWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 18)
                }
                .task(id: model.revealedClip) {
                    guard let clip = model.revealedClip else { return }
                    withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo(clip, anchor: .center) }
                    try? await Task.sleep(for: .seconds(2.5))
                    if !Task.isCancelled { model.revealedClip = nil }
                } }
            }
        }
    }

    private func sessionMediaStrip(_ session: MeetingSession) -> some View {
        let folder = session.folder
        let drawingsFolder = session.drawingsFolder
        return ScrollView(.horizontal, showsIndicators: false) {
            // Lazy: a long meeting has hundreds of screenshots, and only the visible ones load.
            LazyHStack(spacing: 10) {
                ForEach(session.screenshots) { shot in
                    let url = folder.appendingPathComponent(shot.filename)
                    Button { model.openScreenshot(shot) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            MeetingThumbnail(url: url, size: CGSize(width: 112, height: 64))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            HStack(spacing: 4) {
                                Image(systemName: shot.manual ? "camera.fill" : "rectangle.on.rectangle")
                                    .font(.system(size: 9))
                                Text(shot.captured.formatted(date: .omitted, time: .shortened))
                                    .font(.code(9.5))
                            }
                            .foregroundStyle(MeetingStyle.inkMuted)
                        }
                        .padding(6)
                        .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(MeetingStyle.border))
                    }
                    .buttonStyle(.plain)
                    .help("Screenshot öffnen")
                }

                ForEach(session.drawings) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Text(item.timecode)
                                .font(.code(9.5).weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Theme.redFill, in: Capsule())
                            Text(item.source)
                                .font(.ui(10).weight(.medium))
                                .foregroundStyle(MeetingStyle.inkMuted)
                            Spacer(minLength: 4)
                            Text("\(item.strokeCount) Str.")
                                .font(.code(9.5))
                                .foregroundStyle(MeetingStyle.inkMuted)
                        }
                        if let png = item.pngFilename {
                            Button { model.openDrawingFile(png) } label: {
                                MeetingThumbnail(url: drawingsFolder.appendingPathComponent(png),
                                                 size: CGSize(width: 118, height: 48), fit: true)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .help("Zeichnung in Vorschau öffnen")
                        }
                        HStack(spacing: 6) {
                            Button("Öffnen") { model.openDrawingFile(item.pngFilename ?? item.svgFilename) }
                                .font(.ui(10))
                                .buttonStyle(.plain)
                                .foregroundStyle(Theme.accentLight)
                            if let nid = item.noteID {
                                Button("Zur Notiz") { model.onOpenNote?(nid) }
                                    .font(.ui(10))
                                    .buttonStyle(.plain)
                                    .foregroundStyle(Theme.blue)
                            }
                        }
                    }
                    .padding(7)
                    .frame(width: 148)
                    .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(MeetingStyle.border))
                }
            }
            // A lazy stack takes all the height it is offered; keep the strip as tall as its cards.
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Center Tab 2 — Manual Notes

    private var manualNotesView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button { model.insertTimestampIntoNotes() } label: {
                    Label("Zeitstempel", systemImage: "clock.badge.plus")
                        .font(.ui(12))
                        .foregroundStyle(MeetingStyle.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)

                Button { model.saveNotesToKeramikWorkspace() } label: {
                    Label("In Keramik-Notizen", systemImage: "square.and.arrow.up")
                        .font(.ui(12))
                        .foregroundStyle(MeetingStyle.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    model.openT3Composer(titleOverride: model.session?.displayTitle, excerpt: notesDraft)
                } label: {
                    Label("Notizen an T3 Code", systemImage: "paperplane")
                        .font(.ui(12).weight(.medium))
                        .foregroundStyle(Theme.blue)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Theme.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)

            ZStack(alignment: .topLeading) {
                if notesDraft.isEmpty {
                    Text("Notiere Entscheidungen, Stichpunkte oder offene Fragen …\nAlles wird automatisch in deinem Notizordner gespeichert.")
                        .font(.ui(14))
                        .foregroundStyle(MeetingStyle.inkMuted.opacity(0.55))
                        .padding(.horizontal, 22)
                        .padding(.top, 14)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $notesDraft)
                    .font(.ui(14))
                    .lineSpacing(4)
                    .foregroundStyle(MeetingStyle.ink)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .onChange(of: notesDraft) { _, newValue in
                        if loadedSessionID == model.session?.id {
                            model.updateManualNotes(newValue)
                        }
                    }
            }
            .background(MeetingStyle.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(MeetingStyle.border))
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
        }
    }

    // MARK: Center Tab 3 — Easy-Access Folder & Files Browser

    private var filesBrowserView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Quick-Access Library Folders
                VStack(alignment: .leading, spacing: 10) {
                    Text("Schnellzugriff-Ordner")
                        .font(.ui(13).weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text("Alle Nachrichten, Notizen, Aufgaben und deine Meeting-Zeiterfassung liegen automatisch als lesbare Markdown-Dateien in deinem Notizordner.")
                        .font(.ui(12))
                        .foregroundStyle(MeetingStyle.inkMuted)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), spacing: 10)], spacing: 10) {
                        LibraryFolderTile(
                            title: "Notizen",
                            subtitle: "Ein Dokument pro Meeting",
                            icon: "doc.text.fill",
                            color: Theme.accentLight
                        ) { model.revealNotesFolder() }
                        LibraryFolderTile(
                            title: "Nachrichten & Calls",
                            subtitle: "Rückfragen und Transkripte",
                            icon: "bubble.left.and.bubble.right.fill",
                            color: Theme.blue
                        ) { model.revealMessagesFolder() }
                        LibraryFolderTile(
                            title: "Aufgaben",
                            subtitle: "Aufgaben als Markdown",
                            icon: "checklist",
                            color: Theme.yellow
                        ) { model.revealTasksFolder() }
                        LibraryFolderTile(
                            title: "Zeiterfassung.md",
                            subtitle: "Gesamtübersicht",
                            icon: "clock.fill",
                            color: Theme.green
                        ) { model.openTimeLog() }
                    }
                }

                // Current Meeting Session Files
                if let session = model.session {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Dateien dieses Meetings")
                                .font(.ui(13).weight(.semibold))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Button("Ordner im Finder öffnen") { model.revealSessionFolder() }
                                .font(.ui(12).weight(.medium))
                                .foregroundStyle(Theme.accentLight)
                                .buttonStyle(.plain)
                        }

                        let files = sessionFileRows(for: session)
                        VStack(spacing: 6) {
                            ForEach(files) { item in
                                HStack(spacing: 10) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 14))
                                        .foregroundStyle(item.exists ? Theme.accentLight : MeetingStyle.inkMuted.opacity(0.45))
                                        .frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.ui(13).weight(.medium))
                                            .foregroundStyle(item.exists ? Theme.text : MeetingStyle.inkMuted)
                                        Text(item.detail)
                                            .font(.ui(11))
                                            .foregroundStyle(MeetingStyle.inkMuted)
                                    }
                                    Spacer()
                                    if item.exists {
                                        Button("Öffnen") { model.openFile(item.url) }
                                            .font(.ui(11.5).weight(.medium))
                                            .foregroundStyle(Theme.text)
                                            .padding(.horizontal, 9)
                                            .frame(height: 25)
                                            .background(MeetingStyle.surfaceRaised, in: RoundedRectangle(cornerRadius: 6))
                                            .buttonStyle(.plain)
                                        Button { model.revealFile(item.url) } label: {
                                            Image(systemName: "magnifyingglass")
                                                .font(.system(size: 11))
                                                .foregroundStyle(MeetingStyle.inkMuted)
                                                .frame(width: 25, height: 25)
                                                .background(MeetingStyle.surfaceRaised, in: RoundedRectangle(cornerRadius: 6))
                                        }
                                        .buttonStyle(.plain)
                                        .help("Im Finder zeigen")
                                    } else {
                                        Text("Noch leer")
                                            .font(.ui(11))
                                            .foregroundStyle(MeetingStyle.inkMuted.opacity(0.6))
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 9))
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(MeetingStyle.border))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
        }
    }

    private struct SessionFileRow: Identifiable {
        var id: String { url.path }
        var title: String
        var detail: String
        var icon: String
        var url: URL
        var exists: Bool
    }

    private func sessionFileRows(for session: MeetingSession) -> [SessionFileRow] {
        let fm = FileManager.default
        let folder = session.folder
        let candidates: [(String, String, String, String)] = [
            ("Gesamt-Notizen (notes.md)", "Titel, Zeit, Notizen, Aufgaben, Q&A & Transkript", "doc.richtext", "notes.md"),
            ("Eigene Notizen (notizen.md)", "Deine manuellen Meeting-Notizen", "note.text", "notizen.md"),
            ("Nachrichten (nachrichten.md)", "Keramik-Rückfragen & Transkript", "bubble.left.and.bubble.right", "nachrichten.md"),
            ("Aufgaben (aufgaben.md)", "To-dos inkl. T3-Code-Status", "checklist", "aufgaben.md"),
            ("Transkript (transkript.txt)", "Reiner Text mit Zeitstempeln", "text.alignleft", "transkript.txt"),
            ("Audio-Aufnahmen (audio/)", "\(session.clips.count) Audio-Abschnitte", "waveform", "audio"),
        ]
        var rows = candidates.map { title, detail, icon, name in
            let url = folder.appendingPathComponent(name)
            return SessionFileRow(title: title, detail: detail, icon: icon, url: url, exists: fm.fileExists(atPath: url.path))
        }
        // Surface screenshots or video if present from earlier sessions
        let screenshots = folder.appendingPathComponent("screenshots")
        if fm.fileExists(atPath: screenshots.path) {
            rows.append(SessionFileRow(title: "Folien / Screenshots", detail: "screenshots/", icon: "photo.on.rectangle", url: screenshots, exists: true))
        }
        let video = folder.appendingPathComponent("video.mp4")
        if fm.fileExists(atPath: video.path) {
            rows.append(SessionFileRow(title: "Video-Aufnahme", detail: "video.mp4", icon: "video", url: video, exists: true))
        }
        return rows
    }

    private var emptySessionState: some View {
        VStack(spacing: 16) {
            AppMark(size: 48)
            Text("Bereit fürs nächste Meeting")
                .font(.heading(24))
                .foregroundStyle(Theme.text)
            Text("Starte eine Aufnahme mit automatischer Transkription (⌘R) oder einen reinen Meeting-Timer mit Notizen (⌘N). Aufgaben schickst du mit einem Klick direkt an T3 Code.")
                .font(.ui(13.5))
                .foregroundStyle(MeetingStyle.inkMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            HStack(spacing: 10) {
                Button { Task { await model.start() } } label: {
                    Label("Aufnahme starten (⌘R)", systemImage: "record.circle")
                        .font(.ui(13).weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                Button { model.startNewTimedMeeting() } label: {
                    Label("Nur Timer & Notizen (⌘N)", systemImage: "stopwatch")
                        .font(.ui(13).weight(.medium))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MeetingStyle.borderStrong))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    // MARK: Right Rail — Tasks (T3 Code) & Keramik Q&A

    private var rightRail: some View {
        VStack(spacing: 0) {
            // Rail Tab Switcher
            HStack(spacing: 6) {
                ForEach(MeetingWindow.RailTab.allCases) { tab in
                    let selected = model.railTab == tab
                    let count = tab == .tasks ? (model.session?.tasks.filter { !$0.done }.count ?? 0) : (model.session?.messages.count ?? 0)
                    Button { model.railTab = tab } label: {
                        HStack(spacing: 6) {
                            Text(tab.rawValue).font(.ui(13).weight(selected ? .medium : .regular))
                            if count > 0 { Text("\(count)").font(.ui(12)).monospacedDigit().foregroundStyle(MeetingStyle.inkMuted) }
                            if tab == .tasks, hasSuggestions { suggestionDot }
                        }
                        .foregroundStyle(selected ? Theme.text : MeetingStyle.inkMuted)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(selected ? Theme.cardStrong : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: MacChrome.barHeight)

            if model.railTab == .tasks {
                tasksRail
            } else {
                assistantRail
            }
        }
        .background(MeetingStyle.sidebar)
    }

    private var hasSuggestions: Bool { model.session?.suggestions.isEmpty == false }
    private var suggestionDot: some View {
        Circle().fill(Theme.accentLight).frame(width: 6, height: 6).accessibilityLabel("Neue Vorschläge")
    }

    // MARK: Right Rail — Tasks & Direct T3 Code Send

    private var tasksRail: some View {
        VStack(alignment: .leading, spacing: 10) {
            // T3 Code Target Project Bar
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("T3-Code-Projekt des Meetings")
                        .font(.ui(12))
                        .foregroundStyle(MeetingStyle.inkMuted)
                    Spacer()
                    if !T3CodeBridge.isInstalled {
                        Text("CLI fehlt")
                            .font(.code(10))
                            .foregroundStyle(Theme.peach)
                    } else {
                        Button("T3 öffnen") { model.openInT3Code() }
                            .font(.ui(12))
                            .foregroundStyle(Theme.accentLight)
                            .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 6) {
                    Menu {
                        ForEach(model.projects) { project in
                            Button {
                                model.selectProject(project.path)
                            } label: {
                                if project.path == model.selectedProjectPath {
                                    Label(project.name, systemImage: "checkmark")
                                } else {
                                    Text(project.name)
                                }
                            }
                        }
                        Divider()
                        Button { model.pickCustomProject() } label: {
                            Label("Anderen Ordner wählen …", systemImage: "folder.badge.plus")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .font(.system(size: 12))
                                .foregroundStyle(MeetingStyle.inkMuted)
                            Text(model.selectedProject?.name ?? "Projekt wählen…")
                                .font(.ui(12).weight(.medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9))
                                .foregroundStyle(MeetingStyle.inkMuted)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(MeetingStyle.border))
                    }
                    .menuStyle(.borderlessButton)
                }
            }
            .padding(.horizontal, 14)

            // Quick Add Task Input
            HStack(spacing: 6) {
                TextField("Neue Aufgabe …", text: $newTaskTitle)
                    .textFieldStyle(.plain)
                    .font(.ui(12.5))
                    .focused($taskInputFocused)
                    .onSubmit { submitNewTask(sendImmediately: false) }
                Button { submitNewTask(sendImmediately: false) } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? MeetingStyle.inkMuted.opacity(0.4) : Theme.accentLight)
                }
                .buttonStyle(.plain)
                .disabled(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Aufgabe zur Liste hinzufügen (↩)")

                Button { submitNewTask(sendImmediately: true) } label: {
                    Image(systemName: "paperplane.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? MeetingStyle.inkMuted.opacity(0.4) : Theme.blue)
                }
                .buttonStyle(.plain)
                .disabled(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.sendingToT3)
                .help("Hinzufügen und sofort an T3 Code senden")
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(MeetingStyle.border))
            .padding(.horizontal, 14)

            taskSearchRow.padding(.horizontal, 14)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    let tasks = model.session?.tasks ?? []
                    let suggestions = model.session?.suggestions ?? []
                    if !suggestions.isEmpty { suggestionList(suggestions, tasksFollow: !tasks.isEmpty) }
                    if tasks.isEmpty && suggestions.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "checklist")
                                .font(.system(size: 22))
                                .foregroundStyle(MeetingStyle.inkMuted.opacity(0.6))
                            Text("Noch keine Aufgaben")
                                .font(.ui(13).weight(.medium))
                                .foregroundStyle(Theme.text)
                            Text(Settings.shared.meetingTaskSuggestions
                                 ? "Bei einer Aufnahme schlägt Keramik hier Aufgaben aus dem Gespräch vor. Du kannst oben auch selbst eine eintippen (⌘T)."
                                 : "Tippe oben eine ein (⌘T) oder nimm sie im Transkript mit dem Plus neben einem Abschnitt auf.")
                                .font(.ui(12))
                                .foregroundStyle(MeetingStyle.inkMuted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .padding(.horizontal, 12)
                    }
                    ForEach(tasks) { task in
                        MeetingTaskCard(
                            task: task,
                            isSending: model.sendingTaskID == task.id,
                            workspace: model.workspace,
                            onOpenChat: model.onOpenChat,
                            onToggle: { model.toggleTask(task.id) },
                            onEditAndSendToT3: { model.openT3Composer(for: task) },
                            onOpenT3: { model.openInT3Code(projectPath: task.t3ProjectPath) },
                            onAddToTasks: { model.addToTasks(task.id) },
                            onDelete: { model.deleteTask(task.id) }
                        )
                    }
                    if let rejected = model.session?.rejected, !rejected.isEmpty { rejectedMenu(rejected) }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
                .animation(.snappy(duration: 0.2), value: model.session?.suggestions.map(\.id))
            }
        }
    }

    /// Keramik searches by itself; this shows that it does, why it can't, or searches everything once more.
    @ViewBuilder private var taskSearchRow: some View {
        let searching = model.searchingTasks != nil && model.searchingTasks == model.session?.id
        VStack(alignment: .leading, spacing: 2) {
            Button { Task { await model.searchAllTasks() } } label: {
                HStack(spacing: 6) {
                    if searching { ProgressView().controlSize(.mini) } else { Image(systemName: "sparkles").font(.system(size: 12)) }
                    Text(searching ? "Keramik sucht nach Aufgaben …" : "Im ganzen Gespräch suchen").font(.ui(13))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(MeetingStyle.inkMuted)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.searchingTasks != nil || model.session == nil)
            .help("Transkript und Notizen dieses Meetings nach Aufgaben durchsuchen")
            if let problem = model.taskSearchProblem {
                Text("Die Suche nach Aufgaben ging nicht: \(problem)")
                    .font(.ui(12)).foregroundStyle(MeetingStyle.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
            }
        }
    }

    /// Three at a time: after each answer the next one moves up.
    @ViewBuilder private func suggestionList(_ suggestions: [MeetingTask], tasksFollow: Bool) -> some View {
        HStack(spacing: 6) {
            Text(suggestions.count == 1 ? "Ist das eine Aufgabe?" : "Sind das Aufgaben?").font(.ui(12).weight(.medium)).foregroundStyle(Theme.text)
            Spacer(minLength: 0)
            if suggestions.count > 3 { Text("3 von \(suggestions.count)").font(.ui(12)).monospacedDigit().foregroundStyle(MeetingStyle.inkMuted) }
        }
        .padding(.top, 2)
        ForEach(suggestions.prefix(3)) { task in
            MeetingSuggestionCard(
                task: task,
                timecode: task.sourceClip.flatMap { id in model.session?.clips.first { $0.id == id } }.flatMap { model.session?.timecode(of: $0) },
                onAnswer: { model.answerSuggestion(task.id, isTask: $0) },
                onShowQuote: { reveal(task) }
            )
        }
        if tasksFollow {
            Text("Aufgaben").font(.ui(12).weight(.medium)).foregroundStyle(MeetingStyle.inkMuted).padding(.top, 8)
        }
    }

    private func rejectedMenu(_ rejected: [MeetingTask]) -> some View {
        Menu {
            Section("Doch eine Aufgabe?") {
                ForEach(rejected) { task in Button(task.title) { model.acceptRejected(task.id) } }
            }
        } label: {
            Text("\(rejected.count) abgelehnt").font(.ui(12)).foregroundStyle(MeetingStyle.inkMuted)
                .frame(height: 24).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Abgelehnte Vorschläge ansehen und zurückholen")
    }

    /// Shows the place in the transcript, so that yes or no is easy to decide.
    private func reveal(_ task: MeetingTask) {
        guard let clip = task.sourceClip else { return }
        transcriptSearch = ""
        speakerFilter = .all
        model.centerTab = .transcript
        railOpenCompact = false
        model.revealedClip = clip
    }

    private func submitNewTask(sendImmediately: Bool) {
        let title = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        newTaskTitle = ""
        guard let created = model.addTask(title: title) else { return }
        if sendImmediately {
            Task { await model.sendTaskDirectlyToT3(created) }
        }
    }

    // MARK: Right Rail — Keramik Q&A

    private var assistantRail: some View {
        let quickPrompts = [
            "Was wurde gerade gesagt?",
            "Welche Aufgaben habe ich?",
            "Kurz zusammenfassen",
            "Was soll ich antworten?",
        ]

        return VStack(spacing: 0) {
            // Quick Prompt Chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(quickPrompts, id: \.self) { prompt in
                        Button {
                            Task { _ = await model.ask(prompt) }
                        } label: {
                            Text(prompt)
                                .font(.ui(11.5))
                                .foregroundStyle(MeetingStyle.ink)
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .background(MeetingStyle.surface, in: Capsule())
                                .overlay(Capsule().stroke(MeetingStyle.border))
                        }
                        .buttonStyle(.plain)
                        .disabled(model.answering || model.changingCapture)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }

            Divider().overlay(MeetingStyle.border)

            // Conversation Messages
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        let messages = model.session?.messages ?? []
                        if messages.isEmpty && !model.answering {
                            VStack(spacing: 8) {
                                Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 24, weight: .light)).foregroundStyle(MeetingStyle.inkMuted)
                                Text("Private Rückfragen an Keramik")
                                    .font(.ui(13).weight(.semibold))
                                    .foregroundStyle(Theme.text)
                                Text("Frag Keramik jederzeit leise nach Details aus dem Call (⌘L). Antworten landen automatisch im Nachrichten-Ordner.")
                                    .font(.ui(11.5))
                                    .foregroundStyle(MeetingStyle.inkMuted)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                            .padding(.horizontal, 12)
                        }

                        ForEach(messages) { msg in
                            QABubble(
                                message: msg,
                                onMakeTask: {
                                    let shortTitle = String(msg.text.split(whereSeparator: \.isNewline).first ?? "Aufgabe aus Keramik-Antwort").prefix(84).description
                                    _ = model.addTask(title: shortTitle, details: msg.text)
                                    model.railTab = .tasks
                                    model.showToast("Aufgabe erstellt")
                                },
                                onSendToT3: {
                                    model.openT3Composer(excerpt: msg.text)
                                },
                                onCopy: {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(msg.text, forType: .string)
                                    model.showToast("Nachricht kopiert")
                                }
                            )
                        }

                        if model.answering {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.mini).tint(Theme.accentLight)
                                    Text("Keramik").font(.ui(11).weight(.semibold)).foregroundStyle(Theme.accentLight)
                                }
                                Text(model.answer.isEmpty ? "Schaut im Transkript nach …" : model.answer)
                                    .font(.ui(12.5))
                                    .foregroundStyle(MeetingStyle.ink)
                                    .textSelection(.enabled)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                        }
                        Color.clear.frame(height: 1).id("qa-end")
                    }
                    .padding(14)
                }
                .onChange(of: model.answer) { _, _ in proxy.scrollTo("qa-end") }
                .onChange(of: model.session?.messages.count) { _, _ in proxy.scrollTo("qa-end") }
            }

            Divider().overlay(MeetingStyle.border)

            // Ask Input
            HStack(spacing: 8) {
                TextField("Keramik fragen… (⌘L)", text: $question)
                    .textFieldStyle(.plain)
                    .font(.ui(12.5))
                    .focused($questionFocused)
                    .onSubmit(submitQuestion)
                Button(action: submitQuestion) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 19))
                        .foregroundStyle(canAsk ? Theme.accentLight : MeetingStyle.inkMuted.opacity(0.35))
                }
                .buttonStyle(.plain)
                .disabled(!canAsk)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(MeetingStyle.border))
            .padding(12)
        }
    }

    private var canAsk: Bool {
        !model.answering && !model.changingCapture && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitQuestion() {
        guard canAsk else { return }
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            if await model.ask(text) { question = "" }
        }
    }

    private func toastBanner(_ toast: MeetingWindow.ToastMessage) -> some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? Theme.peach : Theme.green)
            Text(toast.text)
                .font(.ui(12.5).weight(.medium))
                .foregroundStyle(Theme.text)
            if let path = toast.openT3ProjectPath {
                Button("In T3 Code öffnen") { model.openInT3Code(projectPath: path) }
                    .font(.ui(12).weight(.semibold))
                    .foregroundStyle(Theme.blue)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(MeetingStyle.surfaceRaised, in: Capsule())
        .overlay(Capsule().stroke(toast.isError ? Theme.peach.opacity(0.45) : Theme.green.opacity(0.45)))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
}

// MARK: - Subcomponents

private struct ShortcutPill: View {
    var text: String
    var light = false
    init(_ text: String, light: Bool = false) {
        self.text = text
        self.light = light
    }
    var body: some View {
        Text(text)
            .font(.code(10).weight(.medium))
            .foregroundStyle(light ? .white : MeetingStyle.inkMuted)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(light ? Color.white.opacity(0.18) : Theme.card, in: RoundedRectangle(cornerRadius: 5))
    }
}

private struct LibraryFolderTile: View {
    var title: String
    var subtitle: String
    var icon: String
    var color: Color
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(color)
                    .frame(width: 32, height: 32)
                    .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.ui(13).weight(.semibold)).foregroundStyle(Theme.text)
                    Text(subtitle).font(.ui(10.5)).foregroundStyle(MeetingStyle.inkMuted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(MeetingStyle.border))
        }
        .buttonStyle(.plain)
    }
}

@available(macOS 15, *)
private struct TranscriptBubbleRow: View {
    let clip: MeetingAudio.Clip
    var audioURL: URL?
    /// A task's quote points here.
    var revealed = false
    @ObservedObject private var player = MeetingClipPlayer.shared
    var onAddTask: () -> Void
    var onSendToT3: () -> Void
    var onCopy: () -> Void
    @State private var hovering = false

    private var isUser: Bool { clip.source == .microphone }
    private var playing: Bool { audioURL != nil && player.playingURL == audioURL }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(isUser ? "Du" : "Call")
                    .font(.ui(13).weight(.semibold))
                    .foregroundStyle(isUser ? Theme.accentLight : MeetingStyle.ink)
                    .help(isUser ? "Vom Mikrofon" : "Vom Mac-Audio")
                Text(clip.started.formatted(date: .omitted, time: .shortened))
                    .font(.ui(12)).monospacedDigit()
                    .foregroundStyle(MeetingStyle.inkMuted)
                Spacer(minLength: 4)
                actions.opacity(hovering || playing ? 1 : 0)
            }
            .frame(height: 24)

            Text(clip.transcript ?? "")
                .font(.ui(14))
                .lineSpacing(3)
                .foregroundStyle(MeetingStyle.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(revealed ? Theme.accentLight.opacity(0.16) : hovering ? MeetingStyle.surface : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(.easeOut(duration: 0.3), value: revealed)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            if let audioURL { Button(playing ? "Wiedergabe anhalten" : "Anhören", systemImage: playing ? "pause" : "play") { player.toggle(audioURL) } }
            Button("Als Aufgabe übernehmen", systemImage: "plus", action: onAddTask)
            Button("An T3 Code senden", systemImage: "paperplane", action: onSendToT3)
            Button("Text kopieren", systemImage: "doc.on.doc", action: onCopy)
        }
    }

    /// Shown under the pointer; the same actions are in the context menu.
    private var actions: some View {
        HStack(spacing: 2) {
            if let audioURL {
                action(playing ? "Wiedergabe anhalten" : "Diesen Abschnitt anhören", playing ? "pause.fill" : "play.fill") { player.toggle(audioURL) }
            }
            action("Als Aufgabe übernehmen", "plus", run: onAddTask)
            action("An T3 Code senden", "paperplane", run: onSendToT3)
            action("Text kopieren", "doc.on.doc", run: onCopy)
        }
    }

    private func action(_ title: String, _ symbol: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(MeetingStyle.inkMuted)
                .frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Icon and title, or the icon alone, without truncating the title.
private struct RowLabelStyle: LabelStyle {
    var labeled: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            if labeled { configuration.title.lineLimit(1) }
        }
    }
}

/// A task Keramik thinks it heard. The dashed line says: not on the list yet.
private struct MeetingSuggestionCard: View {
    let task: MeetingTask
    let timecode: String?
    var onAnswer: (Bool) -> Void
    var onShowQuote: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title).font(.ui(13).weight(.medium)).foregroundStyle(Theme.text).textSelection(.enabled)
                if !task.details.isEmpty {
                    Text(task.details).font(.ui(12)).foregroundStyle(MeetingStyle.inkMuted).lineLimit(3)
                }
                if let quote = task.sourceQuote, !quote.isEmpty {
                    Button(action: onShowQuote) {
                        Text("\(timecode.map { "\($0)  " } ?? "")„\(quote)“")
                            .font(.ui(12)).foregroundStyle(MeetingStyle.inkMuted)
                            .multilineTextAlignment(.leading).lineLimit(3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(timecode == nil)
                    .help(timecode == nil ? "" : "Stelle im Transkript zeigen")
                }
            }
            HStack(spacing: 6) {
                answer("Ja", "checkmark", isTask: true)
                answer("Nein", "xmark", isTask: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MeetingStyle.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .accessibilityElement(children: .contain)
    }

    private func answer(_ title: String, _ symbol: String, isTask: Bool) -> some View {
        Button { onAnswer(isTask) } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(isTask ? Theme.green : MeetingStyle.inkMuted)
                Text(title).font(.ui(12.5).weight(.medium)).foregroundStyle(Theme.text)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(isTask ? Theme.cardStrong : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(MeetingStyle.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isTask ? "Auf die Liste setzen" : "Keine Aufgabe, nicht wieder vorschlagen")
        .accessibilityLabel(isTask ? "Ja, „\(task.title)“ ist eine Aufgabe" : "Nein, „\(task.title)“ ist keine Aufgabe")
    }
}

/// The same controls as in the task list, for the task behind a card.
private struct MeetingTaskDestination: View {
    @ObservedObject var workspace: WorkspaceModel
    let id: UUID
    var openChat: (UUID) -> Void
    var body: some View {
        if let todo = workspace.todo(id), !todo.done { TaskDestination(model: workspace, todo: todo, openChat: openChat) }
    }
}

private struct MeetingTaskCard: View {
    let task: MeetingTask
    let isSending: Bool
    var workspace: WorkspaceModel?
    var onOpenChat: (UUID) -> Void
    var onToggle: () -> Void
    var onEditAndSendToT3: () -> Void
    var onOpenT3: () -> Void
    var onAddToTasks: () -> Void
    var onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Button(action: onToggle) {
                    Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(task.done ? Theme.green : MeetingStyle.inkMuted)
                }
                .buttonStyle(.plain)
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title)
                        .font(.ui(13).weight(.medium))
                        .foregroundStyle(task.done ? MeetingStyle.inkMuted : Theme.text)
                        .strikethrough(task.done, color: MeetingStyle.inkMuted)
                        .textSelection(.enabled)
                    if !task.details.isEmpty {
                        Text(task.details)
                            .font(.ui(11.5))
                            .foregroundStyle(MeetingStyle.inkMuted)
                            .lineLimit(3)
                    }
                    if let quote = task.sourceQuote, !quote.isEmpty {
                        Text("„\(quote)“")
                            .font(.ui(11).italic())
                            .foregroundStyle(MeetingStyle.inkMuted.opacity(0.75))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
            }

            HStack(alignment: .top, spacing: 6) {
                if let workspace, let id = task.todoID, workspace.todo(id) != nil {
                    MeetingTaskDestination(workspace: workspace, id: id, openChat: onOpenChat)
                } else if task.isSentToT3 {
                    Button(action: onOpenT3) {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 10.5))
                            Text("In T3 Code\(task.t3ProjectName.map { " · \($0)" } ?? "")")
                                .font(.ui(11).weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Theme.green)
                        .padding(.horizontal, 8)
                        .frame(height: 25)
                        .background(Theme.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("Projekt in T3 Code öffnen")
                } else if !task.done {
                    Button(action: onAddToTasks) {
                        HStack(spacing: 5) {
                            if isSending {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "checklist").font(.system(size: 11))
                            }
                            Text(isSending ? "Sende …" : "Zu meinen Aufgaben")
                                .font(.ui(12))
                        }
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(MeetingStyle.borderStrong))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isSending)
                    .help("Hermes sortiert sie dann wie jede andere Aufgabe")
                }

                Spacer(minLength: 0)

                Menu {
                    Button("Mit eigenem Text an T3 Code …", systemImage: "slider.horizontal.3", action: onEditAndSendToT3)
                    Divider()
                    Button("Löschen", systemImage: "trash", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12)).foregroundStyle(MeetingStyle.inkMuted)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Weitere Aktionen")
                .accessibilityLabel("Weitere Aktionen für \(task.title)")
            }
        }
        .padding(10)
        .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(task.isSentToT3 ? Theme.green.opacity(0.28) : MeetingStyle.border))
    }
}

private struct QABubble: View {
    let message: ChatMessage
    var onMakeTask: () -> Void
    var onSendToT3: () -> Void
    var onCopy: () -> Void

    private var isUser: Bool { message.role == .user }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(isUser ? "Du" : "Keramik")
                    .font(.ui(11).weight(.semibold))
                    .foregroundStyle(isUser ? MeetingStyle.inkMuted : Theme.accentLight)
                Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                    .font(.code(10))
                    .foregroundStyle(MeetingStyle.inkMuted.opacity(0.65))
                Spacer()
                if !isUser {
                    HStack(spacing: 4) {
                        Button(action: onMakeTask) {
                            Image(systemName: "checklist.unchecked")
                                .font(.system(size: 10.5))
                                .foregroundStyle(MeetingStyle.inkMuted)
                                .frame(width: 22, height: 22)
                                .background(Theme.card, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Als Aufgabe speichern")

                        Button(action: onSendToT3) {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.blue)
                                .frame(width: 22, height: 22)
                                .background(Theme.blue.opacity(0.15), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("An T3 Code senden")

                        Button(action: onCopy) {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10))
                                .foregroundStyle(MeetingStyle.inkMuted)
                                .frame(width: 22, height: 22)
                                .background(Theme.card, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Kopieren")
                    }
                }
            }
            Text(message.text)
                .font(.ui(12.5))
                .lineSpacing(2.5)
                .foregroundStyle(MeetingStyle.ink)
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isUser ? Theme.card : MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(isUser ? Color.clear : MeetingStyle.border))
    }
}

// MARK: - Sheets

@available(macOS 15, *)
private struct T3SendSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: MeetingWindow
    @State var draft: MeetingWindow.T3SendDraft
    @State private var localError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "paperplane.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Theme.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Aufgabe an T3 Code senden")
                        .font(.heading(20))
                        .foregroundStyle(Theme.text)
                    Text("Startet direkt einen neuen Thread im gewählten T3-Code-Projekt.")
                        .font(.ui(12))
                        .foregroundStyle(MeetingStyle.inkMuted)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(MeetingStyle.inkMuted)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Zielprojekt").font(.ui(12).weight(.semibold)).foregroundStyle(MeetingStyle.inkMuted)
                HStack(spacing: 8) {
                    Picker("", selection: $draft.projectPath) {
                        ForEach(model.projects) { project in
                            Text("\(project.name) (\(project.path))").tag(project.path)
                        }
                    }
                    .labelsHidden()
                    Button("Ordner wählen…") {
                        if let picked = T3CodeBridge.pickProjectFolder() {
                            model.refreshProjects()
                            draft.projectPath = picked.path
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Thread-Titel").font(.ui(12).weight(.semibold)).foregroundStyle(MeetingStyle.inkMuted)
                TextField("z.B. API-Bug aus Daily beheben", text: $draft.title)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Aufgabe & Meeting-Kontext").font(.ui(12).weight(.semibold)).foregroundStyle(MeetingStyle.inkMuted)
                TextEditor(text: $draft.prompt)
                    .font(.ui(13))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 190)
                    .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(MeetingStyle.border))
            }

            HStack(spacing: 16) {
                Toggle("T3 Code nach dem Senden öffnen", isOn: $model.openT3AfterSend)
                    .font(.ui(12))
                Spacer()
                HStack(spacing: 6) {
                    Text("Optional Worktree-Basis:").font(.ui(11.5)).foregroundStyle(MeetingStyle.inkMuted)
                    TextField("z.B. main", text: $draft.worktreeBase)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                }
            }

            if let err = localError ?? model.error {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.peach)
                    Text(err).font(.ui(12)).foregroundStyle(Theme.peach).textSelection(.enabled)
                    Spacer()
                    Button("Prompt kopieren") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(draft.prompt, forType: .string)
                        model.showToast("Prompt kopiert")
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(Theme.peach.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Button("Prompt kopieren") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(draft.prompt, forType: .string)
                    model.showToast("Prompt in Zwischenablage kopiert")
                }
                .buttonStyle(.bordered)

                Spacer()
                Button("Abbrechen") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    localError = nil
                    Task {
                        if await model.sendDraftToT3(draft) {
                            dismiss()
                        } else {
                            localError = model.error
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if model.sendingToT3 { ProgressView().controlSize(.small) }
                        Text(model.sendingToT3 ? "Wird gesendet …" : "An T3 Code senden (⌘↩)")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.blue)
                .disabled(model.sendingToT3 || draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.projectPath.isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(22)
        .frame(width: 600, height: 520)
        .background(MeetingStyle.canvas)
    }
}

@available(macOS 15, *)
private struct MeetingTimeOverviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: MeetingWindow

    var body: some View {
        let stats = model.timeStats
        let summaries = model.allTimeSummaries

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Meeting-Zeiterfassung")
                        .font(.heading(22))
                        .foregroundStyle(Theme.text)
                    Text("Automatisch gespeichert in Zeiterfassung.md im Notizordner")
                        .font(.ui(12))
                        .foregroundStyle(MeetingStyle.inkMuted)
                }
                Spacer()
                Button("Zeiterfassung.md öffnen") { model.openTimeLog() }
                    .buttonStyle(.bordered)
                Button("Fertig") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 10) {
                timeKPI("Heute", MeetingDurationFormatter.human(stats.todaySeconds), "\(stats.todayCount) Meetings", Theme.green)
                timeKPI("Diese Woche", MeetingDurationFormatter.human(stats.weekSeconds), "\(stats.weekCount) Meetings", Theme.accentLight)
                timeKPI("Gesamt", MeetingDurationFormatter.human(stats.totalSeconds), "\(stats.totalCount) Meetings", Theme.blue)
                timeKPI("Ø Dauer", MeetingDurationFormatter.human(stats.averageSeconds), "pro Meeting", Theme.yellow)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Letzte 7 Tage (Minuten)")
                    .font(.ui(12).weight(.semibold))
                    .foregroundStyle(MeetingStyle.inkMuted)
                Chart(stats.last7Days) { day in
                    BarMark(
                        x: .value("Tag", day.date, unit: .day),
                        y: .value("Minuten", day.minutes)
                    )
                    .foregroundStyle(Theme.accent)
                    .cornerRadius(5)
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisValueLabel(format: .dateTime.weekday(.abbreviated).locale(Locale(identifier: "de_DE")))
                            .foregroundStyle(MeetingStyle.inkMuted)
                    }
                }
                .chartYAxis {
                    AxisMarks { _ in
                        AxisGridLine().foregroundStyle(MeetingStyle.border)
                        AxisValueLabel().foregroundStyle(MeetingStyle.inkMuted)
                    }
                }
                .frame(height: 155)
            }
            .padding(14)
            .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 6) {
                Text("Letzte Meetings")
                    .font(.ui(12).weight(.semibold))
                    .foregroundStyle(MeetingStyle.inkMuted)
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(summaries.prefix(20)) { entry in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title).font(.ui(13).weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                                    Text(entry.started.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute().locale(Locale(identifier: "de_DE"))))
                                        .font(.ui(11)).foregroundStyle(MeetingStyle.inkMuted)
                                }
                                Spacer()
                                if entry.sentToT3Count > 0 {
                                    Text("\(entry.sentToT3Count) T3")
                                        .font(.code(10.5))
                                        .foregroundStyle(Theme.blue)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Theme.blue.opacity(0.15), in: Capsule())
                                }
                                Text(MeetingDurationFormatter.human(entry.duration))
                                    .font(.code(12.5).weight(.semibold))
                                    .foregroundStyle(entry.isActive ? Theme.green : Theme.text)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 640, height: 540)
        .background(MeetingStyle.canvas)
    }

    private func timeKPI(_ title: String, _ value: String, _ sub: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.ui(11)).foregroundStyle(MeetingStyle.inkMuted)
            Text(value).font(.code(18).weight(.bold)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
            Text(sub).font(.ui(10.5)).foregroundStyle(MeetingStyle.inkMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct MeetingShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let windowShortcuts: [(String, String)] = [
        ("⌘R", "Aufnahme starten / stoppen"),
        ("⌘N", "Neues Meeting (nur Zeiterfassung & Notizen)"),
        ("⌘⇧P", "Meeting-Timer pausieren / fortsetzen"),
        ("⌘1 / ⌘2 / ⌘3", "Transkript · Notizen · Ordner & Dateien"),
        ("⌘T", "Neue Aufgabe eingeben"),
        ("⌘⇧T", "Aufgabe / Kontext an T3 Code senden"),
        ("⌘L", "Private Rückfrage an Keramik tippen"),
        ("⌘F", "Meetings durchsuchen"),
        ("⌘⇧O", "Notizordner im Finder öffnen"),
        ("⌘\\", "Seitenleiste ein-/ausblenden"),
        ("⌘/", "Diese Shortcut-Übersicht"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Meeting-Shortcuts")
                    .font(.heading(22))
                    .foregroundStyle(Theme.text)
                Spacer()
                Button("Fertig") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Im Meeting-Fenster")
                        .font(.ui(12.5).weight(.semibold))
                        .foregroundStyle(Theme.accentLight)
                    ForEach(windowShortcuts, id: \.0) { key, desc in
                        HStack {
                            Text(desc).font(.ui(12.5)).foregroundStyle(MeetingStyle.ink)
                            Spacer()
                            ShortcutPill(key)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .frame(maxWidth: .infinity)

                Divider().overlay(MeetingStyle.border)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Global (in jeder App)")
                        .font(.ui(12.5).weight(.semibold))
                        .foregroundStyle(Theme.green)
                    ForEach([ShortcutAction.meetingNotes, .meetingRecord, .meetingToT3]) { action in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.title).font(.ui(12.5)).foregroundStyle(MeetingStyle.ink)
                                Text(action.detail).font(.ui(10.5)).foregroundStyle(MeetingStyle.inkMuted)
                            }
                            Spacer()
                            ShortcutPill(ShortcutStore.get(action)?.display ?? "Aus")
                        }
                        .padding(.vertical, 4)
                    }
                    Spacer()
                    Text("Globale Shortcuts kannst du jederzeit in Keramik Settings ▸ Shortcuts ändern.")
                        .font(.ui(11))
                        .foregroundStyle(MeetingStyle.inkMuted)
                }
                .frame(width: 240)
            }
        }
        .padding(22)
        .frame(width: 620, height: 420)
        .background(MeetingStyle.canvas)
    }
}

// MARK: - Audio backup & playback

/// Plays one recorded chunk at a time (nothing starts on its own).
@MainActor
final class MeetingClipPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = MeetingClipPlayer()
    @Published private(set) var playingURL: URL?
    private var player: AVAudioPlayer?

    func toggle(_ url: URL) {
        if playingURL == url { stop(); return }
        stop()
        guard let next = try? AVAudioPlayer(contentsOf: url) else { return }
        next.delegate = self
        next.play()
        player = next
        playingURL = url
    }

    func stop() {
        player?.stop()
        player = nil
        playingURL = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

/// While recording: the raw audio is being kept. Afterwards: parts that still have no transcript.
@available(macOS 15, *)
private struct AudioBackupBar: View {
    let session: MeetingSession
    let recording: Bool
    var transcribing = false
    var transcribe: () -> Void = {}

    var body: some View {
        let clips = session.audioClips
        let pending = clips.filter { $0.transcript == nil }.count
        // Narrow column: the short row, so nothing pushes it wider than its space.
        ViewThatFits(in: .horizontal) {
            row(clips: clips.count, pending: pending, full: true)
            row(clips: clips.count, pending: pending, full: false)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine)
    }

    private func row(clips: Int, pending: Int, full: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: recording ? "record.circle" : "waveform.badge.exclamationmark")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(recording ? Theme.red : Theme.peach)
            Text(recording
                 ? (full ? "Audio wird laufend gesichert" : "Wird gesichert")
                 : (full ? "\(pending) von \(clips) Abschnitten ohne Transkript" : "\(pending) ohne Transkript"))
                .font(.ui(12.5))
                .foregroundStyle(MeetingStyle.inkMuted)
                .lineLimit(1)
                .fixedSize()
                .help(recording ? "Alle 2 Sekunden auf die Festplatte, auch bei einem Absturz abspielbar" : "")
            Spacer(minLength: 8)
            if pending > 0 && !recording && !transcribing {
                Button(action: transcribe) {
                    Label("Transkribieren", systemImage: "text.bubble")
                        .labelStyle(RowLabelStyle(labeled: full))
                        .font(.ui(11.5))
                        .lineLimit(1)
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accentLight)
                .help("Offene Abschnitte mit dem aktuell eingestellten Dienst transkribieren")
            }
        }
    }
}
