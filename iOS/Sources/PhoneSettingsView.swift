import SwiftUI

/// The iPhone app's one place for settings: the hub, the Mac and the face.
struct PhoneSettingsView: View {
    @ObservedObject var hub: HubClient
    @ObservedObject var link: MacLink
    @ObservedObject var live: LiveVoice
    var openHermes: () -> Void
    var pairMac: () -> Void
    var testAvatar: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var key = ""
    @State private var status = ""
    @State private var volume = 1.0
    @AppStorage(AvatarStyle.defaultsKey) private var avatar: AvatarStyle = .keramik3D

    var body: some View {
        NavigationStack {
            Form {
                hubSection
                macSection
                faceSection
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Fertig") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accentLight)
        .onAppear { url = hub.config?.url ?? ""; volume = live.volume }
    }

    private var hubSection: some View {
        Section {
            TextField("https://server.dein-tailnet.ts.net:8790", text: $url)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            SecureField(hub.config?.key.isEmpty == false ? "Schlüssel gespeichert. Zum Ersetzen neu eingeben." : "Schlüssel (mit Tailscale nicht nötig)", text: $key)
            Button("Speichern und prüfen") {
                let new = key.trimmingCharacters(in: .whitespacesAndNewlines)
                hub.configure(HubConfig(url: url.trimmingCharacters(in: .whitespacesAndNewlines), key: new.isEmpty ? hub.config?.key ?? "" : new))
                key = ""
                status = "Verbindung wird geprüft …"
                Task { status = await hub.health() ? "Verbunden." : hub.problem ?? "Keine Antwort." }
            }
            if !status.isEmpty { Text(status).font(T3.font(.sm)).foregroundStyle(T3.foregroundSecondary) }
        } header: { Text("Hub") } footer: {
            Text("Der Hub läuft neben Hermes und gleicht Chats, Aufgaben, Notizen und Bots ab. Dein gekoppelter Mac schickt dem iPhone die Adresse von selbst.")
        }
        .listRowBackground(Theme.raised)
    }

    private var macSection: some View {
        Section {
            LabeledContent("Mac", value: link.connected ? link.macName ?? link.currentMac ?? "Verbunden" : "Nicht verbunden")
            if link.macs.count > 1 {
                Picker("Verbinden mit", selection: Binding(get: { link.currentMac ?? "" }, set: { link.choose($0) })) {
                    ForEach(link.macs, id: \.self) { Text($0).tag($0) }
                }
            }
            Button("Mac koppeln (QR)", systemImage: "qrcode.viewfinder", action: pairMac)
            if link.connected { Button("Freigaben und Aktivität von Hermes", systemImage: "checkmark.shield", action: openHermes) }
        } header: { Text("Mac") } footer: {
            Text("Anrufe, das Gesicht unter dem Monitor, Fokus-Sessions und Chats mit Dateien laufen über deinen Mac.")
        }
        .listRowBackground(Theme.raised)
    }

    private var faceSection: some View {
        Section {
            Picker("Aussehen", selection: $avatar) {
                ForEach(AvatarStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            HStack(spacing: 14) {
                Text("Lautstärke")
                Slider(value: Binding(get: { volume }, set: { volume = $0; live.volume = $0 }), in: 0...1).accessibilityLabel("Lautstärke")
            }
            Button("Stimmungen ausprobieren", systemImage: "theatermasks", action: testAvatar)
        } header: { Text("Gesicht") } footer: {
            Text("Dreh das iPhone quer oder tippe im Menü auf „Gesicht“. Doppelt tippen: zuhören an und aus. Gedrückt halten: fragen.")
        }
        .listRowBackground(Theme.raised)
    }
}
