import Foundation

/// Everything about one of Hermes' bots: the hub's answer to `GET /bots/{bot}`. A part Hermes couldn't give is nil.
public struct BotDetails: Codable, Equatable, Sendable {
    public struct Memory: Codable, Equatable, Sendable {
        /// What it noted for its work, and what it knows about you.
        public var notes: String
        public var user: String
        public var on: Bool
        /// Hermes only gives it this many characters.
        public var notes_limit: Int
        public var user_limit: Int
        /// A memory service that comes on top (e.g. honcho).
        public var provider: String?
    }
    public struct Skill: Codable, Equatable, Identifiable, Sendable {
        public var name: String
        public var about: String
        public var category: String?
        public var enabled: Bool
        public var uses: Int
        /// "agent": it wrote this one itself. "bundled": came with Hermes.
        public var origin: String?
        public var id: String { name }
    }
    public struct Tool: Codable, Equatable, Identifiable, Sendable {
        public var name: String
        public var label: String
        public var enabled: Bool
        /// False: something is still missing for it, usually a login.
        public var ready: Bool
        public var id: String { name }
    }
    public struct Server: Codable, Equatable, Identifiable, Sendable {
        public var name: String
        public var kind: String
        public var enabled: Bool
        public var id: String { name }
    }
    public struct Job: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var prompt: String
        /// As Hermes writes it: "0 7 * * *" or "every 120m".
        public var when: String
        public var enabled: Bool
        public var next: String?
        public var last: String?
        public var status: String?
        public var error: String?
    }
    public struct Usage: Codable, Equatable, Sendable {
        public var chats: Int
        public var calls: Int
        public var tokens: Int
    }

    public var id: String
    public var name: String
    public var about: String
    public var soul: String
    public var model: String?
    public var provider: String?
    public var memory: Memory
    /// Seconds between UTC and the clock its schedules go by.
    public var utc_offset: Int
    public var problem: String?
    public var skills: [Skill]?
    public var tools: [Tool]?
    public var servers: [Server]?
    public var usage: Usage?
    public var jobs: [Job]?
}

/// One chat a bot had, wherever that was.
public struct BotChat: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String?
    public var preview: String
    public var source: String
    public var messages: Int
    public var last: Double

    public var place: String {
        switch source {
        case "api_server": return "App"
        case "cron": return "Zeitplan"
        case "cli", "tui": return "Terminal"
        case "webui", "web", "dashboard": return "Hermes im Browser"
        case "whatsapp": return "WhatsApp"
        case "": return "Hermes"
        default: return source.prefix(1).uppercased() + source.dropFirst()
        }
    }
}

public struct BotChatMessage: Codable, Equatable, Sendable {
    public var role: String
    public var text: String
    public var tool: String?
    public var at: Double
}

extension BotDetails.Tool {
    /// What it's called and what it's good for, in German. A tool the app doesn't know keeps Hermes' name.
    public var words: (title: String, about: String) {
        switch name {
        case "web": return ("Websuche", "Sucht im Netz und liest Seiten.")
        case "browser": return ("Browser", "Klickt, tippt und liest auf Webseiten.")
        case "terminal": return ("Terminal", "Führt Befehle auf dem Rechner von Hermes aus.")
        case "file": return ("Dateien", "Liest und schreibt Dateien.")
        case "code_execution": return ("Programmieren", "Schreibt kleine Programme und lässt sie laufen.")
        case "vision": return ("Bilder ansehen", "Versteht Fotos und Screenshots.")
        case "video": return ("Videos ansehen", "Versteht, was in einem Video passiert.")
        case "image_gen": return ("Bilder erzeugen", "Malt Bilder nach deiner Beschreibung.")
        case "video_gen": return ("Videos erzeugen", "Macht kurze Videos.")
        case "x_search": return ("Suche auf X", "Findet Beiträge auf X.")
        case "tts": return ("Vorlesen", "Macht aus Text Sprache.")
        case "stt": return ("Zuhören", "Macht aus Sprache Text.")
        case "skills": return ("Skills", "Nutzt seine Skills und lernt neue.")
        case "todo": return ("Schritte planen", "Teilt große Aufgaben in kleine Schritte.")
        case "kanban": return ("Kanban", "Arbeitet mit anderen Bots an einer gemeinsamen Tafel.")
        case "memory": return ("Gedächtnis", "Merkt sich Dinge über einen Chat hinaus.")
        case "session_search": return ("Alte Chats", "Sucht in früheren Chats.")
        case "connections": return ("Verbundene Konten", "Nutzt Dienste, bei denen du Hermes angemeldet hast.")
        case "clarify": return ("Nachfragen", "Fragt dich, wenn etwas unklar ist.")
        case "delegation": return ("Aufgaben abgeben", "Lässt Teile von Helfern erledigen.")
        case "cronjob": return ("Zeitpläne", "Legt selbst Zeitpläne an.")
        case "computer_use": return ("Computer bedienen", "Klickt und tippt in Programmen.")
        case "a2a": return ("Andere Agenten", "Spricht mit Agenten außerhalb von Hermes.")
        case "mobile_device": return ("Handy", "Nutzt dein verbundenes Handy.")
        default: return (label, "")
        }
    }
}

/// When a bot does something by itself, in the few ways people need. Hermes gets it as a cron line on its own clock.
public struct BotSchedule: Equatable, Sendable {
    public enum Rhythm: String, CaseIterable, Identifiable, Sendable {
        case daily, weekdays, weekly, hourly
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .daily: return "Jeden Tag"
            case .weekdays: return "Montag bis Freitag"
            case .weekly: return "Einmal pro Woche"
            case .hourly: return "Jede Stunde"
            }
        }
    }

    public var rhythm: Rhythm
    public var hour: Int
    public var minute: Int
    /// 1 is Monday, 7 is Sunday.
    public var weekday: Int

    public init(rhythm: Rhythm = .daily, hour: Int = 8, minute: Int = 0, weekday: Int = 1) {
        self.rhythm = rhythm; self.hour = hour; self.minute = minute; self.weekday = weekday
    }

    public static let weekdayNames = ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag"]

    /// `ahead`: how many seconds Hermes' clock is ahead of yours.
    public func cron(ahead: Int = 0) -> String {
        let (time, days) = Self.moved(hour * 60 + minute, by: ahead)
        let clock = "\(time % 60) \(time / 60) * * "
        switch rhythm {
        case .hourly: return "\(time % 60) * * * *"
        case .daily: return clock + "*"
        case .weekdays: return clock + (days == 0 ? "1-5" : (1...5).map { String(Self.wrap($0 + days, 7)) }.joined(separator: ","))
        case .weekly: return clock + String(Self.wrap(weekday + days, 7))
        }
    }

    /// Nil if it's more than this app can show with its simple choices.
    public init?(cron: String, ahead: Int = 0) {
        let part = cron.split(separator: " ").map(String.init)
        guard part.count == 5, let minute = Int(part[0]), 0..<60 ~= minute, part[2] == "*", part[3] == "*" else { return nil }
        if part[1] == "*" {
            guard part[4] == "*" else { return nil }
            self.init(rhythm: .hourly, minute: Self.moved(minute, by: -ahead).time % 60)
            return
        }
        guard let hour = Int(part[1]), 0..<24 ~= hour else { return nil }
        let (time, shift) = Self.moved(hour * 60 + minute, by: -ahead)
        self.init(hour: time / 60, minute: time % 60)
        if part[4] == "*" { return }
        var days = Set<Int>()
        for piece in part[4].split(separator: ",") {
            let ends = piece.split(separator: "-").map { Int($0) }
            guard let first = ends.first ?? nil, let last = ends.last ?? nil, ends.count <= 2, 0...7 ~= first, first <= last, last <= 7 else { return nil }
            for day in first...last { days.insert(Self.wrap(day + shift, 7)) }
        }
        if days.count == 7 { return }
        if days == [1, 2, 3, 4, 5] { rhythm = .weekdays }
        else if days.count == 1, let day = days.first { rhythm = .weekly; weekday = day == 0 ? 7 : day }
        else { return nil }
    }

    public var text: String {
        let clock = String(format: "%02d:%02d", hour, minute)
        switch rhythm {
        case .daily: return "Jeden Tag um \(clock)"
        case .weekdays: return "Montag bis Freitag um \(clock)"
        case .weekly: return "Jeden \(Self.weekdayNames[min(max(weekday, 1), 7) - 1]) um \(clock)"
        case .hourly: return minute == 0 ? "Jede volle Stunde" : "Jede Stunde um Minute \(minute)"
        }
    }

    /// Hermes' own words for a schedule, in plain ones.
    public static func text(for when: String, ahead: Int = 0) -> String {
        if let schedule = BotSchedule(cron: when, ahead: ahead) { return schedule.text }
        if when.hasPrefix("every "), when.hasSuffix("m"), let minutes = Int(when.dropFirst(6).dropLast()), minutes > 0 {
            for (unit, one, many) in [(1440, "Jeden Tag", "Tage"), (60, "Jede Stunde", "Stunden"), (1, "Jede Minute", "Minuten")] where minutes % unit == 0 {
                return minutes == unit ? one : "Alle \(minutes / unit) \(many)"
            }
        }
        return when
    }

    /// Minutes after midnight on the other clock, and how many days that is off.
    private static func moved(_ minutes: Int, by seconds: Int) -> (time: Int, days: Int) {
        let total = minutes + seconds / 60, time = wrap(total, 1440)
        return (time, (total - time) / 1440)
    }

    private static func wrap(_ value: Int, _ size: Int) -> Int { (value % size + size) % size }
}

extension BotDetails {
    /// Hermes writes times like "2026-12-24T07:00:00.744391+01:00".
    public static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let plain = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: plain)
    }
}

/// What you changed on a bot's page but haven't saved yet.
public struct BotDraft: Equatable, Sendable {
    public var name, about, soul, notes, user: String
    public var model, provider: String?

    public init(_ bot: BotDetails) {
        name = bot.name; about = bot.about; soul = bot.soul; notes = bot.memory.notes; user = bot.memory.user
        model = bot.model; provider = bot.provider
    }

    /// Only what you changed goes to the hub, with the long texts as they were, so nothing the bot wrote meanwhile gets lost.
    public func changes(from bot: BotDetails) -> [String: Any] {
        let before = BotDraft(bot)
        var body: [String: Any] = [:], was: [String: String] = [:]
        if name != before.name { body["name"] = name }
        if about != before.about { body["about"] = about }
        for (key, text) in [("soul", \BotDraft.soul), ("notes", \.notes), ("user", \.user)] where self[keyPath: text] != before[keyPath: text] {
            body[key] = self[keyPath: text]
            was[key] = before[keyPath: text]
        }
        if let model, let provider, model != before.model || provider != before.provider { body["model"] = model; body["provider"] = provider }
        if !was.isEmpty { body["was"] = was }
        return body
    }

    /// The bot was read again: what you didn't touch follows it.
    public mutating func follow(from old: BotDetails, to new: BotDetails) {
        let before = BotDraft(old), now = BotDraft(new)
        for text in [\BotDraft.name, \.about, \.soul, \.notes, \.user] where self[keyPath: text] == before[keyPath: text] {
            self[keyPath: text] = now[keyPath: text]
        }
        if model == before.model, provider == before.provider { model = now.model; provider = now.provider }
    }
}
