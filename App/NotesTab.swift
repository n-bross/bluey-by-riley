import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

#if os(macOS)
/// The Mac's notes: the one picked in the sidebar, and what the Huion pen writes.
struct NotesTab: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var ui: WorkspaceUI
    @State private var showHuionPopover = false
    @State private var pinInput = ""
    /// The sidebar lists the notes, so the selection lives in the shared UI state.
    private var selected: UUID? { ui.selectedNote }
    private func open(_ id: UUID) { ui.openNote(id, new: true) }

    private var huionBar: some View {
        HuionSidebarBar(
            huion: model.huion,
            showPopover: $showHuionPopover,
            pinInput: $pinInput,
            onNewInkNote: { newInkNote() }
        )
    }

    private func newNote() {
        ui.endSearch()
        open(model.addNote())
    }

    private func newInkNote(paper: InkPaperStyle = .paper) {
        ui.endSearch()
        open(model.addNote(drawing: InkDrawing(paper: paper), source: "huion-live"))
    }

    private func consumePendingNoteSelection() {
        guard let pending = model.huion.pendingSelectNoteID else { return }
        model.huion.pendingSelectNoteID = nil
        ui.endSearch()
        open(pending)
    }

    var body: some View {
        detail
        .onChange(of: ui.composeCount) { _, _ in newNote() }
        .onAppear(perform: consumePendingNoteSelection)
        .onChange(of: model.huion.pendingSelectNoteID) { _, _ in consumePendingNoteSelection() }
        // Apple-Notes magic: touching the Huion pen when no note is open automatically starts a fresh ink note!
        .onChange(of: model.huion.liveSampleSeq) { _, _ in
            if selected == nil, model.huion.liveSample?.touching == true {
                newInkNote()
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = selected, model.note(id) != nil {
            VStack(spacing: 0) {
                NoteEditor(model: model, huion: model.huion, id: id, focusTitle: id == ui.newNote).id(id)
                if model.huion.isAvailable { huionBar.frame(maxWidth: MacChrome.contentWidth).padding(.bottom, 16) }
            }
        } else {
            VStack(spacing: 0) {
                WorkspacePaneHeader(title: "Notizen", leading: { EmptyView() }, actions: { EmptyView() })
                VStack(spacing: 14) {
                    WorkspaceEmptyState(
                        title: "Notizen",
                        subtitle: model.huion.isConnected
                            ? "Schreib einfach mit deinem Huion-Stift los oder wähle links eine Notiz."
                            : "Wähle links eine Notiz oder leg mit ⌘N eine neue an."
                    )
                    .frame(maxHeight: 280)
                    HStack(spacing: 10) {
                        Button("Neue Notiz", systemImage: "square.and.pencil", action: newNote).buttonStyle(.borderedProminent).tint(Theme.accent)
                        if model.huion.isAvailable {
                            Button("Handschrift-Notiz", systemImage: "pencil.and.scribble") { newInkNote() }
                        }
                    }
                    .controlSize(.large)
                    if model.huion.isAvailable { huionBar.frame(maxWidth: 420) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - Huion Sidebar Control Bar

private struct HuionSidebarBar: View {
    @ObservedObject var huion: HuionIntegration
    @Binding var showPopover: Bool
    @Binding var pinInput: String
    var onNewInkNote: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(huion.isSyncingOffline ? Theme.accentLight : (huion.isConnected ? Theme.green : Theme.soft.opacity(0.4)))
                    .frame(width: 7, height: 7)
                Text(huion.statusText)
                    .font(.ui(11).weight(.medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer()

                Button(action: onNewInkNote) {
                    Image(systemName: "pencil.and.scribble")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accentLight)
                .help("Neue Handschrift-Notiz")

                Button { huion.syncOffline?(nil) } label: {
                    if huion.isSyncingOffline {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 12))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.text)
                .disabled(huion.isSyncingOffline)
                .help("Offline-Seiten per Bluetooth vom Huion Note holen")

                Button { huion.openScreenAnnotator?() } label: {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.text)
                .help("Auf Bildschirm zeichnen (⌃⌥A)")

                Button { showPopover.toggle() } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.soft)
                .help("Huion-Einstellungen")
                .popover(isPresented: $showPopover) {
                    huionSettingsPopover
                }
            }

            if let started = huion.recordingStartedAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let elapsed = max(0, ctx.date.timeIntervalSince(started))
                    HStack(spacing: 6) {
                        Circle().fill(Theme.red).frame(width: 6, height: 6)
                        Text("\(huion.recordingLabel ?? "Aufnahme") · \(InkDrawing.formatVideoTime(elapsed))")
                            .font(.code(10).weight(.semibold))
                            .foregroundStyle(Theme.text)
                        Spacer()
                        if huion.recordingLabel == "Video-Timer" {
                            Button("Stopp") { huion.toggleVideoTimer?() }
                                .font(.ui(10).weight(.medium))
                                .buttonStyle(.plain)
                                .foregroundStyle(Theme.red)
                        } else if huion.openMeetingWindow != nil {
                            Button("Call") { huion.openMeetingWindow?() }
                                .font(.ui(10).weight(.medium))
                                .buttonStyle(.plain)
                                .foregroundStyle(Theme.accentLight)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }

            if let msg = huion.syncMessage, !msg.isEmpty {
                Text(msg)
                    .font(.ui(10))
                    .foregroundStyle(Theme.soft)
                    .lineLimit(2)
            }

            if huion.pinRequired {
                HStack(spacing: 6) {
                    SecureField("6-stellige PIN", text: $pinInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.code(11))
                    Button("OK") {
                        let p = pinInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        pinInput = ""
                        huion.syncOffline?(p)
                    }
                    .controlSize(.small)
                    .disabled(pinInput.count != 6)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    private var huionSettingsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Huion Note X10").font(.heading(17)).foregroundStyle(Theme.text)

            HStack {
                Text("USB:").foregroundStyle(Theme.soft)
                Text(huion.usbConnected ? "Verbunden (Live-Stift aktiv)" : "Nicht angeschlossen")
                    .foregroundStyle(huion.usbConnected ? Theme.green : Theme.soft)
            }
            .font(.ui(12))

            HStack(spacing: 8) {
                Button(huion.bleConnected ? "BLE trennen" : "Per Bluetooth verbinden") {
                    if huion.bleConnected { huion.disconnectBLE?() } else { huion.connectBLE?() }
                }
                .controlSize(.small)
                if huion.bleConnected {
                    Button("BLE Live-Stift") { huion.startBLELivePen?() }
                        .controlSize(.small)
                }
            }

            Picker("Notizbuch-Ausrichtung", selection: Binding(
                get: { huion.orientation },
                set: { huion.setOrientation?($0) }
            )) {
                ForEach(HuionProtocol.Orientation.allCases, id: \.self) { o in
                    Text(o.title).tag(o)
                }
            }
            .font(.ui(12))

            Toggle("Offline-Seiten nach Import vom Gerät löschen", isOn: Binding(
                get: { huion.deleteAfterSync },
                set: { huion.setDeleteAfterSync?($0) }
            ))
            .font(.ui(12))

            Divider()

            HStack(spacing: 8) {
                Button(huion.recordingStartedAt != nil && huion.recordingLabel == "Video-Timer" ? "Video-Timer stoppen" : "Video-Timer starten") {
                    huion.toggleVideoTimer?()
                }
                .controlSize(.small)
                if huion.openMeetingWindow != nil {
                    Button("Meetings …") {
                        showPopover = false
                        huion.openMeetingWindow?()
                    }
                    .controlSize(.small)
                }
            }

            HStack {
                Button("Offline-Seiten synchronisieren") {
                    showPopover = false
                    huion.syncOffline?(nil)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Spacer()
                Button("Ordner öffnen") {
                    showPopover = false
                    huion.openArchiveFolder?()
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}

#endif

extension NoteItem {
    /// One line under the title in a list.
    var preview: String {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = title.isEmpty ? text.split(separator: "\n").dropFirst().joined(separator: " ") : text.replacingOccurrences(of: "\n", with: " ")
        if !rest.isEmpty { return rest }
        if let d = drawing, !d.isEmpty { return "Handschrift (\(d.strokes.count) Striche)" }
        return "Kein weiterer Text"
    }
}

// MARK: - Integrated Text + Ink Note Editor

/// One note: typed text together with handwriting, saved while you write.
struct NoteEditor: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var huion: HuionIntegration
    let id: UUID
    let focusTitle: Bool

    @FocusState private var titleFocused: Bool
    @State private var title = ""
    @State private var text = ""
    @State private var drawing = InkDrawing()
    @State private var showCanvas = false
    @State private var loaded = false
    @State private var saveWork: DispatchWorkItem?
    @State private var ocrBusy = false
    @State private var feedback: String?
    @State private var extractedTodos: [String] = []

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            WorkspacePaneHeader(section: "Notizen", title: title.isEmpty ? "Neue Notiz" : title, leading: { EmptyView() }, actions: {
                HStack(spacing: 4) { actions }
            })
            page
                .padding(.horizontal, 20)
                .frame(maxWidth: MacChrome.contentWidth + 40)
                .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        #else
        page.padding(20).background(Theme.background)
        #endif
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 10) {
            topRow
            metaRow

            if let feedback {
                Text(feedback)
                    .font(.ui(12))
                    .foregroundStyle(Theme.accentLight)
            }

            if !extractedTodos.isEmpty {
                extractedTodosBanner
            }

            // Apple-Notes-style layout: seamless ink canvas + Markdown editor together!
            if showCanvas {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        InkCanvasView(
                            drawing: $drawing,
                            liveSample: huion.liveSample,
                            liveSampleSeq: huion.liveSampleSeq,
                            recordingOffsetProvider: { huion.currentRecordingOffset },
                            onStrokeCommitted: { scheduleSave() }
                        )
                        .frame(maxHeight: 540)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Notiztext / Transkription (Markdown)")
                                .font(.ui(11).weight(.medium))
                                .foregroundStyle(Theme.soft)
                            TextEditor(text: $text)
                                .font(.ui(14))
                                .scrollContentBackground(.hidden)
                                .foregroundStyle(Theme.text)
                                .frame(minHeight: 150)
                                .padding(10)
                                .background(Theme.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
                        }
                    }
                    .padding(.bottom, 12)
                }
            } else {
                TextEditor(text: $text)
                    .font(.ui(15))
                    .scrollContentBackground(.hidden)
                    .foregroundStyle(Theme.text)
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            load()
            if focusTitle && !showCanvas { titleFocused = true }
        }
        .onChange(of: title) { _, _ in scheduleSave() }
        .onChange(of: text) { _, _ in scheduleSave() }
        .onDisappear { saveWork?.perform() }
        // Auto-open the ink canvas the instant the user starts writing with the Huion pen!
        .onChange(of: huion.liveSampleSeq) { _, _ in
            if !showCanvas, huion.liveSample?.touching == true {
                showCanvas = true
            }
        }
        .onChange(of: model.note(id)?.updatedAt) { _, _ in
            guard saveWork == nil, let note = model.note(id) else { return }
            let noteDrawing = note.drawing ?? InkDrawing()
            if note.title != title || note.body != text || noteDrawing != drawing {
                title = note.title
                text = note.body
                drawing = noteDrawing
                if !noteDrawing.isEmpty { showCanvas = true }
            }
        }
    }

    private var topRow: some View {
        HStack(spacing: 10) {
            TextField("Titel", text: $title)
                .focused($titleFocused)
                .textFieldStyle(.plain)
                .font(.heading(26))
                .foregroundStyle(Theme.text)
            #if os(iOS)
            actions
            #endif
        }
    }

    @ViewBuilder private var actions: some View {
            // Toggle embedded Apple-Notes-style ink canvas
            Button {
                withAnimation(.snappy(duration: 0.2)) { showCanvas.toggle() }
            } label: {
                Label(showCanvas ? "Stift aktiv" : "Stift", systemImage: showCanvas ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
                    .font(.ui(12).weight(.medium))
                    .foregroundStyle(showCanvas ? Theme.text : Theme.soft)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(showCanvas ? Theme.cardStrong : Theme.card, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Handschrift-Zeichenfläche ein-/ausblenden")

            // AI Handwriting OCR -> Markdown + Todos
            if !drawing.isEmpty, huion.transcribeDrawing != nil {
                Button { runOCR() } label: {
                    HStack(spacing: 5) {
                        if ocrBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text("Handschrift → Text")
                    }
                    .font(.ui(12).weight(.medium))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.cardStrong, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(ocrBusy)
                .help("Handschrift mit KI in Text umwandeln")
            }

            // Export local SVG/PNG
            if !drawing.isEmpty, huion.exportDrawing != nil {
                Button { exportLocal() } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.soft)
                }
                .buttonStyle(.plain)
                .help("Als SVG & PNG lokal speichern (Notizordner ▸ Huion)")
            }

            if let note = model.note(id) {
                Button { var n = note; n.pinned.toggle(); model.update(n) } label: {
                    Image(systemName: note.pinned ? "pin.fill" : "pin")
                        .foregroundStyle(note.pinned ? Theme.yellow : Theme.soft)
                }
                .buttonStyle(.plain)
                .help(note.pinned ? "Lösen" : "Anheften")
                .accessibilityLabel(note.pinned ? "Lösen" : "Anheften")
            }
    }

    @ViewBuilder
    private var metaRow: some View {
        if let note = model.note(id) {
            HStack(spacing: 10) {
                Text("Geändert \(note.updatedAt.formatted(.relative(presentation: .named)))")
                if let src = note.source {
                    Text("·")
                    Text(src == "huion-offline" ? "Huion Offline-Sync" : src == "screen-annotation" ? "Bildschirm-Notiz" : "Huion Live")
                }
                if !drawing.isEmpty {
                    Text("· \(drawing.strokes.count) Striche")
                }
                if let range = drawing.videoTimeRange {
                    let startStr = InkDrawing.formatVideoTime(range.start)
                    let endStr = InkDrawing.formatVideoTime(range.end)
                    let label = abs(range.end - range.start) < 2 ? "Video \(startStr)" : "Video \(startStr)–\(endStr)"
                    Text("·")
                    Label(label, systemImage: "record.circle")
                        .foregroundStyle(Theme.red.opacity(0.92))
                }
            }
            .font(.ui(11))
            .foregroundStyle(Theme.soft)
        }
    }

    private var extractedTodosBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "checklist").foregroundStyle(Theme.green)
            Text("\(extractedTodos.count) Aufgabe\(extractedTodos.count == 1 ? "" : "n") in deiner Handschrift erkannt:")
                .font(.ui(12).weight(.medium))
                .foregroundStyle(Theme.text)
            Spacer()
            Button("Zu Aufgaben hinzufügen") {
                for todo in extractedTodos {
                    _ = model.addTodo(todo)
                }
                feedback = "\(extractedTodos.count) Aufgabe(n) hinzugefügt."
                extractedTodos = []
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            Button { extractedTodos = [] } label: {
                Image(systemName: "xmark").font(.system(size: 11)).foregroundStyle(Theme.soft)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.cardStrong, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func load() {
        guard !loaded, let note = model.note(id) else { return }
        title = note.title
        text = note.body
        drawing = note.drawing ?? InkDrawing()
        showCanvas = !drawing.isEmpty || note.source == "huion-live" || note.source == "huion-offline"
        loaded = true
    }

    private func scheduleSave() {
        guard loaded, let note = model.note(id) else { return }
        let nextDrawing: InkDrawing? = drawing.isEmpty ? nil : drawing
        guard note.title != title || note.body != text || note.drawing != nextDrawing else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem {
            saveWork = nil
            guard var n = model.note(id) else { return }
            n.title = title
            n.body = text
            n.drawing = drawing.isEmpty ? nil : drawing
            model.update(n)
            // If a meeting/video recording is active, snapshot timestamped drawings into the meeting timeline.
            if n.drawing != nil, huion.recordingStartedAt != nil {
                huion.onNoteDrawingUpdated?(n)
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func runOCR() {
        guard !ocrBusy, !drawing.isEmpty, let transcribe = huion.transcribeDrawing else { return }
        ocrBusy = true
        feedback = "Erkenne Handschrift…"
        let currentDrawing = drawing
        Task {
            defer { ocrBusy = false }
            do {
                let res = try await transcribe(currentDrawing)
                if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !res.title.isEmpty {
                    title = res.title
                }
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = res.markdown
                } else {
                    text = text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n---\n\n" + res.markdown
                }
                extractedTodos = res.todos
                saveWork?.perform()
                if var n = model.note(id) {
                    n.title = title
                    n.body = text
                    n.drawing = drawing.isEmpty ? nil : drawing
                    model.update(n)
                }
                feedback = "Handschrift erkannt."
            } catch {
                feedback = error.localizedDescription
            }
        }
    }

    private func exportLocal() {
        guard let export = huion.exportDrawing else { return }
        let name = title.isEmpty ? "huion-note" : title
        if let url = export(drawing, name) {
            feedback = "Gespeichert: \(url.lastPathComponent)"
        }
    }
}
