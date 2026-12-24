import Foundation

/// Audio files Hermes mentions in a reply. Hermes runs on another machine, so a path in its answer is only a
/// reference: Keramik asks Keramik Hub to share it (the hub decides whether that file may be shared at all)
/// and gets back an attachment with a stable id. Paths are never turned into URLs.
public enum HermesArtifacts {
    public static let audioExtensions = ["mp3", "m4a", "aac", "wav", "ogg", "opus", "flac"]

    private static let pattern: NSRegularExpression = {
        let ext = audioExtensions.joined(separator: "|")
        // An absolute POSIX path (not the tail of a relative one), optionally after Hermes' `MEDIA:` tag, optionally in backticks or quotes.
        // Components never contain `/`, so each slash has exactly one role and a non-matching path can't backtrack exponentially.
        return try! NSRegularExpression(pattern: #"(?:MEDIA:\s*)?(?<![\w.~-])(/(?:[^\s`'"<>()\[\]*/]+/)*[^\s`'"<>()\[\]*/]+\.(?:"# + ext + #"))(?![A-Za-z0-9])"#,
                                        options: [.caseInsensitive])
    }()

    /// Absolute paths of audio files in `text`, in order, without duplicates. At most `limit`.
    public static func audioPaths(in text: String, limit: Int = 4) -> [String] {
        var seen: [String] = []
        let range = NSRange(text.startIndex..., in: text)
        for match in pattern.matches(in: text, range: range) {
            guard let r = Range(match.range(at: 1), in: text) else { continue }
            let path = String(text[r])
            // Reject relative tricks early; the hub checks again with the real file system.
            guard !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }), !seen.contains(path) else { continue }
            seen.append(path)
            if seen.count == limit { break }
        }
        return seen
    }

    /// The reply without Hermes' `MEDIA:/path` lines for files that became attachments.
    public static func removingMediaTags(from text: String, paths: [String]) -> String {
        guard !paths.isEmpty else { return text }
        let lines = text.components(separatedBy: "\n").filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "[[audio_as_voice]]" { return false }
            guard trimmed.uppercased().hasPrefix("MEDIA:") else { return true }
            let rest = trimmed.dropFirst("MEDIA:".count).trimmingCharacters(in: .whitespaces)
            return !paths.contains(rest)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
