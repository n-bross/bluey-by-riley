import AppKit
import SwiftUI
import GooglyShared

/// Everything the settings window reads and changes. The app wires the actions in.
@MainActor
final class SettingsModel: ObservableObject {
    let settings = Settings.shared
    let focus: FocusCompanion
    let hermes: HermesGateway
    var tasks: TaskRouter?

    var applyNotchMode: () -> Void = {}
    var applyNotchEyes: () -> Void = {}
    var setAvatarWindow: (Bool) -> Void = { _ in }
    var registerShortcuts: () -> [ShortcutAction] = { [] }
    var pairPhone: () -> Void = {}
    var editPersonality: () -> Void = {}
    var allowComputerControl: () -> Void = {}
    var computerControlChanged: () -> Void = {}
    var activityRunning: () -> Bool = { false }
    var startActivityWatch: () -> Void = {}
    var servicesChanged: () -> Void = {}
    var openNotesFolder: () -> Void = {}
    var macTools: MacToolsController?
    /// "Keramik schaut mit" lives on the shared Pomodoro state; the app wires it in.
    var pomodoroWatchesScreen: (get: () -> Bool, set: (Bool) -> Void) = ({ false }, { _ in })

    @Published var section: SettingsSection = SettingsSection.demo ?? .general
    @Published var typeWhisperNote = ""
    @Published var mcpNote = ""

    @Published var recording: ShortcutAction?
    @Published var refused: Set<ShortcutAction> = []
    @Published var shortcutNote = ""
    @Published var hermesNote = ""
    @Published var keyNote = ""
    @Published var customLLMTestNote = ""
    @Published var journalNote = ""
    var journal: ActivityJournal?
    var sendHubToPhone: () -> String = { "" }
    @Published var hubNote = ""
    private var monitor: Any?

    init(focus: FocusCompanion, hermes: HermesGateway) {
        self.focus = focus; self.hermes = hermes
    }

    /// A binding that writes through and refreshes the window.
    func bind<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: get, set: { [weak self] value in set(value); self?.objectWillChange.send() })
    }

    var pomodoro: PomodoroRhythm { focus.pomodoro }

    func setPomodoro(_ p: PomodoroRhythm) { focus.setPomodoro(p); objectWillChange.send() }

    // MARK: Shortcut recording

    func record(_ action: ShortcutAction) {
        stopRecording(register: false)
        recording = action
        shortcutNote = "Drücke den neuen Kurzbefehl für „\(action.title)“. Esc bricht ab, ⌫ deaktiviert ihn."
        HotKeys.shared.unregisterAll()  // so pressing an existing combination doesn't trigger it
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let action = self.recording else { return event }
            switch Int(event.keyCode) {
            case 53: self.shortcutNote = ""                                  // Esc
            case 51, 117: ShortcutStore.set(action, nil); self.shortcutNote = "\(action.title) ist deaktiviert."  // ⌫ / ⌦
            default:
                guard let shortcut = Shortcut(event: event) else {
                    self.shortcutNote = "Verwende mindestens ⌃, ⌥, ⌘ oder eine Funktionstaste."
                    return nil
                }
                if let other = ShortcutStore.conflict(shortcut, except: action) {
                    ShortcutStore.set(other, nil)
                    self.shortcutNote = "\(shortcut.display) ist jetzt hier zugeordnet. „\(other.title)“ wurde deaktiviert."
                } else { self.shortcutNote = "\(action.title): \(shortcut.display)" }
                ShortcutStore.set(action, shortcut)
            }
            self.stopRecording(register: true)
            return nil
        }
    }

    func stopRecording(register: Bool = true) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording != nil || register {
            recording = nil
            refused = Set(registerShortcuts())
            if !refused.isEmpty { shortcutNote = "macOS hat diese Kurzbefehle abgelehnt: " + refused.map(\.title).joined(separator: ", ") + ". Möglicherweise verwendet eine andere App die Tastenkombination." }
        }
    }

    func resetShortcuts() {
        ShortcutStore.resetAll()
        stopRecording(register: true)
        shortcutNote = "Standardeinstellungen wiederhergestellt."
    }
}

final class SettingsWindowController {
    private var window: NSWindow?
    private let model: SettingsModel

    init(model: SettingsModel) { self.model = model }

    var windowNumber: Int { window?.windowNumber ?? 0 }

    /// Every settings entry point lands here, optionally on a specific section.
    @MainActor func show(section: SettingsSection? = nil) {
        if let section { model.section = section }
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(model: model))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Keramik · Einstellungen"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            WorkspaceWindow.integrateTitleBar(window)
            window.setContentSize(NSSize(width: 880, height: 660))
            window.contentMinSize = NSSize(width: 760, height: 520)
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("BlueySettings")
            if !window.setFrameUsingName("BlueySettings") { window.center() }
            self.window = window
        }
        model.objectWillChange.send()
        if CommandLine.arguments.contains("--in-back") { window?.orderBack(nil); return }  // see WorkspacePreview
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Views


/// The settings sections, in sidebar order. Each entry point can open one directly.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, notch, meetings, notes, ai, focus, macTools, shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "Allgemein"
        case .notch: return "Notch & Roboter"
        case .meetings: return "Meetings & Transkription"
        case .notes: return "Notizen & Sync"
        case .ai: return "Hermes, KI & MCP"
        case .focus: return "Fokus"
        case .macTools: return "Mac-Tools"
        case .shortcuts: return "Kurzbefehle & iPhone"
        }
    }

    var summary: String {
        switch self {
        case .general: return "Aussehen, Mauszeiger, Computersteuerung und Persönlichkeit."
        case .notch: return "Wie Keramik in der Notch und auf dem Bildschirm erscheint."
        case .meetings: return "Aufnahme, Audio-Sicherung und welche Engine transkribiert."
        case .notes: return "Keramik Hub, Tagesjournal und Notizordner."
        case .ai: return "Hermes, Sprachdienste, KI-Modelle, Schlüssel und der Meetings-MCP-Server."
        case .focus: return "Ein Pomodoro-Rhythmus für den Pomodoro-Tab, die Notch und Keramiks Fokus-Sessions."
        case .macTools: return "Mikrofon und Teams per Kurzbefehl stummschalten."
        case .shortcuts: return "Globale Tastenkürzel und die Kopplung mit dem iPhone."
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .notch: return "macbook"
        case .meetings: return "waveform"
        case .notes: return "note.text"
        case .ai: return "sparkles"
        case .focus: return "timer"
        case .macTools: return "mic.slash"
        case .shortcuts: return "command"
        }
    }

    /// GOOGLY_DEMO_SETTINGS=<rawValue> opens a section directly (for screenshots).
    static var demo: SettingsSection? {
        ProcessInfo.processInfo.environment["GOOGLY_DEMO_SETTINGS"].flatMap(SettingsSection.init(rawValue:))
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Theme.line).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                WorkspacePaneHeader(section: "Einstellungen", title: model.section.title, leading: { EmptyView() }, actions: { EmptyView() })
                pane
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: MacChrome.contentWidth + 40)
                    .frame(maxWidth: .infinity)
                    .id(model.section)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.background)
        }
        .frame(minWidth: 760, minHeight: 520)
        .ignoresSafeArea(edges: .top)
        .tint(Theme.accentLight)
        .onDisappear { model.stopRecording(register: model.recording != nil) }
    }

    @ViewBuilder private var pane: some View {
        switch model.section {
        case .general: GeneralPane(model: model)
        case .notch: NotchPane(model: model)
        case .meetings: MeetingsPane(model: model)
        case .notes: NotesSyncPane(model: model)
        case .ai: AIPane(model: model)
        case .focus: FocusPane(model: model)
        case .macTools:
            if let tools = model.macTools {
                MacToolsPane(tools: tools, openShortcuts: { model.section = .shortcuts })
            } else {
                Form { Text("Mac-Tools sind nur in der Keramik-App verfügbar.").foregroundStyle(.secondary) }
            }
        case .shortcuts: ShortcutsPane(model: model)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(SettingsSection.allCases) { section in
                let selected = model.section == section
                SidebarRow(selected: selected) { model.section = section } content: {
                    HStack(spacing: 10) {
                        Image(systemName: section.icon).font(.system(size: 13)).foregroundStyle(selected ? Theme.text : Theme.soft).frame(width: 18)
                        Text(section.title).font(.ui(13.5).weight(selected ? .medium : .regular)).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 34)
                }
                .help(section.summary)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.top, MacChrome.barHeight + 4)  // clears the traffic lights
        .frame(width: 232)
        .background(Theme.panel)
    }
}

private extension View {
    /// The small explanation under a section, aligned with its rows.
    func settingsFootnote() -> some View {
        font(.ui(12)).foregroundStyle(Theme.soft).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GeneralPane: View {
    @ObservedObject var model: SettingsModel
    private var s: Settings { model.settings }

    var body: some View {
        Form {
            Section("Aussehen") {
                Picker("Erscheinungsbild", selection: model.bind({ s.appearance }, { s.appearance = $0; $0.apply() })) {
                    ForEach(AppAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section("Mauszeiger") {
                Picker("Größe", selection: model.bind({ Int(s.cursorSize) }, { s.cursorSize = Double($0) })) {
                    Text("Klein").tag(48); Text("Mittel").tag(72); Text("Groß").tag(96); Text("Sehr groß").tag(120)
                }
                .pickerStyle(.segmented)
                Toggle("Mauszeiger anzeigen", isOn: model.bind({ s.showCursor }, { s.showCursor = $0 }))
            }
            Section {
                Toggle("Keramik darf auf Anfrage klicken, tippen und Apps öffnen", isOn: model.bind({ s.computerControl }, { s.computerControl = $0; model.computerControlChanged() }))
                if s.computerControl && !ComputerControl.isTrusted {
                    HStack {
                        Label("Bedienungshilfen müssen freigegeben sein", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Spacer()
                        Button("Freigeben …", action: model.allowComputerControl)
                    }
                }
                if s.computerControl {
                    LabeledContent("Aufgaben im Hintergrund") {
                        if ComputerUse.isInstalled {
                            Label("Bereit", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.green)
                        } else if !ComputerUse.driverInstalled {
                            Link("CuaDriver laden …", destination: ComputerUse.downloadPage)
                        } else {
                            Text("Codex fehlt").foregroundStyle(Theme.soft)
                        }
                    }
                }
            } header: { Text("Computersteuerung") } footer: {
                Text("Schalte im Chat „Am Mac“ ein oder sag es Keramik: Er arbeitet dann mit CuaDriver und deinem ChatGPT-Abo in deinen Apps, ohne Maus und Fenster zu übernehmen. Was er dort liest, geht an OpenAI. Passwort-Apps, Terminals und Systemeinstellungen sind gesperrt. \(ShortcutStore.get(.stop)?.display ?? "„Aktionen stoppen“ im Menü") stoppt sofort.")
                    .settingsFootnote()
            }
            Section("Persönlichkeit") {
                Button("Persönlichkeit bearbeiten …", action: model.editPersonality)
            }
        }
    }
}

private struct NotchPane: View {
    @ObservedObject var model: SettingsModel
    private var s: Settings { model.settings }

    var body: some View {
        Form {
            Section {
                Toggle("Keramik in der Notch (auch ohne iPhone)", isOn: model.bind({ s.notchMode }, { s.notchMode = $0; model.applyNotchMode() }))
                Toggle(isOn: model.bind({ s.showNotchEyes }, { s.showNotchEyes = $0; model.applyNotchEyes() })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Notch-Augen anzeigen")
                        Text("Aus entfernt das Overlay ganz und stoppt seine Timer. Keramik bleibt über Menü und Kurzbefehle erreichbar.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("Notch") }
            Section("Roboter") {
                Toggle("Keramik auf dem Schreibtisch zeigen", isOn: model.bind({ s.showAvatarWindow }, { s.showAvatarWindow = $0; model.setAvatarWindow($0) }))
                Toggle("Augen folgen dem Mauszeiger im Leerlauf", isOn: model.bind({ s.followMouse }, { s.followMouse = $0 }))
            }
        }
    }
}

private struct ShortcutsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("iPhone") {
                HStack {
                    Text("Position des iPhones")
                    Spacer()
                    Picker("", selection: model.bind({ Int((model.settings.phonePosition * 100).rounded()) }, { model.settings.phonePosition = Double($0) / 100 })) {
                        Text("Links").tag(20); Text("Mitte").tag(50); Text("Rechts").tag(80)
                    }
                    .pickerStyle(.segmented).frame(width: 220).labelsHidden()
                }
                Button("iPhone koppeln (QR) …", action: model.pairPhone)
            }
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.title)
                            Text(action.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.refused.contains(action) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                .help("macOS akzeptiert diese Tastenkombination nicht. Wähle eine andere.")
                        }
                        Button { model.record(action) } label: {
                            Text(model.recording == action ? "Tasten drücken …" : (ShortcutStore.get(action)?.display ?? "Aus"))
                                .font(.system(.body, design: .rounded).weight(.medium))
                                .frame(minWidth: 96)
                        }
                        .buttonStyle(.bordered)
                        .tint(model.recording == action ? Theme.accentLight : nil)
                    }
                }
            } header: {
                Text("Globale Kurzbefehle")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if !model.shortcutNote.isEmpty { Text(model.shortcutNote).foregroundStyle(.secondary) }
                    Text("Klicke einen Kurzbefehl an und drücke die neue Tastenkombination. Kurzbefehle funktionieren auch, wenn Keramik im Hintergrund ist.")
                        .foregroundStyle(.secondary)
                    Button("Standardeinstellungen wiederherstellen", action: model.resetShortcuts)
                }
                .settingsFootnote()
            }
        }
    }
}

private struct FocusPane: View {
    @ObservedObject var model: SettingsModel
    private var p: PomodoroRhythm { model.pomodoro }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    ForEach(PomodoroRhythm.presets, id: \.name) { preset in PresetCard(preset: preset, model: model) }
                }
                .padding(.vertical, 4)
                CycleBar(settings: p).frame(height: 30).padding(.vertical, 2)
                MinuteRow(title: "Fokusrunde", value: p.focusMinutes, range: 1...240, step: 5) { var s = p; s.focusMinutes = $0; model.setPomodoro(s) }
                MinuteRow(title: "Kurze Pause", value: p.shortBreakMinutes, range: 1...60, step: 1) { var s = p; s.shortBreakMinutes = $0; model.setPomodoro(s) }
                MinuteRow(title: "Lange Pause", value: p.longBreakMinutes, range: 1...120, step: 5) { var s = p; s.longBreakMinutes = $0; model.setPomodoro(s) }
                Stepper(value: model.bind({ p.roundsBeforeLongBreak }, { var s = p; s.roundsBeforeLongBreak = $0; model.setPomodoro(s) }), in: 1...12) {
                    HStack { Text("Lange Pause nach"); Spacer(); Text("\(p.roundsBeforeLongBreak) Runden").monospacedDigit().foregroundStyle(.secondary) }
                }
            } header: { Text("Rhythmus") } footer: {
                Text("Gilt überall: im Pomodoro-Tab auf Mac, iPhone und im Web, in der Notch und für Keramiks Fokus-Sessions.")
                    .settingsFootnote()
            }
            Section {
                Toggle("Keramik schaut im Pomodoro-Tab mit", isOn: model.bind(model.pomodoroWatchesScreen.get, model.pomodoroWatchesScreen.set))
            } header: { Text("Pomodoro-Tab") } footer: {
                Text("Jede Fokusrunde startet eine Keramik-Fokus-Session: Der Mac prüft den Bildschirm und stupst dich an, wenn du abschweifst.")
                    .settingsFootnote()
            }
            Section {
                Toggle("Nach einer Fokus-Session Pausen vorschlagen", isOn: model.bind({ p.enabled }, { var s = p; s.enabled = $0; model.setPomodoro(s) }))
                if p.enabled {
                    Toggle("Pausen automatisch starten", isOn: model.bind({ p.autoStartBreaks }, { var s = p; s.autoStartBreaks = $0; model.setPomodoro(s) }))
                    Toggle("Nächste Runde automatisch starten", isOn: model.bind({ p.autoStartFocus }, { var s = p; s.autoStartFocus = $0; model.setPomodoro(s) }))
                }
            } header: { Text("Keramiks Fokus-Sessions") } footer: {
                Text(p.enabled ? "Bei manueller Fortsetzung fragt Keramik nach der Pause, bevor er den Bildschirm wieder prüft."
                               : "Aus: Eine Fokus-Session endet einfach nach Ablauf der Zeit.")
                    .settingsFootnote()
            }
            Section("Entwicklung") {
                Toggle("Entwicklermodus (vierfaches Tempo, Prüfung alle 10 s)", isOn: model.bind({ model.focus.developerMode }, { model.focus.setDeveloperMode($0) }))
            }
        }
    }
}

/// One preset as a card: big rhythm, small name, highlighted when it's the current one.
private struct PresetCard: View {
    let preset: (name: String, settings: PomodoroRhythm)
    @ObservedObject var model: SettingsModel

    var body: some View {
        let selected = model.pomodoro.sameRhythm(preset.settings)
        let parts = preset.name.split(separator: " ", maxSplits: 1).map(String.init)
        Button {
            var s = model.pomodoro
            s.focusMinutes = preset.settings.focusMinutes; s.shortBreakMinutes = preset.settings.shortBreakMinutes
            s.longBreakMinutes = preset.settings.longBreakMinutes; s.roundsBeforeLongBreak = preset.settings.roundsBeforeLongBreak
            model.setPomodoro(s)
        } label: {
            VStack(spacing: 4) {
                Text(parts.count > 1 ? parts[1] : preset.name).font(.system(size: 17, weight: .semibold, design: .rounded))
                Text(parts.first ?? "").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Theme.accentLight.opacity(0.14) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Theme.accentLight : Color.primary.opacity(0.1), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The whole cycle at a glance: focus rounds in blue, short breaks green, the long break teal.
private struct CycleBar: View {
    let settings: PomodoroRhythm

    var body: some View {
        let rounds = settings.roundsBeforeLongBreak
        var segments: [(minutes: Double, color: Color, label: String)] = []
        for i in 1...rounds {
            segments.append((settings.focusMinutes, Theme.accentLight, "\(Int(settings.focusMinutes))"))
            segments.append(i == rounds ? (settings.longBreakMinutes, Color(hex: 0x40C8E0), "\(Int(settings.longBreakMinutes))")
                                        : (settings.shortBreakMinutes, Color(hex: Keramik.green), "\(Int(settings.shortBreakMinutes))"))
        }
        let total = segments.map(\.minutes).reduce(0, +)
        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                        RoundedRectangle(cornerRadius: 4).fill(seg.color.opacity(0.85))
                            .frame(width: max(3, (geo.size.width - CGFloat(segments.count) * 2) * seg.minutes / total))
                            .overlay(Text(seg.label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5))
                    }
                }
            }
            Text("Ein Zyklus: \(ActivitySummary.duration(total * 60)) · Fokus \(ActivitySummary.duration(settings.focusMinutes * Double(rounds) * 60))")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private struct MinuteRow: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let set: (Double) -> Void

    var body: some View {
        Stepper(value: Binding(get: { value }, set: { set(min(range.upperBound, max(range.lowerBound, $0))) }), in: range, step: step) {
            HStack { Text(title); Spacer(); Text("\(Int(value)) min").monospacedDigit().foregroundStyle(.secondary) }
        }
    }
}

/// What Keramik writes down about your day, and what goes to Hermes.
private struct JournalSections: View {
    @ObservedObject var model: SettingsModel
    private var s: Settings { model.settings }

    var body: some View {
        Group {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "book.closed").font(.title2).foregroundStyle(Theme.accentLight)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tagesjournal").font(.headline)
                        Text("Übersicht deiner Arbeit aus ActivityWatch, Fokus-Sessions und Hermes-Aufträgen. Frag Keramik „Was habe ich heute gemacht?“")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: model.bind({ s.journalEnabled }, { s.journalEnabled = $0 })).toggleStyle(.switch).labelsHidden()
                }
                HStack {
                    Text("Eine Datei pro Tag in \(AppFolders.shown(ActivityJournal.folder))")
                    Spacer()
                    Button("Ordner öffnen") {
                        try? FileManager.default.createDirectory(at: ActivityJournal.folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(ActivityJournal.folder)
                    }
                }
            }
            Section {
                Toggle("Jeden Tag an Hermes senden", isOn: model.bind({ s.journalToHermes }, { s.journalToHermes = $0 }))
                Picker("Tagesjournal senden ab", selection: model.bind({ s.journalHour }, { s.journalHour = $0 })) {
                    ForEach(12..<24) { Text(String(format: "%02d:00", $0)).tag($0) }
                }
                .disabled(!s.journalToHermes)
                HStack {
                    Button("Heutiges Journal jetzt senden") {
                        Task {
                            model.journalNote = "Wird gesendet …"
                            model.journalNote = await model.journal?.send(day: Date()) ?? "Journal nicht verfügbar."
                        }
                    }
                    .disabled(!model.hermes.available)
                    if !model.journalNote.isEmpty { Text(model.journalNote).font(.caption).foregroundStyle(.secondary) }
                }
            } header: {
                Text("Journal an Hermes")
            } footer: {
                Text("Hermes erhält pro Tag eine eigene Session, um Fragen zu deiner Arbeit beantworten zu können. Hat der Mac einen Tag verpasst, sendet Keramik das Journal beim nächsten Start. Dazu gehören Fenstertitel. Sie bleiben zwischen Keramik, deinen Journaldateien und Hermes.")
                    .settingsFootnote()
            }
        }
    }
}

private struct HubSection: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        Section {
            TextField("https://server.dein-tailnet.ts.net:8790", text: model.bind({ HubSettings.url }, { HubSettings.url = $0 }))
            SecureField("Schlüssel (mit Tailscale optional)", text: model.bind({ HubSettings.key }, { HubSettings.key = $0 }))
            HStack {
                Button("Test") { Task { model.hubNote = "Verbindung wird geprüft …"; model.hubNote = await HubNotesAPI.health() } }
                Button("An iPhone senden") { model.hubNote = model.sendHubToPhone() }
                Spacer()
            }
            if !model.hubNote.isEmpty { Text(model.hubNote).font(.caption).foregroundStyle(.secondary) }
        } header: { Text("Keramik Hub") } footer: {
            Text("Der Keramik Hub läuft auf demselben Server wie Hermes. Aufgaben, Notizen und die Notizen aus deinen Meetings gleichen sich darüber von selbst ab, auch wenn der Mac aus ist. Transkripte und Aufnahmen bleiben auf dem Mac. Über Tailscale reicht dein Login. Das iPhone erhält die Adresse beim Verbinden.")
                .settingsFootnote()
        }
    }
}

private struct HermesSections: View {
    @ObservedObject var model: SettingsModel
    @State private var url = HermesGateway.config()?.url.absoluteString ?? "http://127.0.0.1:8642"
    @State private var key = ""

    var body: some View {
        Group {
            Section("Verbindung") {
                HStack {
                    Circle().fill(model.hermes.available ? Color(hex: Keramik.green) : Color(hex: Keramik.amber)).frame(width: 8, height: 8)
                    Text(model.hermes.available ? "Verbunden" : (model.hermes.problem ?? "Nicht verbunden"))
                    Spacer()
                    Button("Test") {
                        Task { await model.hermes.refresh(); model.hermesNote = model.hermes.available ? "Hermes hat geantwortet." : (model.hermes.problem ?? "Keine Antwort."); model.objectWillChange.send() }
                    }
                }
                TextField("API-Server", text: $url)
                SecureField(HermesGateway.config() == nil ? "API-Schlüssel (API_SERVER_KEY)" : "Schlüssel gespeichert. Zum Ersetzen einen neuen einfügen.", text: $key)
                Button("Speichern") {
                    let newKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let k = newKey.isEmpty ? HermesGateway.config()?.key : newKey else { model.hermesNote = "Füge zuerst den Schlüssel ein."; return }
                    HermesGateway.saveConfig(url: url.trimmingCharacters(in: .whitespacesAndNewlines), key: k)
                    key = ""
                    Task { await model.hermes.refresh(); model.hermesNote = model.hermes.available ? "Gespeichert und verbunden." : "Gespeichert. Hermes hat nicht geantwortet."; model.objectWillChange.send() }
                }
                if !model.hermesNote.isEmpty { Text(model.hermesNote).font(.caption).foregroundStyle(.secondary) }
            }
            Section {
                Picker("Freigaben", selection: model.bind({ model.hermes.mode }, { model.hermes.mode = $0 })) {
                    ForEach(HermesApprovalMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Hermes wendet zuerst seine eigenen Freigaberegeln an. Diese Einstellung gilt, wenn danach noch eine Entscheidung erforderlich ist.")
                    .settingsFootnote()
            }
            if let tasks = model.tasks { TaskSortingSection(model: model, tasks: tasks) }
            Section("ActivityWatch") {
                HStack {
                    Circle().fill(model.activityRunning() ? Color(hex: Keramik.green) : Color(hex: Keramik.amber)).frame(width: 8, height: 8)
                    Text(model.activityRunning() ? "Erfasst aktive Zeit" : "Läuft nicht")
                    Spacer()
                    if !model.activityRunning() { Button("Start", action: model.startActivityWatch) }
                }
            }
        }
    }
}

private struct TranscriptionSection: View {
    @ObservedObject var model: SettingsModel
    private var s: Settings { model.settings }
    var body: some View {
        Section {
            Picker("Transkriptions-Service", selection: model.bind({ s.transcriptionProvider }, { s.transcriptionProvider = $0; model.servicesChanged() })) {
                ForEach(TranscriptionProvider.allCases) { Text($0.title).tag($0) }
            }
            Picker("Sprache", selection: model.bind({ s.transcriptionLanguage }, { s.transcriptionLanguage = $0 })) {
                Text("Automatisch / System").tag("")
                Text("Deutsch (de-DE)").tag("de-DE")
                Text("Englisch (en-US)").tag("en-US")
            }
            Toggle("Stille-Filter (leere Clips überspringen)", isOn: model.bind({ s.transcriptionSilenceFilter }, { s.transcriptionSilenceFilter = $0 }))
            Picker("Meeting-Abschnittslänge", selection: model.bind({ s.meetingChunkSeconds }, { s.meetingChunkSeconds = $0 })) {
                Text("18 Sekunden").tag(18)
                Text("30 Sekunden (empfohlen)").tag(30)
                Text("60 Sekunden").tag(60)
                Text("90 Sekunden").tag(90)
            }
            Picker("Pause bei Stille", selection: model.bind({ s.meetingAutoStopSilentMinutes }, { s.meetingAutoStopSilentMinutes = $0 })) {
                Text("Aus").tag(0)
                Text("Nach 10 Minuten").tag(10)
                Text("Nach 15 Minuten").tag(15)
                Text("Nach 30 Minuten").tag(30)
            }

            switch s.transcriptionProvider {
            case .typewhisper:
                Toggle("Bei Fehler auf Apple Speech zurückfallen", isOn: model.bind({ s.transcriptionFallbackToApple }, { s.transcriptionFallbackToApple = $0 }))
                Text("Nutzt die laufende TypeWhisper-App über den Befehl „typewhisper“ (lokal, 0 €).")
                    .font(.caption).foregroundStyle(.secondary)
            case .appleLocal:
                Text("Läuft komplett offline auf deinem Mac (0 € API-Kosten).")
                    .font(.caption).foregroundStyle(.secondary)
            case .localMLX:
                TextField("Lokale STT-URL", text: model.bind({ s.localSTTURL }, { s.localSTTURL = $0 }))
                TextField("Modell", text: model.bind({ s.localSTTModel }, { s.localSTTModel = $0 }))
                Text("OpenAI-kompatibler lokaler Endpunkt, z. B. mlx_audio.server oder whisper.cpp server (0 €).")
                    .font(.caption).foregroundStyle(.secondary)
            case .groq:
                TextField("Groq Modell", text: model.bind({ s.groqSTTModel }, { s.groqSTTModel = $0 }))
            case .custom:
                TextField("STT-Endpunkt URL", text: model.bind({ s.customSTTURL }, { s.customSTTURL = $0 }))
                TextField("STT-Modell", text: model.bind({ s.customSTTModel }, { s.customSTTModel = $0 }))
            case .openai:
                TextField("OpenAI STT-Modell", text: model.bind({ s.openAISTTModel }, { s.openAISTTModel = $0 }))
            }
        } header: {
            Text("Meeting-Transkription & Spracherkennung")
        }
        Section {
            Toggle(isOn: model.bind({ s.meetingTaskSuggestions }, { s.meetingTaskSuggestions = $0 })) {
                Text("Aufgaben aus dem Gespräch vorschlagen")
                Text("Du sagst zu jedem Vorschlag Ja oder Nein. Dafür geht der neue Text alle paar Minuten an deine Standard-KI: \(s.llmProvider.title).")
            }
        } header: {
            Text("Aufgaben")
        }
    }
}

private struct ServicesSections: View {
    @ObservedObject var model: SettingsModel
    private var s: Settings { model.settings }

    @State private var openaiKey = ""
    @State private var geminiKey = ""
    @State private var elevenlabsKey = ""
    @State private var customLLMKey = ""
    @State private var customSTTKey = ""
    @State private var anthropicKey = ""
    @State private var openrouterKey = ""
    @State private var groqKey = ""
    @State private var mistralKey = ""

    var body: some View {
        Group {
            Section {
                Picker("Live Voice & Anrufe", selection: model.bind({ s.voiceProvider }, { s.voiceProvider = $0; model.servicesChanged() })) {
                    ForEach(VoiceProvider.allCases) { Text($0.title).tag($0) }
                }
                Text(s.voiceProvider.detail)
                    .font(.caption).foregroundStyle(.secondary)

                if s.voiceProvider == .localHermes {
                    Picker("Call-Stimme (TTS)", selection: model.bind({ s.ttsProvider }, { s.ttsProvider = $0; model.servicesChanged() })) {
                        ForEach(TTSProvider.allCases) { Text($0.title).tag($0) }
                    }
                    if s.ttsProvider == .elevenlabs {
                        TextField("ElevenLabs Voice-ID", text: model.bind({ s.elevenLabsVoiceID }, { s.elevenLabsVoiceID = $0 }))
                    } else if s.ttsProvider == .localMLX {
                        TextField("Lokale TTS-URL", text: model.bind({ s.localTTSURL }, { s.localTTSURL = $0 }))
                        TextField("TTS-Modell", text: model.bind({ s.localTTSModel }, { s.localTTSModel = $0 }))
                        TextField("Stimme", text: model.bind({ s.localTTSVoice }, { s.localTTSVoice = $0 }))
                    }
                } else if s.voiceProvider == .geminiLive {
                    TextField("Gemini Live Modell", text: model.bind({ s.geminiLiveModel }, { s.geminiLiveModel = $0 }))
                    Picker("Gemini Stimme", selection: model.bind({ s.geminiLiveVoice }, { s.geminiLiveVoice = $0 })) {
                        ForEach(["Aoede", "Puck", "Charon", "Kore", "Fenrir"], id: \.self) { Text($0).tag($0) }
                    }
                }
            } header: {
                Text("Live Voice (Notch & iPhone)")
            }

            Section {
                Picker("Standard-KI (Chat, Rückfragen, Recherche)", selection: model.bind({ s.llmProvider }, { s.llmProvider = $0; model.servicesChanged() })) {
                    ForEach(LLMProvider.allCases) { Text($0.title).tag($0) }
                }
                if s.llmProvider == .openAICompatible || s.focusProvider == .openAICompatible {
                    HStack(spacing: 6) {
                        Text("Vorlagen:").font(.caption).foregroundStyle(.secondary)
                        ForEach(CustomLLMPreset.all) { preset in
                            Button(preset.name) {
                                s.customLLMBaseURL = preset.baseURL
                                s.customLLMModel = preset.model
                                model.objectWillChange.send()
                                model.servicesChanged()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    TextField("Base-URL", text: model.bind({ s.customLLMBaseURL }, { s.customLLMBaseURL = $0 }))
                    TextField("Modell", text: model.bind({ s.customLLMModel }, { s.customLLMModel = $0 }))
                    HStack {
                        Button("Verbindung testen") {
                            Task {
                                model.customLLMTestNote = "Teste …"
                                model.customLLMTestNote = await LLMService.testCustomConnection()
                            }
                        }
                        if !model.customLLMTestNote.isEmpty {
                            Text(model.customLLMTestNote).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Picker("Focus-Checks", selection: model.bind({ s.focusProvider }, { s.focusProvider = $0; model.servicesChanged() })) {
                    ForEach(FocusProvider.allCases) { Text($0.title).tag($0) }
                }
                if s.llmProvider == .anthropic || s.focusProvider == .anthropic {
                    TextField("Claude-Modell", text: model.bind({ s.anthropicModel }, { s.anthropicModel = $0; model.servicesChanged() }))
                }
                if s.llmProvider == .appleLocal || s.focusProvider == .appleLocal {
                    Text(AppleLocalLLM.unavailableReason.map { "Apple Intelligence: \($0)" }
                         ?? "Apple Intelligence ist bereit. Läuft ganz auf dem Mac, nur Text: Bilder liest Keramik vorher selbst (OCR).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Unveränderte Screens bei Focus überspringen", isOn: model.bind({ s.focusSkipUnchanged }, { s.focusSkipUnchanged = $0 }))
            } header: {
                Text("KI-Gehirn & Focus")
            }

            Section {
                keyRow(title: "Gemini API-Key", key: .gemini, placeholder: "AIza…", text: $geminiKey)
                keyRow(title: "Anthropic API-Key (Claude)", key: .anthropic, placeholder: "sk-ant-…", text: $anthropicKey)
                keyRow(title: "OpenRouter API-Key", key: .openrouter, placeholder: "sk-or-…", text: $openrouterKey)
                keyRow(title: "Groq API-Key (KI)", key: .groq, placeholder: "gsk_…", text: $groqKey)
                keyRow(title: "Mistral API-Key", key: .mistral, placeholder: "…", text: $mistralKey)
                keyRow(title: "Custom KI-Key (andere Anbieter)", key: .customLLM, placeholder: "sk-…", text: $customLLMKey)
                keyRow(title: "STT-Key (Groq/Custom)", key: .customSTT, placeholder: "gsk_…", text: $customSTTKey)
                keyRow(title: "ElevenLabs API-Key", key: .elevenlabs, placeholder: "sk_…", text: $elevenlabsKey)
                keyRow(title: "OpenAI API-Key (optional)", key: .openai, placeholder: "sk-…", text: $openaiKey)
                if !model.keyNote.isEmpty {
                    Text(model.keyNote).font(.caption).foregroundStyle(.secondary)
                }
                Text("Alle Schlüssel werden privat unter ~/Library/Application Support/Googly/keys.json (0600) gespeichert. Ohne OpenAI-Key entstehen garantiert 0 € OpenAI-API-Kosten.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("API-Schlüssel")
            }

        }
    }

    private func keyRow(title: String, key: Keychain.Key, placeholder: String, text: Binding<String>) -> some View {
        let saved = Keychain.get(key) != nil
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                SecureField(saved ? "Gespeichert – neuen Key zum Ersetzen einfügen" : placeholder, text: text)
            }
            Button("Speichern") {
                let value = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { return }
                Keychain.set(key, value)
                text.wrappedValue = ""
                model.keyNote = "\(title) gespeichert."
                model.objectWillChange.send()
                model.servicesChanged()
            }
            .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if saved {
                Button("Entfernen", role: .destructive) {
                    Keychain.set(key, nil)
                    model.keyNote = "\(title) entfernt."
                    model.objectWillChange.send()
                    model.servicesChanged()
                }
            }
        }
    }
}

private struct MeetingsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Text("Bildschirmvideo, Folien-Screenshots und Bildquelle stellst du direkt beim Aufnehmen ein: Meetings ▸ Aufnahmeoptionen.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Aufnahme") }
            TranscriptionSection(model: model)
            if model.settings.transcriptionProvider == .typewhisper {
                Section("TypeWhisper") {
                    HStack {
                        Circle().fill(TypeWhisper.isInstalled ? (TypeWhisper.isAppRunning ? Theme.green : Theme.yellow) : Theme.red)
                            .frame(width: 8, height: 8)
                        Text(!TypeWhisper.isInstalled ? "Nicht installiert (Befehl „typewhisper“ fehlt)"
                             : (TypeWhisper.isAppRunning ? "App läuft" : "App läuft nicht – Keramik startet sie bei Bedarf"))
                        Spacer()
                        Button("Prüfen") {
                            Task {
                                model.typeWhisperNote = "Wird geprüft …"
                                let status = await TypeWhisper.status()
                                model.typeWhisperNote = status.detail
                            }
                        }
                    }
                    if !model.typeWhisperNote.isEmpty {
                        Text(model.typeWhisperNote).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            Section {
                LabeledContent("Ablage", value: "\(AppFolders.shown(MeetingNotes.root))/<Meeting>/audio")
            } header: { Text("Audio-Sicherung") } footer: {
                Text("Jede Aufnahme sichert Mikrofon und Mac-Audio getrennt, unabhängig von der Engine. Die Dateien werden alle 2 Sekunden fortgeschrieben und bleiben auch nach einem Absturz abspielbar. In jeder Transkript-Zeile spielt ▶ den Abschnitt ab.")
                    .settingsFootnote()
            }
        }
    }
}

private struct NotesSyncPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            HubSection(model: model)
            JournalSections(model: model)
            Section("Ordner") {
                Button("Notizordner öffnen", action: model.openNotesFolder)
            }
        }
    }
}

/// Who decides where your tasks go, and whether they start by themselves.
private struct TaskSortingSection: View {
    @ObservedObject var model: SettingsModel
    let tasks: TaskRouter

    var body: some View {
        Section {
            Toggle("Hermes sortiert neue Aufgaben", isOn: model.bind({ tasks.enabled }, { tasks.enabled = $0 }))
            Toggle("Ohne Nachfrage starten", isOn: model.bind({ tasks.startsByItself }, { tasks.startsByItself = $0 }))
                .disabled(!tasks.enabled)
        } header: {
            Text("Aufgaben")
        } footer: {
            Text("Hermes schlägt vor, ob es eine Aufgabe selbst macht, ein Agent in einem T3-Code-Projekt oder du. Was du änderst, lernt es in seinem Skill „\(TaskRouter.skill)“. Ohne Nachfrage laufen höchstens \(TaskRouter.atOnce) gleichzeitig, den Rest startest du mit „Los“.")
                .settingsFootnote()
        }
    }
}

private struct AIPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            HermesSections(model: model)
            ServicesSections(model: model)
            MCPSection(model: model)
        }
    }
}

/// The read-only meetings MCP server: copies the bundled script to a stable place and hands out the command.
private struct MCPSection: View {
    @ObservedObject var model: SettingsModel

    static var installedScript: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Googly/mcp/bluey_meetings_mcp.py")
    }

    var body: some View {
        Section {
            LabeledContent("Tools", value: "get_live_transcript, get_meeting_status, list_meetings, read_meeting")
            HStack {
                Button("Für Claude Code kopieren") { copy(claude: true) }
                Button("JSON-Eintrag kopieren") { copy(claude: false) }
                Spacer()
            }
            if !model.mcpNote.isEmpty {
                Text(model.mcpNote).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        } header: { Text("Meetings-MCP-Server") } footer: {
            Text("Nur lesend. Liest das Live-Transkript über Keramiks lokale API und gespeicherte Meetings auch, wenn Keramik nicht läuft. Einrichtung für Hermes und T3 Code: docs/mcp-meetings.md.")
                .settingsFootnote()
        }
    }

    private func copy(claude: Bool) {
        guard let bundled = Bundle.main.url(forResource: "bluey_meetings_mcp", withExtension: "py", subdirectory: "mcp") else {
            model.mcpNote = "Das Skript liegt nicht im App-Bundle. Baue Keramik mit scripts/build-mac.sh."
            return
        }
        let target = Self.installedScript
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: bundled, to: target)
        } catch {
            model.mcpNote = "Konnte das Skript nicht ablegen: \(error.localizedDescription)"
            return
        }
        let text = claude
            ? "claude mcp add bluey-meetings -- python3 \"\(target.path)\""
            : "{\n  \"mcpServers\": {\n    \"bluey-meetings\": { \"command\": \"python3\", \"args\": [\"\(target.path)\"] }\n  }\n}"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        model.mcpNote = "Kopiert. Skript: \(target.path)"
    }
}

