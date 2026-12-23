import SwiftUI

struct FocusFaceHUD: View {
    @ObservedObject var focus: FocusClient
    @ObservedObject var link: MacLink
    @ObservedObject var live: LiveVoice
    var open: () -> Void
    var pair: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(focus.rest != nil ? "Pause ☕︎" : (focus.current.flatMap { $0.status == .ended ? nil : $0.task } ?? "Woran arbeiten wir?"))
                        .font(.fredoka(22)).lineLimit(2)
                    Text(status).font(.plexMono(10)).foregroundStyle(.white.opacity(0.65))
                    if focus.developerMode {
                        Text("Entwicklermodus · Uhr 4× · Prüfung alle 10 s")
                            .font(.plexMono(10)).foregroundStyle(.white.opacity(0.8))
                    }
                    if !feedback.isEmpty {
                        Text(feedback).font(.plexSans(12)).lineLimit(2).foregroundStyle(.white.opacity(0.85))
                    }
                    if live.state == .asking {
                        Capsule().fill(Color.white).frame(width: 20 + live.inputLevel * 100, height: 3)
                    }
                }.frame(maxWidth: 360, alignment: .leading)
                Spacer()
            }
            Spacer()
            HStack(alignment: .bottom, spacing: 12) {
                HStack(spacing: 2) {
                    if !link.connected {
                        icon("qrcode.viewfinder", label: "Mac koppeln", action: pair)
                    } else if focus.rest != nil {
                        icon("forward.end.fill", label: "Pause überspringen") { focus.command("focusSkipBreak") }
                    } else if let session = focus.current, session.status != .ended {
                        icon(session.status == .running ? "pause.fill" : "play.fill",
                             label: session.status == .running ? "Fokus pausieren" : "Fokus fortsetzen") {
                            focus.command(session.status == .running ? "focusPause" : "focusResume")
                        }.disabled(!focus.fresh)
                        icon("stop.fill", label: "Fokus beenden") { focus.command("focusEnd") }
                            .disabled(!focus.fresh)
                    }
                    icon("scope", label: "Fokus-Sessions", action: open)
                    Image(systemName: voiceIcon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(live.state == .asleep ? .white.opacity(0.35) : .white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.07)))
                        .padding(5)
                        .accessibilityLabel(voiceStatus)
                }
                Spacer(minLength: 24)
                Text(FocusSession.clock(countdown))
                    .font(.system(size: 76, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityLabel("Restzeit")
                    .accessibilityValue(FocusSession.clock(countdown))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 18)
    }
    private func icon(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(0.09)))
                .padding(5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
    private var countdown: Double {
        if let rest = focus.rest { return rest.remaining }
        return focus.current.flatMap { $0.status == .ended ? nil : $0.remaining } ?? focus.pomodoro.focusMinutes * 60
    }
    private var feedback: String { focus.nudgeText.isEmpty ? live.feedback : focus.nudgeText }
    private var voiceIcon: String {
        switch live.state {
        case .asleep: return "mic.slash"
        case .waking: return "arrow.triangle.2.circlepath"
        case .listening: return "ear"
        case .asking: return "mic.fill"
        case .thinking: return "ellipsis"
        case .speaking: return "bubble.left.fill"
        }
    }
    private var voiceStatus: String {
        switch live.state {
        case .asleep: return "Halte Keramik zum Sprechen"
        case .waking: return "Sprache verbindet"
        case .listening: return "Hört zu. Halte Keramik zum Fragen"
        case .asking: return "Nimmt deine Frage auf"
        case .thinking: return "Denkt nach"
        case .speaking: return "Antwortet"
        }
    }
    private var status: String {
        guard link.connected else { return "Koppel deinen Mac, um gemeinsam zu fokussieren" }
        if let rest = focus.rest { return "\(rest.title) · stand up, stretch, look away from the screen" }
        guard let session = focus.current, session.status != .ended else { return "Halte Keramik und sag eine Aufgabe" }
        guard focus.fresh else { return "Verbindung weg · die Prüfung pausiert" }
        if session.status == .paused { return "Pausiert" }
        guard let check = session.checks.last(where: { $0.activity != .paused }) else { return "Gemeinsam im Fokus" }
        switch check.activity {
        case .offTask: return "Abgelenkt · geschätzt \(check.probability.focusPercent)\(check.nudged ? " · angestupst" : "")"
        case .onTask: return "Bei der Sache"
        case .uncertain: return "Noch unsicher · prüft nochmal"
        default: return "Letzte Prüfung fehlt · versucht es nochmal"
        }
    }
}

struct FocusDashboard: View {
    @ObservedObject var focus: FocusClient
    @ObservedObject var link: MacLink
    @Environment(\.dismiss) private var dismiss
    @State private var task = ""
    @State private var minutes = 25.0
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Entwicklermodus", isOn: Binding(
                            get: { focus.developerMode },
                            set: { focus.command("focusDeveloperMode", developerMode: $0) }
                        )).disabled(!link.connected || !focus.fresh)
                            .accessibilityIdentifier("focusDeveloperMode")
                        Text("4× clock and a screen check every 10 real seconds. Repeated off-task checks nudge after about 20–30 real seconds, plus request time. Applies immediately; test sessions are labelled in history.")
                            .font(.plexSans(12)).foregroundStyle(.secondary)
                        if focus.developerMode {
                            Button("Anstupsen testen") { focus.command("focusTestNudge") }
                                .buttonStyle(.bordered).disabled(!link.connected || !focus.fresh)
                        }
                    }
                    if let finished = focus.current, finished.status == .ended {
                        Text("Schön fokussiert.").font(.fredoka(26))
                        FocusSummary(session: finished)
                            .padding(16).background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let session = focus.current, session.status != .ended {
                        FocusSummary(session: session)
                        Text(focus.fresh ? session.detail : "Verbindung weg. Verbinde dich, bevor du weitermachst.")
                            .font(.plexSans(13)).foregroundStyle(.secondary)
                        HStack {
                            Button(session.status == .running ? "Pause" : "Weiter") {
                                focus.command(session.status == .running ? "focusPause" : "focusResume")
                            }
                            Button("Fokus beenden") { focus.command("focusEnd") }
                        }.buttonStyle(.bordered).disabled(!link.connected || !focus.fresh)
                    } else {
                        Text("Gemeinsam geht Fokus leichter.").font(.fredoka(26))
                        Text("Halte Keramik und sag, woran du arbeitest, oder schreib es hier.").font(.plexSans(14))
                        TextField("Woran arbeiten wir?", text: $task).textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("focusTask")
                        Stepper("\(Int(minutes)) Minuten", value: $minutes, in: 1...240, step: 5)
                            .onAppear { minutes = focus.pomodoro.enabled ? focus.pomodoro.focusMinutes : 30 }
                            .onChange(of: focus.pomodoro.focusMinutes) { _, value in minutes = value }
                        Button("Fokus starten") { focus.command("focusStart", task: task, minutes: minutes) }
                            .buttonStyle(.borderedProminent).disabled(task.trimmingCharacters(in: .whitespaces).isEmpty || !link.connected)
                            .accessibilityIdentifier("startFocus")
                    }
                    if let rest = focus.rest {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(rest.title) · \(FocusSession.clock(rest.remaining))").font(.fredoka(24)).foregroundStyle(Color(hex: 0x5BE49B))
                            Text("Steh auf, beweg dich, trink was, schau in die Ferne. Keramik ruft dich zu Runde \(focus.completedRounds + 1) zurück.")
                                .font(.plexSans(13)).foregroundStyle(.secondary)
                            Button("Pause überspringen") { focus.command("focusSkipBreak") }.buttonStyle(.bordered)
                        }
                        .padding(16).background(Color(hex: 0x5BE49B).opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    }
                    PomodoroSettingsView(focus: focus).disabled(!link.connected)
                    if !focus.message.isEmpty { Text(focus.message).font(.plexSans(13)).foregroundStyle(.secondary) }
                    Text("Im Fokus schickt Keramik alle \(focus.developerMode ? 10 : 15) Sekunden den Mac-Bildschirm mit aktivem Fenster, Aufgabe, Zeit, Inaktivität und den letzten Ergebnissen an OpenAI. Kurze Abstecher sind okay. Stillsitzen gilt nicht als Ablenkung.")
                        .font(.plexSans(13)).foregroundStyle(.secondary)
                    Text("Auf dem Mac braucht das die Bildschirmaufnahme, für Sprache das Mikrofon. Keramik speichert keine Screenshots. Pause, Ende, Sperren, Ruhezustand oder Trennen stoppen die Aufnahme, weiter geht es nur von Hand. Bei OpenAI gelten die Datenschutzeinstellungen deines API-Kontos.")
                        .font(.plexSans(13)).foregroundStyle(.secondary)
                    Divider()
                    Text("Deine Fokus-Sessions").font(.fredoka(23))
                    if focus.history.isEmpty { Text("Hier erscheint dein erster Zeitverlauf, sobald du fertig bist.").foregroundStyle(.secondary) }
                    ForEach(focus.history) { session in
                        FocusSummary(session: session)
                            .padding(16).background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                    }
                }.padding(24)
            }.background(Color.black).navigationTitle("Fokus")
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Zurück zu Keramik") { dismiss() } } }
        }.preferredColorScheme(.dark).tint(Color(hex: Palette.blue2))
    }
}

private struct FocusSummary: View {
    let session: FocusSession
    private struct Inspection: Identifiable { let id: String }
    @State private var inspection: Inspection?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(session.task).font(.fredoka(22))
            if session.usedDeveloperMode == true {
                Text("Entwicklertest · \(FocusSession.clock(session.realActiveElapsed)) echte aktive Zeit · der Verlauf nutzt die Fokus-Uhr")
                    .font(.plexMono(11)).foregroundStyle(.secondary)
            }
            Text("\(session.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(FocusSession.clock(session.elapsed)) active")
                .font(.plexMono(11)).foregroundStyle(.secondary)
            if let activity = session.activity {
                Text("ActivityWatch: \(ActivitySummary.duration(activity.activeSeconds)) an Tastatur und Maus, \(ActivitySummary.duration(activity.afkSeconds)) weg"
                     + (activity.apps.isEmpty ? "" : " · " + activity.apps.prefix(3).map { "\($0.name) \(ActivitySummary.duration($0.seconds))" }.joined(separator: ", ")))
                    .font(.plexMono(11)).foregroundStyle(.secondary)
            }
            Button { inspect("all") } label: {
                FocusTimeline(session: session).frame(height: 40)
            }.buttonStyle(.plain).accessibilityLabel("Fokus-Prüfungen ansehen")
            HStack(spacing: 16) {
                legend("Bei der Sache", .green, category: "on_task")
                legend("Abgelenkt", Color(hex: 0xEBAC73), category: "off_task")
                legend("Unklar", .gray, category: "uncertain")
            }.font(.plexSans(11))
            Text("Tipp auf eine Kategorie, um ihre Prüfungen zu sehen. Grau enthält auch ungeprüfte Zeit. Pausen zählen nicht.")
                .font(.plexSans(11)).foregroundStyle(.secondary)
        }
        .sheet(item: $inspection) { selection in FocusCheckList(session: session, category: selection.id) }
    }
    private func inspect(_ category: String) {
        inspection = Inspection(id: category)
    }
    private func legend(_ name: String, _ color: Color, category: String) -> some View {
        Button { inspect(category) } label: {
            HStack(spacing: 5) { Rectangle().fill(color).frame(width: 9, height: 9); Text(name) }
                .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Prüfungen „\(name)“ ansehen")
    }
}

private struct FocusCheckList: View {
    let session: FocusSession
    @State var category: String
    @Environment(\.dismiss) private var dismiss
    private var checks: [FocusCheck] {
        session.checks.reversed().filter {
            if $0.activity == .paused { return false }
            if category == "all" { return true }
            if category == "uncertain" { return [.uncertain, .unavailable].contains($0.activity) }
            return $0.activity.rawValue == category
        }
    }
    private var distractions: [(label: String, count: Int)] {
        let labels = checks.map { $0.distractionLabel ?? "Keine Details gespeichert" }
        return Dictionary(grouping: labels, by: { $0 })
            .map { (label: $0.key, count: $0.value.count) }
            .sorted { $0.count == $1.count ? $0.label < $1.label : $0.count > $1.count }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Show checks", selection: $category) {
                        Text("Alle").tag("all")
                        Text("Bei der Sache").tag("on_task")
                        Text("Abgelenkt").tag("off_task")
                        Text("Unklar").tag("uncertain")
                    }.pickerStyle(.segmented)
                    Text("Jede Prüfung ist eine Momentaufnahme. Der Entwicklermodus prüft alle 10 Sekunden mit vierfacher Uhr. Wahrscheinlichkeiten und Sicherheit sind getrennte Schätzungen des Modells, keine Garantien.")
                        .font(.plexSans(13)).foregroundStyle(.secondary)
                }
                if category == "off_task", !checks.isEmpty {
                    Section("Ablenkungen") {
                        ForEach(distractions, id: \.label) { distraction in
                            LabeledContent(distraction.label, value: distraction.count == 1 ? "1 check" : "\(distraction.count) checks")
                        }
                    }
                }
                Section("Neueste zuerst") {
                    if checks.isEmpty {
                        Text("In dieser Kategorie gibt es noch keine Prüfungen. Für ungeprüfte Zeit gibt es keine Schätzung.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(checks) { check in
                        NavigationLink {
                            FocusCheckDetail(check: check)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(check.activity.focusName).font(.fredoka(20))
                                    Spacer()
                                    Text(FocusSession.clock(check.elapsed)).font(.plexMono(12))
                                }
                                if let distraction = check.distractionLabel {
                                    Text(distraction).font(.plexSans(13))
                                }
                                if let estimate = check.estimate(for: check.activity) {
                                    Text("Wahrscheinlichkeit \(estimate.focusPercent) · Sicherheit \(check.confidence.focusPercent)")
                                        .font(.plexSans(12)).foregroundStyle(.secondary)
                                } else if check.activity == .unavailable {
                                    Text("Prüfung fehlt oder ist veraltet · keine gültige Schätzung")
                                        .font(.plexSans(12)).foregroundStyle(.secondary)
                                } else {
                                    Text("Wahrscheinlichkeit nicht gespeichert · Sicherheit \(check.confidence.focusPercent)")
                                        .font(.plexSans(12)).foregroundStyle(.secondary)
                                }
                            }.padding(.vertical, 4)
                        }
                    }
                }
            }.navigationTitle("Fokus-Prüfungen")
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Fertig") { dismiss() } } }
        }.preferredColorScheme(.dark)
    }
}

private struct FocusCheckDetail: View {
    let check: FocusCheck
    var body: some View {
        List {
            Section {
                LabeledContent("Observation", value: check.activity.focusName)
                LabeledContent("Active session time", value: FocusSession.clock(check.elapsed))
                if check.activity == .offTask {
                    LabeledContent("Ablenkung", value: check.distractionLabel ?? "Keine Details gespeichert")
                }
            }
            if check.activity == .unavailable {
                Text("Diese Prüfung schlug fehl oder kam zu spät. Sie hat keine gültige Schätzung und zählt nicht fürs Anstupsen.")
            } else {
                Section("Wahrscheinlichkeiten") {
                    ForEach([FocusActivity.onTask, .offTask, .uncertain], id: \.rawValue) { category in
                        LabeledContent(category.focusName, value: check.estimate(for: category)?.focusPercent ?? "Nicht gespeichert")
                    }
                }
                Section("Sicherheit der Entscheidung") {
                    LabeledContent("Overall confidence", value: check.confidence.focusPercent)
                    Text("Die Sicherheit meldet die API getrennt. Sie ist nicht die Wahrscheinlichkeit einer Kategorie.")
                        .font(.plexSans(13)).foregroundStyle(.secondary)
                }
                if check.probabilities == nil {
                    Text("Diese ältere Prüfung hat nur die Wahrscheinlichkeit für „Abgelenkt“ und die Sicherheit gespeichert.")
                        .foregroundStyle(.secondary)
                }
                if check.nudged { Label("Danach hat Keramik dich sanft angestupst", systemImage: "bubble.left") }
            }
        }.navigationTitle("Details der Prüfung")
    }
}

private extension FocusActivity {
    var focusName: String {
        switch self {
        case .onTask: return "Bei der Sache"
        case .offTask: return "Abgelenkt"
        case .uncertain: return "Unklar"
        case .unavailable: return "Fehlt"
        case .paused: return "Pausiert"
        }
    }
}

private extension Double {
    var focusPercent: String { formatted(.percent.precision(.fractionLength(0...1))) }
}

struct FocusTimeline: View {
    let session: FocusSession
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.gray.opacity(0.35)))
            let total = max(1, session.status == .ended ? session.elapsed : session.duration)
            for check in session.checks where [.onTask, .offTask].contains(check.activity) {
                let span = check.sampleDuration ?? 30
                let start = max(0, check.elapsed - span)
                let rect = CGRect(x: start / total * size.width, y: 0,
                                  width: min(span, check.elapsed) / total * size.width, height: size.height)
                context.fill(Path(rect), with: .color(check.activity == .onTask ? .green : Color(hex: 0xEBAC73)))
            }
        }.overlay(Rectangle().stroke(.white.opacity(0.3), lineWidth: 1))
            .accessibilityLabel("Fokusverlauf: grün bei der Sache, pfirsich abgelenkt, grau unklar")
    }
}

/// Pomodoro rhythm on the phone: on/off, lengths, presets and auto-start switches. Saved on the Mac.
private struct PomodoroSettingsView: View {
    @ObservedObject var focus: FocusClient

    var body: some View {
        let p = focus.pomodoro
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Pomodoro").font(.fredoka(22))
                Spacer()
                Toggle("Pomodoro", isOn: binding(\.enabled)).labelsHidden()
            }
            Text(p.enabled ? "Nach jeder Fokusrunde schickt Keramik dich in die Pause, nach \(p.roundsBeforeLongBreak) Runden in eine lange. Als Nächstes kommt Runde \(focus.completedRounds + 1)."
                           : "Aus: Fokus-Sessions enden einfach, ohne Pausen.")
                .font(.plexSans(12)).foregroundStyle(.secondary)
            if p.enabled {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(PomodoroRhythm.presets, id: \.name) { preset in
                            Button(preset.name) {
                                var s = preset.settings
                                s.autoStartBreaks = p.autoStartBreaks; s.autoStartFocus = p.autoStartFocus
                                focus.setPomodoro(s)
                            }
                            .buttonStyle(.bordered)
                            .tint(p.sameRhythm(preset.settings) ? Color(hex: Palette.blue1) : .gray)
                        }
                    }
                }
                Stepper("Fokus: \(Int(p.focusMinutes)) Min.", value: number(\.focusMinutes), in: 1...240, step: 5)
                Stepper("Pause: \(Int(p.shortBreakMinutes)) Min.", value: number(\.shortBreakMinutes), in: 1...60)
                Stepper("Lange Pause: \(Int(p.longBreakMinutes)) Min.", value: number(\.longBreakMinutes), in: 1...120, step: 5)
                Stepper("Lange Pause nach \(p.roundsBeforeLongBreak) Runden", value: Binding(
                    get: { p.roundsBeforeLongBreak }, set: { var s = p; s.roundsBeforeLongBreak = $0; focus.setPomodoro(s) }), in: 1...12)
                Toggle("Pausen automatisch starten", isOn: binding(\.autoStartBreaks))
                Toggle("Nächste Runde automatisch starten", isOn: binding(\.autoStartFocus))
                if focus.rest == nil, focus.current.map({ $0.status != .ended }) == true {
                    Button("Jetzt Pause machen") { focus.command("focusBreak") }.buttonStyle(.bordered)
                }
            }
        }
        .font(.plexSans(14))
        .padding(16).background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private func binding(_ key: WritableKeyPath<PomodoroRhythm, Bool>) -> Binding<Bool> {
        Binding(get: { focus.pomodoro[keyPath: key] }, set: { var s = focus.pomodoro; s[keyPath: key] = $0; focus.setPomodoro(s) })
    }

    private func number(_ key: WritableKeyPath<PomodoroRhythm, Double>) -> Binding<Double> {
        Binding(get: { focus.pomodoro[keyPath: key] }, set: { var s = focus.pomodoro; s[keyPath: key] = $0; focus.setPomodoro(s) })
    }
}
