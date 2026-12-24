import Foundation
import ImageIO
import UniformTypeIdentifiers
import GooglyShared

/// The Mac's authoritative workspace: todos, notes, chats and the pomodoro. Phones, the web app and the
/// Mac window all change it through `apply`, and everyone hears about changes through listeners.
@MainActor
final class WorkspaceStore {
    private(set) var snapshot = WorkspaceSnapshot()
    private let file: URL
    let attachmentsFolder: URL
    private var listeners: [UUID: (snapshot: (WorkspaceSnapshot) -> Void, delta: (ChatDelta) -> Void)] = [:]
    private var chats: [UUID: Task<Void, Never>] = [:]
    private var saveWork: DispatchWorkItem?
    private var publishWork: DispatchWorkItem?
    private var timer: Timer?
    private var botWork: Task<Void, Never>?
    /// Called with the old and new pomodoro whenever it changes (to drive Keramik's screen checks).
    var onPomodoroChange: ((PomodoroState?, PomodoroState?) -> Void)?
    /// Extra context for chats, like the current focus session.
    private var hermes: HermesGateway?
    private static let hermesModel = ChatModelInfo(id: "hermes", name: "Hermes")
    var chatContext: () -> String = { "" }
    /// Does a task in the Mac's apps: what to do, its chat, what was said before, and what to call with each step.
    /// Nil while this Mac can't.
    var computer: ((String, UUID, String, @escaping (String) -> Void) async throws -> String)? {
        didSet { offerComputer() }
    }
    /// Keramik Hub's artifact API (replaced in tests).
    var artifactsAPI: () -> HubArtifactsAPI? = { HubSettings.configured ? HubArtifactsAPI() : nil }
    private var artifactDownloads: [UUID: Task<Data?, Never>] = [:]

    init(folder: URL? = nil) {
        let dir = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Googly")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        file = dir.appendingPathComponent("workspace.json")
        attachmentsFolder = dir.appendingPathComponent("attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: attachmentsFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? Data(contentsOf: file), let saved = try? WorkspaceCoding.decoder.decode(WorkspaceSnapshot.self, from: data) {
            snapshot = saved
        }
        // Answers that were streaming when Keramik quit can't continue.
        for t in snapshot.threads.indices {
            for m in snapshot.threads[t].messages.indices where snapshot.threads[t].messages[m].status == .streaming {
                snapshot.threads[t].messages[m].status = .stopped
            }
        }
        snapshot.pruneTombstones()
        if snapshot.defaultModel == nil { snapshot.defaultModel = ChatEngine.defaultModelID }
        if snapshot.models.isEmpty {
            let preferred = ChatEngine.defaultModelID
            let name = preferred == ChatEngine.hermesModelID ? "Hermes (Subscription)" : ChatEngine.displayName(preferred)
            snapshot.models = [ChatModelInfo(id: preferred, name: name)]
        }
    }

    func enableHermes(_ gateway: HermesGateway) {
        hermes = gateway
        if !snapshot.models.contains(Self.hermesModel) { snapshot.models.insert(Self.hermesModel, at: 0) }
        let migration = "workspaceHermesDefault"
        if !UserDefaults.standard.bool(forKey: migration), HubSettings.configured || HermesGateway.config() != nil {
            UserDefaults.standard.set(true, forKey: migration)
            if snapshot.defaultModel == ChatEngine.fallbackModel { snapshot.defaultModel = Self.hermesModel.id }
            for index in snapshot.threads.indices where !snapshot.threads[index].deleted &&
                snapshot.threads[index].model == ChatEngine.fallbackModel {
                snapshot.threads[index].model = Self.hermesModel.id
                snapshot.threads[index].updatedAt = max(Date(), snapshot.threads[index].updatedAt.addingTimeInterval(0.001))
            }
            save()
        }
        publishSoon()
    }

    func start() {
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        timer.tolerance = 0.2  // lets macOS batch wake-ups
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refreshModels()
        // A bot you make in Hermes shows up here a few minutes later.
        botWork = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshBots()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    // MARK: Listeners

    @discardableResult
    func listen(snapshot: @escaping (WorkspaceSnapshot) -> Void, delta: @escaping (ChatDelta) -> Void) -> UUID {
        let id = UUID()
        listeners[id] = (snapshot, delta)
        return id
    }

    func stopListening(_ id: UUID) { listeners[id] = nil }

    private func publishSoon() {
        publishWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            for l in self.listeners.values { l.snapshot(self.snapshot) }
        }
        publishWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func saveSoon() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func save() {
        guard let data = try? WorkspaceCoding.encoder.encode(snapshot) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func changed(pomodoroBefore: PomodoroState?) {
        saveSoon(); publishSoon()
        if pomodoroBefore != snapshot.pomodoro { onPomodoroChange?(pomodoroBefore, snapshot.pomodoro) }
    }

    // MARK: Changes

    /// Merges changes from any device. Models are owned by the Mac and never taken from clients.
    func apply(_ partial: WorkspaceSnapshot) {
        var incoming = partial
        incoming.models = []
        incoming.defaultModel = nil
        incoming.sorting = nil
        incoming.bots = nil
        incoming.meetings = nil
        let before = snapshot.pomodoro
        // Streaming answers belong to the Mac; a client's stale copy must not overwrite them.
        incoming.threads.removeAll { chats[$0.id] != nil && !$0.deleted }
        for thread in incoming.threads where thread.deleted { stop(thread.id) }
        if snapshot.merge(incoming) { changed(pomodoroBefore: before) }
    }

    /// Changes one task on the Mac's own account (sorting it, starting it, following it).
    func updateTodo(_ id: UUID, _ change: (inout TodoItem) -> Void) {
        guard let i = snapshot.todos.firstIndex(where: { $0.id == id }) else { return }
        var todo = snapshot.todos[i]
        change(&todo)
        guard todo != snapshot.todos[i] else { return }
        todo.updatedAt = max(Date(), todo.updatedAt.addingTimeInterval(0.001))
        snapshot.todos[i] = todo
        changed(pomodoroBefore: snapshot.pomodoro)
    }

    /// A better name for a chat, without moving it up in the list.
    func rename(_ id: UUID, to title: String) {
        guard let i = snapshot.threads.firstIndex(where: { $0.id == id && !$0.deleted }), chats[id] == nil,
              snapshot.threads[i].title != title else { return }
        snapshot.threads[i].title = title
        snapshot.threads[i].updatedAt = snapshot.threads[i].updatedAt.addingTimeInterval(0.001)
        changed(pomodoroBefore: snapshot.pomodoro)
    }

    func setSorting(_ sorting: TaskSorting) {
        guard snapshot.sorting != sorting else { return }
        snapshot.sorting = sorting
        publishSoon()
    }

    /// Asks for Hermes' bots; what it knew before stays while Hermes can't be reached.
    func refreshBots() async {
        guard let found = try? await hermes?.bots() else { return }
        setBots(found)
    }

    func setBots(_ bots: [HermesBot]) {
        let bots = bots.map { bot in
            var bot = bot
            bot.avatar = bot.avatar.flatMap { ImageTools.prepare($0, keepPNG: true, maxPixel: 96)?.data }
            return bot
        }
        guard snapshot.bots != bots else { return }
        snapshot.bots = bots
        saveSoon(); publishSoon()
    }

    func setMeetings(_ meetings: [MeetingNote]) {
        guard snapshot.meetings != meetings else { return }
        snapshot.meetings = meetings
        saveSoon(); publishSoon()
    }

    func setDefaultModel(_ model: String) {
        snapshot.defaultModel = model
        changed(pomodoroBefore: snapshot.pomodoro)
    }

    private func tick() {
        guard var pomodoro = snapshot.pomodoro else { return }
        let before = pomodoro
        if let record = pomodoro.advance(now: Date()) {
            snapshot.pomodoroLog = WorkspaceSnapshot.merged(snapshot.pomodoroLog, [record], \.updatedAt)
        }
        if pomodoro != before {
            snapshot.pomodoro = pomodoro
            changed(pomodoroBefore: before)
        }
    }

    func refreshModels() {
        Task { @MainActor in
            let models = await ChatEngine.models()
            guard !models.isEmpty else { return }
            let deduped = models.filter { $0.id != Self.hermesModel.id }
            snapshot.models = (hermes == nil && !models.contains(where: { $0.id == Self.hermesModel.id }))
                ? models
                : [Self.hermesModel] + deduped
            let preferred = ChatEngine.defaultModelID
            if let current = snapshot.defaultModel, !snapshot.models.contains(where: { $0.id == current }) {
                snapshot.defaultModel = snapshot.models.first(where: { $0.id == preferred })?.id ?? snapshot.models.first?.id
            }
            offerComputer()
            publishSoon()
        }
    }

    private func offerComputer() {
        snapshot.models.removeAll { $0.id == ChatModelInfo.computer.id }
        if computer != nil { snapshot.models.append(.computer) }
        publishSoon()
    }

    // MARK: Chat

    /// Starts an answer. Returns the thread id, or throws a message to show. `background` work doesn't change the
    /// model for your next chat.
    @discardableResult
    func send(_ request: ChatRequest, background: Bool = false) throws -> UUID {
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !request.attachments.isEmpty else { throw ChatEngine.Failure.message("Schreib zuerst eine Nachricht.") }
        let now = Date()
        let model = request.model ?? snapshot.defaultModel ?? ChatEngine.fallbackModel
        let useHermes = HermesBot.isHermes(model), bot = HermesBot.id(in: model)
        if useHermes {
            guard hermes != nil else { throw HermesGateway.HermesError.notConfigured }
            guard request.attachments.isEmpty else {
                throw ChatEngine.Failure.message("Der Hermes-Chat unterstützt hier Text. Wähle für Anhänge ein anderes Modell.")
            }
        }
        let useComputer = model == ChatModelInfo.computer.id
        if useComputer {
            guard computer != nil else { throw ChatEngine.Failure.message("Die Computersteuerung ist aus. Du findest sie auf dem Mac unter Einstellungen ▸ Allgemein.") }
            guard request.attachments.isEmpty else { throw ChatEngine.Failure.message("Aufgaben am Mac gehen nur ohne Anhang.") }
            guard !snapshot.threads.contains(where: { chats[$0.id] != nil && $0.model == model }) else {
                throw ChatEngine.Failure.message("Am Mac läuft schon eine Aufgabe. Stopp sie zuerst oder warte kurz.")
            }
        }
        var thread: ChatThread
        if let id = request.threadID, let existing = snapshot.threads.first(where: { $0.id == id && !$0.deleted }) {
            guard chats[id] == nil else { throw ChatEngine.Failure.message("Keramik antwortet in diesem Chat noch.") }
            thread = existing
        } else {
            thread = ChatThread(id: request.threadID ?? UUID(), title: ChatThread.title(from: text.isEmpty ? request.attachments.first?.name ?? "" : text),
                                model: model, now: now)
        }
        // Only attachments that really exist on this Mac.
        let attachments = request.attachments.filter { FileManager.default.fileExists(atPath: attachmentURL($0.id).path) }
        thread.model = model
        if useHermes, let options = request.hermesOptions { thread.hermesOptions = options }
        if let web = request.webSearch { thread.webSearch = web }
        thread.messages.append(ChatMessage(role: .user, text: text, attachments: attachments, now: now))
        let answer = ChatMessage(role: .assistant, text: "", model: model, status: .streaming, now: now.addingTimeInterval(0.001))
        thread.messages.append(answer)
        thread.updatedAt = now
        put(thread)
        // Working on the Mac or with a bot is something you pick each time, never the default for new chats.
        if snapshot.defaultModel != model, !useComputer, bot == nil, !background { snapshot.defaultModel = model }

        let input = ChatEngine.Input(messages: Array(thread.messages.dropLast()), model: model, webSearch: thread.webSearch,
                                     context: context(), attachmentData: { [folder = attachmentsFolder] id in
                                         try? Data(contentsOf: folder.appendingPathComponent(id.uuidString)) })
        let threadID = thread.id, messageID = answer.id
        let hermesOptions = thread.hermesOptions
        chats[threadID] = Task { @MainActor [weak self] in
            var lastSent = Date.distantPast
            var lastTool: HermesLiveTool?
            do {
                let publish: (String, HermesLiveTool?) -> Void = { text, liveTool in
                    guard let self, liveTool != lastTool || Date().timeIntervalSince(lastSent) > 0.06 else { return }
                    lastTool = liveTool
                    lastSent = Date()
                    self.updateAnswer(threadID, messageID) { $0.text = text }
                    let delta = ChatDelta(threadID: threadID, messageID: messageID, text: text, liveTool: liveTool)
                    for l in self.listeners.values { l.delta(delta) }
                }
                var final: String
                var produced: [ChatAttachment] = []
                if useHermes, let hermes = self?.hermes {
                    final = try await hermes.streamWorkspace(text, threadID: threadID, bot: bot, earlier: Array(input.messages.dropLast()), options: hermesOptions, onEvent: publish)
                    if let self { (final, produced) = await self.collectHermesAudio(in: final) }
                } else if useComputer, let computer = self?.computer {
                    let earlier = input.messages.dropLast().suffix(8).filter { !$0.text.isEmpty }
                        .map { ($0.role == .user ? "Nutzer: " : "Keramik: ") + $0.text }.joined(separator: "\n")
                    var log = StepLog()
                    final = try await computer(text, threadID, earlier) { step in
                        log.add(step)
                        lastSent = .distantPast  // steps are rare, and each one counts
                        publish(log.text, nil)
                    }
                } else {
                    final = try await ChatEngine.stream(input) { publish($0, nil) }
                }
                self?.finish(threadID, messageID) { [produced] in $0.text = final; $0.attachments = produced; $0.status = .done }
                for attachment in produced { _ = self?.prefetch(attachment) }
            } catch is CancellationError {
                self?.finish(threadID, messageID) { $0.status = .stopped }
            } catch let error as URLError where error.code == .cancelled {
                self?.finish(threadID, messageID) { $0.status = .stopped }
            } catch {
                self?.finish(threadID, messageID) { $0.status = .failed; $0.error = error.localizedDescription }
            }
        }
        return threadID
    }

    func stop(_ threadID: UUID) {
        chats[threadID]?.cancel()
    }

    /// Waits for the answer that's being written in a chat.
    func answer(in threadID: UUID) async -> ChatMessage? {
        await chats[threadID]?.value
        return snapshot.threads.first { $0.id == threadID }?.messages.last
    }

    /// The last few steps of a task on the Mac, for the answer while it's still running.
    struct StepLog {
        private var steps: [(text: String, count: Int)] = []

        mutating func add(_ step: String) {
            if let last = steps.last, last.text == step { steps[steps.count - 1].count += 1 }
            else { steps.append((step, 1)) }
        }

        var text: String {
            steps.suffix(5).map { $0.count > 1 ? "\($0.text) (\($0.count)×)" : $0.text }.joined(separator: "\n")
        }
    }

    private func context() -> String {
        var lines: [String] = []
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        lines.append("Jetzt: \(formatter.string(from: Date()))")
        let open = snapshot.visibleTodos.filter { !$0.done }.prefix(15)
        if !open.isEmpty {
            lines.append("Offene Aufgaben: " + open.map { $0.title + ($0.important ? " (wichtig)" : "") }.joined(separator: "; "))
        }
        if let p = snapshot.pomodoro, p.phase != .idle {
            lines.append("Pomodoro: \(p.phase.title)\(p.label.isEmpty ? "" : " – \(p.label)"), noch \(Int(p.remaining(at: Date()) / 60)) Min.")
        }
        let extra = chatContext()
        if !extra.isEmpty { lines.append(extra) }
        return lines.joined(separator: "\n")
    }

    private func put(_ thread: ChatThread) {
        if let i = snapshot.threads.firstIndex(where: { $0.id == thread.id }) { snapshot.threads[i] = thread }
        else { snapshot.threads.append(thread) }
        changed(pomodoroBefore: snapshot.pomodoro)
    }

    /// Updates the streaming text in memory only (deltas carry it to clients).
    private func updateAnswer(_ threadID: UUID, _ messageID: UUID, _ change: (inout ChatMessage) -> Void) {
        guard let t = snapshot.threads.firstIndex(where: { $0.id == threadID }),
              let m = snapshot.threads[t].messages.firstIndex(where: { $0.id == messageID }) else { return }
        change(&snapshot.threads[t].messages[m])
    }

    private func finish(_ threadID: UUID, _ messageID: UUID, _ change: (inout ChatMessage) -> Void) {
        chats[threadID] = nil
        guard let t = snapshot.threads.firstIndex(where: { $0.id == threadID }) else { return }
        if let m = snapshot.threads[t].messages.firstIndex(where: { $0.id == messageID }) { change(&snapshot.threads[t].messages[m]) }
        snapshot.threads[t].updatedAt = max(Date(), snapshot.threads[t].updatedAt.addingTimeInterval(0.001))
        changed(pomodoroBefore: snapshot.pomodoro)
    }

    // MARK: Attachments

    func attachmentURL(_ id: UUID) -> URL { attachmentsFolder.appendingPathComponent(id.uuidString) }

    func attachmentData(_ id: UUID) -> Data? { try? Data(contentsOf: attachmentURL(id)) }

    /// The attachment's bytes: from this Mac, or fetched once from Keramik Hub for files Hermes made on its server
    /// and kept here, so reopening the chat (on any device) doesn't need the server again.
    func loadAttachment(_ id: UUID) async -> Data? {
        if let data = attachmentData(id) { return data }
        guard let attachment = attachment(id), attachment.origin == .hermesHub else { return nil }
        return await prefetch(attachment).value
    }

    /// Hermes' answer with the audio files it mentions turned into attachments (metadata only; bytes follow).
    func collectHermesAudio(in reply: String) async -> (text: String, attachments: [ChatAttachment]) {
        let paths = HermesArtifacts.audioPaths(in: reply)
        guard !paths.isEmpty, let api = artifactsAPI() else { return (reply, []) }
        var attachments: [ChatAttachment] = []
        var shared: [String] = []
        var problems: [String] = []
        for path in paths {
            do {
                let attachment = try await api.share(path: path)
                if !attachments.contains(where: { $0.id == attachment.id }) { attachments.append(attachment) }
                shared.append(path)
            } catch {
                problems.append("\((path as NSString).lastPathComponent): \(error.localizedDescription)")
            }
        }
        var text = HermesArtifacts.removingMediaTags(from: reply, paths: shared)
        if !problems.isEmpty { text += "\n\n⚠︎ Audio nicht übernommen – " + problems.joined(separator: "; ") }
        return (text, attachments)
    }

    @discardableResult
    func prefetch(_ attachment: ChatAttachment) -> Task<Data?, Never> {
        if let running = artifactDownloads[attachment.id] { return running }
        let id = attachment.id, url = attachmentURL(id), api = artifactsAPI()
        let task = Task<Data?, Never> { @MainActor [weak self] in
            defer { self?.artifactDownloads[id] = nil }
            guard let api, let data = try? await api.download(id) else { return nil }
            try? data.write(to: url, options: .atomic)
            return data
        }
        artifactDownloads[id] = task
        return task
    }

    func attachment(_ id: UUID) -> ChatAttachment? {
        snapshot.threads.lazy.flatMap(\.messages).flatMap(\.attachments).first { $0.id == id }
    }

    /// Saves an uploaded file. Images are made model-friendly (JPEG/PNG, at most 2048 px) and get a thumbnail.
    func storeAttachment(_ data: Data, name: String, mime: String?) throws -> ChatAttachment {
        guard !data.isEmpty else { throw ChatEngine.Failure.message("Die Datei ist leer.") }
        guard data.count <= ChatAttachment.maxBytes else { throw ChatEngine.Failure.message("Dateien dürfen höchstens 10 MB groß sein.") }
        let cleanName = String((name as NSString).lastPathComponent.prefix(120)).isEmpty ? "Datei" : String((name as NSString).lastPathComponent.prefix(120))
        var mime = (mime?.isEmpty == false && mime != "application/octet-stream") ? mime! : ChatAttachment.mime(forName: cleanName)
        var bytes = data
        var thumbnail: String?
        if mime.hasPrefix("image/") {
            guard let prepared = ImageTools.prepare(data, keepPNG: mime == "image/png") else {
                throw ChatEngine.Failure.message("Das Bild konnte nicht gelesen werden.")
            }
            bytes = prepared.data; mime = prepared.mime
            thumbnail = ImageTools.thumbnail(data, maxPixel: 320)?.base64EncodedString()
        }
        let attachment = ChatAttachment(name: cleanName, mime: mime, size: bytes.count, thumbnail: thumbnail)
        try bytes.write(to: attachmentURL(attachment.id), options: .atomic)
        return attachment
    }
}

enum ImageTools {
    /// Re-encodes an image for the model: PNG stays PNG when small enough, everything else becomes JPEG.
    static func prepare(_ data: Data, keepPNG: Bool, maxPixel: Int = 2048) -> (data: Data, mime: String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        if keepPNG, max(w, h) <= maxPixel { return (data, "image/png") }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(maxPixel, max(w, h, 1))]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode(image, type: keepPNG ? .png : .jpeg).map { ($0, keepPNG ? "image/png" : "image/jpeg") }
    }

    static func thumbnail(_ data: Data, maxPixel: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode(image, type: .jpeg, quality: 0.7)
    }

    private static func encode(_ image: CGImage, type: UTType, quality: Double = 0.85) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
