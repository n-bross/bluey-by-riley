import SwiftUI

/// The iPhone's notes: your own, and a folder with what your meetings left behind.
struct PhoneNotesView: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var ui: WorkspaceUI
    @ObservedObject var voice: SessionStore
    @State private var open: Place?

    private enum Place: Hashable { case note(UUID, new: Bool), meetings }

    private var notes: [NoteItem] { model.snapshot.visibleNotes.filter { ui.matches($0.title, $0.body) } }
    private var meetingCount: Int { (model.snapshot.meetings?.count ?? 0) + voice.sessions.count }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                T3Header(title: "Notizen", openDrawer: { ui.menu = true }) {
                    T3IconButton(symbol: "square.and.pencil", label: "Neue Notiz", prominent: true) {
                        ui.endSearch()
                        open = .note(model.addNote(), new: true)
                    }
                }
                T3SearchField(text: $ui.search, placeholder: WorkspaceTab.notes.searchPrompt).padding(.bottom, 8)
                let notes = notes
                if notes.isEmpty && meetingCount == 0 {
                    WorkspaceEmptyState(title: ui.search.isEmpty ? "Noch keine Notizen" : "Nichts gefunden",
                                        subtitle: ui.search.isEmpty ? "Tippe oben auf den Stift." : "Versuch ein anderes Wort.", symbol: "note.text")
                } else {
                    List {
                        if meetingCount > 0 { folder }
                        ForEach(notes) { row($0) }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(T3.screen.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $open) { place in
                switch place {
                case .note(let id, let new): NoteEditor(model: model, huion: model.huion, id: id, focusTitle: new)
                case .meetings: MeetingsFolderView(model: model, voice: voice, search: ui.search)
                }
            }
        }
    }

    private var folder: some View {
        Button { open = .meetings } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder").font(.system(size: 16)).foregroundStyle(T3.primaryText).frame(width: 22)
                Text("Meetings").t3Text(.base, .medium)
                Spacer()
                Text("\(meetingCount)").t3Text(.sm, color: T3.foregroundSecondary)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(T3.iconMuted)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .phoneRow()
    }

    private func row(_ note: NoteItem) -> some View {
        Button { open = .note(note.id, new: false) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if note.pinned { Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Theme.yellow) }
                    if note.hasDrawing { Image(systemName: "scribble").font(.system(size: 11)).foregroundStyle(T3.primaryText) }
                    Text(note.displayTitle).t3Text(.base, .medium).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(T3Time.short(note.updatedAt)).t3Text(.xs, color: T3.foregroundTertiary)
                }
                Text(note.preview).t3Text(.sm, color: T3.foregroundSecondary).lineLimit(2)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .phoneRow()
        .swipeActions {
            Button(role: .destructive) { model.delete(note) } label: { Label("Löschen", systemImage: "trash") }
            Button { var n = note; n.pinned.toggle(); model.update(n) } label: { Label(note.pinned ? "Lösen" : "Anheften", systemImage: "pin") }
                .tint(T3.primary)
        }
    }
}

private extension View {
    func phoneRow() -> some View {
        listRowBackground(T3.screen).listRowSeparatorTint(T3.separator).listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
    }
}

/// Meetings recorded on the Mac, and what Keramik heard on this iPhone.
struct MeetingsFolderView: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var voice: SessionStore
    var search = ""

    private enum Entry: Identifiable {
        case meeting(MeetingNote), voice(KeramikSession)
        var id: UUID { switch self { case .meeting(let m): m.id; case .voice(let s): s.id } }
        var started: Date { switch self { case .meeting(let m): m.started; case .voice(let s): s.started } }
    }

    private var entries: [Entry] {
        let mac = (model.snapshot.meetings ?? []).filter { meeting in
            search.isEmpty || "\(meeting.title) \(meeting.notes) \(meeting.tasks.map(\.title).joined(separator: " "))".localizedCaseInsensitiveContains(search)
        }
        let phone = voice.sessions.filter { search.isEmpty || $0.exportText.localizedCaseInsensitiveContains(search) }
        return (mac.map(Entry.meeting) + phone.map(Entry.voice)).sorted { $0.started > $1.started }
    }

    var body: some View {
        let entries = entries
        Group {
            if entries.isEmpty {
                WorkspaceEmptyState(title: "Nichts gefunden", subtitle: "Versuch ein anderes Wort.", symbol: "folder")
            } else {
                List(entries) { entry in
                    switch entry {
                    case .meeting(let meeting):
                        NavigationLink { MeetingNoteView(model: model, meeting: meeting) } label: {
                            row(meeting.title, "waveform", meeting.started, "\(meeting.minutes) min" + Self.tasks(meeting))
                        }
                        .phoneRow()
                    case .voice(let session):
                        NavigationLink { SessionDetailView(store: voice, id: session.id) } label: {
                            row(session.summary, "iphone", session.started, session.id == voice.currentID ? "läuft gerade" : "Auf diesem iPhone")
                        }
                        .phoneRow()
                        .swipeActions { Button(role: .destructive) { voice.delete(session.id) } label: { Label("Löschen", systemImage: "trash") } }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(T3.screen.ignoresSafeArea())
        .navigationTitle("Meetings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
    }

    private static func tasks(_ meeting: MeetingNote) -> String {
        let open = meeting.tasks.filter { !$0.done }.count
        return open == 0 ? "" : " · \(open) \(open == 1 ? "Aufgabe" : "Aufgaben")"
    }

    private func row(_ title: String, _ symbol: String, _ started: Date, _ detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(T3.iconMuted).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).t3Text(.base, .medium).lineLimit(1)
                Text(MeetingNoteView.day(started) + " · " + detail).t3Text(.sm, color: T3.foregroundSecondary).lineLimit(1)
            }
        }
        .padding(.vertical, 8)
    }
}

/// One meeting: your notes and its tasks. The transcript is read from the Mac when it's there.
struct MeetingNoteView: View {
    @ObservedObject var model: WorkspaceModel
    let meeting: MeetingNote
    @State private var transcript: String?
    @State private var loading = false
    @State private var missing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(meeting.title).t3Text(.xl, .bold)
                    Text("\(Self.day(meeting.started)) · \(meeting.minutes) min").t3Text(.sm, color: T3.foregroundSecondary)
                }
                if !meeting.notes.isEmpty {
                    part("Notizen") { Text(meeting.notes).t3Text(.base).textSelection(.enabled) }
                }
                if !meeting.tasks.isEmpty {
                    part("Aufgaben") {
                        ForEach(Array(meeting.tasks.enumerated()), id: \.offset) { _, task in
                            Label(task.title, systemImage: task.done ? "checkmark.circle.fill" : "circle")
                                .t3Text(.base, color: task.done ? T3.foregroundSecondary : T3.foreground)
                        }
                    }
                }
                if meeting.transcribed > 0 { part("Transkript") { transcriptPart } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .background(T3.screen.ignoresSafeArea())
        .navigationTitle("Meeting")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
    }

    @ViewBuilder private var transcriptPart: some View {
        if let transcript {
            Text(transcript).t3Text(.sm).textSelection(.enabled)
        } else if model.connected {
            Button {
                loading = true
                Task {
                    transcript = await model.meetingTranscript?(meeting.id)
                    missing = transcript == nil
                    loading = false
                }
            } label: {
                HStack(spacing: 8) {
                    if loading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.down.doc") }
                    Text("Vom Mac laden")
                }
                .t3Text(.sm, .medium, color: T3.primaryText).frame(minHeight: 44)
            }
            .buttonStyle(.plain).disabled(loading)
            if missing { Text("Der Mac hat gerade nicht geantwortet.").t3Text(.sm, color: T3.foregroundSecondary) }
        } else {
            Text("Es liegt nur auf deinem Mac. Sobald er verbunden ist, kannst du es hier laden.").t3Text(.sm, color: T3.foregroundSecondary)
        }
    }

    private func part(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).t3Text(.xs2, .medium, color: T3.foregroundSecondary).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute().locale(Locale(identifier: "de_DE")))
    }
}
