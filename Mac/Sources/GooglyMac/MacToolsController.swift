import AppKit
import SwiftUI

/// Mac-Tools: microphone mute (CoreAudio, all apps) and Teams mute (Accessibility), driven by
/// global hotkeys, the menu bar and Settings ▸ Mac-Tools. Replaces the hotkey/menu part of the
/// old Node + Hammerspoon mic-control setup; see docs/mac-tools.md for what it does not replace.
///
/// Idle cost: nothing polls. The microphone state comes from CoreAudio listeners; the Teams state
/// (an Accessibility tree walk) is read only on demand: after a toggle, when the menu opens or the
/// settings pane is visible.
@MainActor
final class MacToolsController: ObservableObject {
    private let settings = Settings.shared

    @Published private(set) var devices: [MicMute.Device] = []
    @Published private(set) var micDevice: MicMute.Device?
    @Published private(set) var micMuted: Bool?
    @Published private(set) var teamsState: TeamsMute.State = .notRunning
    @Published private(set) var teamsBusy = false
    @Published var note = ""

    /// Shows a short line in the notch (or wherever Keramik shows captions).
    var announce: (String) -> Void = { _ in }
    /// The menu bar refreshes its titles from this.
    var onChange: () -> Void = {}

    private var observer: MicMuteObserver?

    /// Starts on first use (menu, hotkey, settings): querying CoreAudio loads the HAL plug-ins
    /// (~10 MB), which an idle Keramik doesn't need.
    func start() {
        guard observer == nil else { return }
        observer = MicMuteObserver(device: nil) { [weak self] in self?.micChanged() }
        refreshDevices()
    }

    func stop() {
        observer?.invalidate()
        observer = nil
    }

    // MARK: Microphone

    var micName: String { micDevice?.name ?? "Kein Mikrofon" }

    func refreshDevices() {
        devices = MicMute.inputDevices()
        let wanted = settings.macToolsMicName
        micDevice = MicMute.device(named: wanted.isEmpty ? nil : wanted)
        if micDevice == nil, !wanted.isEmpty {
            note = "„\(wanted)“ ist nicht angeschlossen. Keramik nutzt das Standardmikrofon."
            micDevice = MicMute.defaultInputDevice()
        }
        micMuted = micDevice.flatMap(MicMute.isMuted)
        observer?.observe(device: wanted.isEmpty ? nil : micDevice)
        onChange()
    }

    func selectMicrophone(_ name: String) {
        settings.macToolsMicName = name
        note = ""
        refreshDevices()
    }

    func toggleMic() {
        start()
        guard let device = micDevice ?? MicMute.defaultInputDevice() else {
            note = "Kein Mikrofon gefunden."
            announce("Kein Mikrofon gefunden")
            return
        }
        guard let muted = MicMute.toggle(device) else {
            note = "„\(device.name)“ lässt sich nicht stummschalten."
            announce("Mikrofon lässt sich nicht stummschalten")
            return
        }
        micMuted = muted
        note = ""
        feedback(muted: muted, text: muted ? "Mikrofon stumm" : "Mikrofon an")
        onChange()
    }

    private func micChanged() {
        // The default input may have changed too (only matters when following the system default).
        if settings.macToolsMicName.isEmpty { micDevice = MicMute.defaultInputDevice() }
        let muted = micDevice.flatMap(MicMute.isMuted)
        guard muted != micMuted else { return }
        micMuted = muted
        onChange()
    }

    // MARK: Teams

    func refreshTeams() {
        guard !teamsBusy else { return }
        Task {
            let state = await TeamsMute.currentState()
            if state != teamsState { teamsState = state; onChange() }
        }
    }

    func toggleTeams() {
        guard !teamsBusy else { return }
        if !TeamsMute.hasAccessibility {
            teamsState = .noAccess
            TeamsMute.requestAccessibility()
            note = "Keramik braucht Bedienungshilfen, um Teams stummzuschalten (Systemeinstellungen ▸ Datenschutz & Sicherheit ▸ Bedienungshilfen)."
            announce("Bedienungshilfen für Teams freigeben")
            onChange()
            return
        }
        teamsBusy = true
        Task {
            let state = await TeamsMute.toggle()
            teamsBusy = false
            teamsState = state
            switch state {
            case .muted: note = ""; feedback(muted: true, text: "Teams stumm")
            case .unmuted: note = ""; feedback(muted: false, text: "Teams-Mikrofon an")
            default: note = state.localizedDescription; announce(state.localizedDescription)
            }
            onChange()
        }
    }

    // MARK: Feedback

    private func feedback(muted: Bool, text: String) {
        announce(text)
        guard settings.macToolsSounds else { return }
        NSSound(named: muted ? "Bottle" : "Pop")?.play()
    }
}

// MARK: - Settings pane

struct MacToolsPane: View {
    @ObservedObject var tools: MacToolsController
    var openShortcuts: () -> Void
    @State private var sounds = Settings.shared.macToolsSounds

    var body: some View {
        Form {
            Section {
                Picker("Mikrofon", selection: Binding(get: { Settings.shared.macToolsMicName },
                                                      set: { tools.selectMicrophone($0) })) {
                    Text("Systemstandard").tag("")
                    ForEach(tools.devices) { Text($0.name).tag($0.name) }
                    let saved = Settings.shared.macToolsMicName
                    if !saved.isEmpty, !tools.devices.contains(where: { $0.name == saved }) {
                        Text("\(saved) (nicht angeschlossen)").tag(saved)
                    }
                }
                HStack {
                    statusDot(tools.micMuted == true ? Theme.red : (tools.micMuted == false ? Theme.green : Theme.soft))
                    Text(tools.micMuted == nil ? "Status unbekannt" : (tools.micMuted! ? "\(tools.micName) ist stumm" : "\(tools.micName) ist an"))
                    Spacer()
                    Button(tools.micMuted == true ? "Einschalten" : "Stummschalten", action: tools.toggleMic)
                    Button("Geräte aktualisieren", systemImage: "arrow.clockwise", action: tools.refreshDevices)
                        .labelStyle(.iconOnly)
                        .help("Mikrofonliste neu laden")
                }
                shortcutRow(.micMute)
            } header: { Text("Mikrofon") } footer: {
                Text("Schaltet das Gerät selbst stumm, also für alle Apps (CoreAudio). Braucht keine Freigabe.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    statusDot(teamsColor)
                    Text(tools.teamsState.localizedDescription)
                    if tools.teamsBusy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Status lesen", action: tools.refreshTeams)
                    Button("Umschalten", action: tools.toggleTeams)
                        .disabled(tools.teamsBusy)
                }
                if !TeamsMute.hasAccessibility {
                    HStack {
                        Label("Bedienungshilfen müssen freigegeben sein", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Freigeben …") { TeamsMute.requestAccessibility() }
                    }
                }
                shortcutRow(.teamsMute)
            } header: { Text("Microsoft Teams") } footer: {
                Text("Drückt den Mikrofon-Knopf im laufenden Anruf über die Bedienungshilfen. Klappt das nicht, schickt Keramik ⌘⇧M an Teams und holt Teams nur notfalls kurz nach vorne.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Rückmeldung") {
                Toggle("Ton beim Stummschalten", isOn: Binding(get: { sounds }, set: { sounds = $0; Settings.shared.macToolsSounds = $0 }))
                if !tools.note.isEmpty {
                    Text(tools.note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .onAppear {
            tools.start()
            tools.refreshDevices()
            tools.refreshTeams()
        }
    }

    private var teamsColor: Color {
        switch tools.teamsState {
        case .muted: return Theme.red
        case .unmuted: return Theme.green
        case .noAccess: return Theme.yellow
        default: return Theme.soft
        }
    }

    private func statusDot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 8, height: 8)
    }

    private func shortcutRow(_ action: ShortcutAction) -> some View {
        HStack {
            Text("Kurzbefehl")
            Spacer()
            Text(ShortcutStore.get(action)?.display ?? "Aus")
                .font(.system(.body, design: .rounded).weight(.medium))
                .foregroundStyle(.secondary)
            Button("Ändern …", action: openShortcuts)
        }
    }
}
