import Foundation

/// Read-only JSON views of the live and stored meetings, served by `WebServer` under `/api/meetings…`
/// (same token as the web app) and used by the `bluey-meetings` MCP server (`mcp/bluey_meetings_mcp.py`).
///
/// - `GET /api/meetings/status`
/// - `GET /api/meetings/live?since_seconds=N&last_n_segments=N`
/// - `GET /api/meetings?limit=N&query=q`
/// - `GET /api/meetings/<uuid or 8-char prefix>`
@available(macOS 15, *)
enum MeetingAPI {
    struct Snapshot {
        var live: MeetingSession?
        var recording: Bool
        var transcribing: Bool
        var error: String?
        var archive: [MeetingSession]
        var now = Date()
        var engine = Settings.shared.transcriptionProvider.rawValue
    }

    /// Answers one request. Nil = not a meetings path.
    static func respond(path: String, query: [String: String], snapshot s: Snapshot) -> (status: Int, body: [String: Any])? {
        guard path == "/api/meetings" || path.hasPrefix("/api/meetings/") else { return nil }
        switch path {
        case "/api/meetings/status":
            return (200, [
                "running": true,
                "recording": s.recording,
                "transcribing": s.transcribing,
                "engine": s.engine,
                "error": s.error as Any? ?? NSNull(),
                "meeting": s.live.map { meeting($0, recording: s.recording, now: s.now) } ?? NSNull(),
            ])
        case "/api/meetings/live":
            guard let live = s.live, s.recording else {
                return (200, ["recording": false, "meeting": NSNull(), "segments": [] as [Any]])
            }
            var list = segments(live)
            if let since = query["since_seconds"].flatMap(Double.init), since >= 0 {
                let cutoff = s.now.addingTimeInterval(-since)
                list = list.filter { ($0.time) >= cutoff }
            }
            if let last = query["last_n_segments"].flatMap(Int.init), last > 0 { list = Array(list.suffix(last)) }
            return (200, ["recording": true, "meeting": meeting(live, recording: true, now: s.now),
                          "segments": list.map { $0.json(start: live.started) }])
        case "/api/meetings":
            let limit = min(200, max(1, query["limit"].flatMap(Int.init) ?? 20))
            let q = (query["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let found = all(s).filter { item in
                q.isEmpty || item.displayTitle.localizedCaseInsensitiveContains(q)
                    || item.manualNotes.localizedCaseInsensitiveContains(q)
                    || item.transcript.localizedCaseInsensitiveContains(q)
            }
            return (200, ["meetings": found.prefix(limit).map {
                meeting($0, recording: s.recording && $0.id == s.live?.id, now: s.now)
            }])
        default:
            let id = String(path.dropFirst("/api/meetings/".count)).lowercased()
            guard id.count >= 8,
                  let item = all(s).first(where: { $0.id.uuidString.lowercased() == id || $0.shortTag == id }) else {
                return (404, ["error": "Meeting nicht gefunden"])
            }
            return (200, [
                "meeting": meeting(item, recording: s.recording && item.id == s.live?.id, now: s.now),
                "segments": segments(item).map { $0.json(start: item.started) },
                "notes": item.manualNotes,
                "tasks": item.tasks.map { ["title": $0.title, "details": $0.details, "done": $0.done] },
            ])
        }
    }

    /// The live meeting first (its in-memory copy is newest), then the archive, newest first.
    private static func all(_ s: Snapshot) -> [MeetingSession] {
        var list = s.archive.filter { $0.id != s.live?.id }
        if let live = s.live { list.insert(live, at: 0) }
        return list.sorted { $0.started > $1.started }
    }

    struct Segment {
        var time: Date
        var speaker: String
        var source: String
        var text: String
        var audioFile: String?

        func json(start: Date) -> [String: Any] {
            ["time": iso(time), "offsetSeconds": max(0, time.timeIntervalSince(start)).rounded(),
             "speaker": speaker, "source": source, "text": text, "audioFile": audioFile as Any? ?? NSNull()]
        }
    }

    static func segments(_ item: MeetingSession) -> [Segment] {
        var list: [Segment] = item.transcriptClips.map { clip in
            Segment(time: clip.started,
                    speaker: clip.source == .microphone ? "Du (Mikrofon)" : "Call (Mac-Audio)",
                    source: clip.source.rawValue,
                    text: clip.transcript ?? "",
                    audioFile: item.audioURL(for: clip).path)
        }
        list += item.drawings.compactMap { drawing in
            guard let text = drawing.ocrText, !text.isEmpty else { return nil }
            return Segment(time: drawing.timestamp, speaker: "Zeichnung", source: "drawing", text: text, audioFile: nil)
        }
        return list.sorted { $0.time < $1.time }
    }

    static func meeting(_ item: MeetingSession, recording: Bool, now: Date) -> [String: Any] {
        [
            "id": item.id.uuidString,
            "shortId": item.shortTag,
            "title": item.displayTitle,
            "started": iso(item.started),
            "ended": item.ended.map(iso) as Any? ?? NSNull(),
            "durationSeconds": item.trackedDuration(at: now).rounded(),
            "recording": recording,
            "segmentCount": item.transcriptClips.count,
            "taskCount": item.tasks.count,
            "folder": item.folder.path,
            "audioFolder": item.audioFolder.path,
        ]
    }

    private static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }
}
