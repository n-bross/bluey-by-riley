import SwiftUI

/// What Keramik heard on this iPhone: what was said in grey, your questions in blue, his replies beside his head.
struct SessionDetailView: View {
    @ObservedObject var store: SessionStore
    let id: UUID
    @State private var copied = false

    /// A prompt for an agent on the Mac that points it at this session's notes files.
    private func copyPrompt(_ session: KeramikSession) {
        let path = session.notesPath.map { p -> String in
            // Show the Mac path with ~ for the home folder.
            if let range = p.range(of: "/Documents/") { return "~" + p[range.lowerBound...] }
            return p
        } ?? "the notes folder in ~/Documents (the folder starting \(session.started.formatted(.iso8601.year().month().day())))"
        let prompt = """
        I recorded a meeting with my Keramik app on \(session.started.formatted(date: .complete, time: .shortened)). \
        The notes are on my Mac in \(path)

        - notes.md: the full transcript with timestamps and speaker labels (A, B, … per five-minute chunk), plus \
        my questions to Keramik, its replies and research reports. Start here.
        - session.json: the same data, structured.
        - audio/: the original recording in five-minute chunks.

        All my sessions are next to it, one folder per session (see README.md there). Read the notes, then help me \
        with: 
        """
        #if canImport(UIKit)
        UIPasteboard.general.string = prompt
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
    }

    private var session: KeramikSession? { store.sessions.first { $0.id == id } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let session { facts(session) }
                    ForEach(session?.displayEntries ?? []) { entry in
                        EntryView(entry: entry).id(entry.id)
                    }
                }
                .padding(16)
            }
            .onChange(of: session?.entries.count) { _, _ in
                if let last = session?.entries.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(session?.started.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Locale(identifier: "de_DE"))) ?? "Aufnahme")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbar {
            if let session {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ShareLink("Text teilen", item: session.exportText)
                        Button("Auftrag für einen Agenten kopieren", systemImage: "doc.on.doc") { copyPrompt(session) }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "square.and.arrow.up")
                    }
                    .accessibilityLabel(copied ? "Kopiert" : "Teilen")
                }
            }
        }
    }

    private func facts(_ session: KeramikSession) -> some View {
        let minutes = max(1, Int((session.duration / 60).rounded())), questions = session.questionCount, left = session.transcribing
        return Text("\(minutes) min · \(questions) \(questions == 1 ? "Frage" : "Fragen")"
                    + (left > 0 ? " · noch \(left) \(left == 1 ? "Abschnitt" : "Abschnitte") zu schreiben …" : ""))
            .font(.plexSans(13)).foregroundStyle(Theme.soft).padding(.bottom, 6)
    }
}

private struct EntryView: View {
    static func speakerColor(_ speaker: String?) -> Color {
        let colors: [UInt32] = [0x8FB3FF, 0x5BE49B, 0xFFB86B, 0xFF9AD0, 0xC79BFF, 0x6BE3E0]
        guard let first = speaker?.unicodeScalars.first?.value, speaker != "?" else { return Theme.soft }
        return Color(hex: colors[Int(first) % colors.count])
    }

    let entry: TranscriptEntry
    @State private var open = false

    var body: some View {
        switch entry.kind {
        case .transcript:
            HStack(alignment: .top, spacing: 10) {
                Text(entry.speaker.map { "Person \($0)" } ?? "Person")
                    .font(.plexMono(11).weight(.medium))
                    .foregroundStyle(Self.speakerColor(entry.speaker))
                    .frame(width: 78, alignment: .leading)
                    .padding(.top, 2)
                Text(entry.text)
                    .font(.plexSans(15))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(entry.time.formatted(date: .omitted, time: .shortened))
                    .font(.plexMono(10))
                    .foregroundStyle(Theme.soft.opacity(0.7))
                    .padding(.top, 3)
            }
        case .heard:
            Text(entry.text)
                .font(.plexSans(14))
                .foregroundStyle(Theme.soft)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
        case .asked:
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("Deine Frage")
                        .font(.plexMono(10))
                        .foregroundStyle(Theme.accentLight)
                    Text(entry.text)
                        .font(.plexSans(15).weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
        case .reply:
            HStack(alignment: .bottom, spacing: 8) {
                AppMark(size: 26)
                Text(entry.text)
                    .font(.plexSans(15))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                Spacer(minLength: 48)
            }
        case .codex:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.accentLight)
                    .padding(.top, 2)
                Text(entry.text)
                    .font(.plexMono(11))
                    .foregroundStyle(Theme.soft)
                    .lineLimit(4)
                Spacer(minLength: 40)
            }
            .padding(.leading, 36)
        case .report:
            let lines = entry.text.components(separatedBy: "\n\n")
            VStack(alignment: .leading, spacing: 8) {
                Button { withAnimation(.spring(duration: 0.3)) { open.toggle() } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text.magnifyingglass").foregroundStyle(Theme.accentLight)
                        Text(lines.first ?? "Recherche")
                            .font(.plexSans(15).weight(.semibold))
                            .foregroundStyle(Theme.text)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: open ? "chevron.up" : "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.soft)
                    }
                }
                .buttonStyle(.plain)
                Text(lines.dropFirst().joined(separator: "\n\n"))
                    .font(.plexSans(14))
                    .foregroundStyle(Theme.text)
                    .lineLimit(open ? nil : 3)
            }
            .padding(14)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line))
            .padding(.leading, 36)
        }
    }
}
