import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if canImport(GooglyShared)
import GooglyShared
#endif

// The forms and rows of the bot pages.

/// A new bot: who it is and what it's for. The rest can wait; it's all on its page afterwards.
struct BotCreateSheet: View {
    @ObservedObject var center: BotCenter
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var about = ""
    @State private var soul = ""
    @State private var source = ""
    @State private var picture = BotPicture.random
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        BotSheet(title: "Neuer Bot", done: "Anlegen", canFinish: !name.trimmingCharacters(in: .whitespaces).isEmpty, busy: busy,
                 progress: "Wird angelegt. Das dauert bis zu einer Minute …", problem: problem, finish: create) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    BotPicturePicker(picture: $picture)
                    BotField(title: "Name") {
                        TextField("Zum Beispiel: Reiseplaner", text: $name).textFieldStyle(.plain).focused($nameFocused).botInput()
                    }
                    BotField(title: "Wofür ist er da?", hint: "Ein Satz reicht. Daran erkennt Hermes, welche deiner Aufgaben zu ihm passen.") {
                        TextField("Zum Beispiel: Plant Reisen und vergleicht Preise.", text: $about, axis: .vertical).textFieldStyle(.plain).lineLimit(2...5).botInput()
                    }
                    BotField(title: "Anweisung (kann warten)", hint: "Wie er sich verhalten soll.") {
                        TextField("Zum Beispiel: Antworte kurz. Frag nach meinem Budget.", text: $soul, axis: .vertical).textFieldStyle(.plain).lineLimit(3...8).botInput()
                    }
                    BotField(title: "Kopie von", hint: source.isEmpty ? "Er startet frisch, mit den Skills und Werkzeugen, die Hermes jedem neuen Bot gibt." : "Er übernimmt Modell, Skills, Werkzeuge und Gedächtnis. Chats und Zeitpläne nicht.") {
                        Picker("Kopie von", selection: $source) {
                            Text("Niemandem, neu anfangen").tag("")
                            ForEach(center.all) { Text($0.name).tag($0.id) }
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize()
                    }
                }
                .padding(20)
            }
        }
        .onAppear { nameFocused = true }
        #if os(macOS)
        .frame(width: 520, height: 640)
        #endif
    }

    private func create() {
        busy = true; problem = nil
        Task {
            do {
                try await center.create(name: name, about: about, soul: soul, avatar: picture.png, copyOf: source.isEmpty ? nil : source)
                dismiss()
            } catch { problem = error.localizedDescription }
            busy = false
        }
    }
}

/// Another picture for a bot.
struct BotPictureSheet: View {
    var save: (Data) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picture = BotPicture.random
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        BotSheet(title: "Neues Bild", done: "Sichern", busy: busy, progress: "Wird gesichert …", problem: problem, finish: {
            guard let png = picture.png else { return }
            busy = true; problem = nil
            Task {
                do { try await save(png); dismiss() } catch { problem = error.localizedDescription }
                busy = false
            }
        }) { BotPicturePicker(picture: $picture).padding(20).frame(maxHeight: .infinity, alignment: .top) }
        #if os(macOS)
        .frame(width: 440, height: 300)
        #else
        .presentationDetents([.medium])
        #endif
    }
}

/// Something a bot does by itself.
struct BotJobSheet: View {
    var bot: HermesBot
    var save: (_ name: String, _ prompt: String, BotSchedule) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var prompt = ""
    @State private var schedule = BotSchedule()
    @State private var busy = false
    @State private var problem: String?

    private var time: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0, of: Date()) ?? Date() },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); schedule.hour = c.hour ?? 8; schedule.minute = c.minute ?? 0 })
    }

    var body: some View {
        BotSheet(title: "Neuer Zeitplan", done: "Anlegen", canFinish: !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, busy: busy,
                 progress: "Wird angelegt …", problem: problem, finish: {
            busy = true; problem = nil
            let title = name.trimmingCharacters(in: .whitespaces)
            Task {
                do { try await save(title.isEmpty ? String(prompt.prefix(40)) : title, prompt, schedule); dismiss() } catch { problem = error.localizedDescription }
                busy = false
            }
        }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    BotField(title: "Was soll \(bot.name) tun?", hint: "Die Antwort steht danach in seinen Chats.") {
                        TextField("Zum Beispiel: Fass meine Termine für heute zusammen.", text: $prompt, axis: .vertical).textFieldStyle(.plain).lineLimit(3...8).botInput()
                    }
                    BotField(title: "Wann?") {
                        HStack(spacing: 10) {
                            Picker("Wie oft", selection: $schedule.rhythm) { ForEach(BotSchedule.Rhythm.allCases) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
                            if schedule.rhythm == .weekly {
                                Picker("Tag", selection: $schedule.weekday) {
                                    ForEach(1...7, id: \.self) { Text(BotSchedule.weekdayNames[$0 - 1]).tag($0) }
                                }.labelsHidden().fixedSize()
                            }
                            if schedule.rhythm != .hourly { DatePicker("Uhrzeit", selection: time, displayedComponents: .hourAndMinute).labelsHidden() }
                        }
                    }
                    .onChange(of: schedule.rhythm) { _, rhythm in if rhythm == .hourly { schedule.minute = 0 } }
                    BotField(title: "Name (kann leer bleiben)") { TextField("Zum Beispiel: Morgenüberblick", text: $name).textFieldStyle(.plain).botInput() }
                }
                .padding(20)
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 400)
        #endif
    }
}

/// A sheet with a title and its two buttons, the same on Mac and iPhone.
struct BotSheet<Content: View>: View {
    var title: String
    var done: String
    var canFinish = true
    var busy = false
    var progress = ""
    var problem: String?
    /// Nil: there's only something to read.
    var finish: (() -> Void)?
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if finish != nil { Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction) }
                Spacer()
                Button(done) { if let finish { finish() } else { dismiss() } }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canFinish)
            }
            .overlay { Text(title).font(.ui(15).weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1).padding(.horizontal, 110) }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Rectangle().fill(Theme.line).frame(height: 1)
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
            if busy || problem != nil {
                HStack(spacing: 8) {
                    if busy { ProgressView().controlSize(.small); Text(progress) }
                    else if let problem { Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.peach); Text(problem).textSelection(.enabled) }
                    Spacer(minLength: 0)
                }
                .font(.ui(13)).foregroundStyle(Theme.text)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(Theme.card)
            }
        }
        .disabled(busy)
        .background(Theme.background)
        .workspaceColorScheme()
        .interactiveDismissDisabled(busy)
    }
}

// MARK: - Pictures

/// The faces Hermes gives its bots: a plain shape with two eyes.
struct BotFace: View, Equatable {
    enum Form: String, CaseIterable { case cloud, hexagon, square, circle, triangle }
    static let colors: [UInt32] = [0x4AAEDB, 0x4CE0AA, 0x50E04A, 0xF2C14E, 0xF28C4E, 0xDC4C6A, 0xB57BEE, 0x9AA3B2]
    var form: Form
    var color: UInt32

    var body: some View {
        GeometryReader { space in
            let size = min(space.size.width, space.size.height), eyes = form == .triangle ? 0.6 : form == .cloud ? 0.52 : 0.42
            Self.path(form, size).fill(Color(hex: color))
            ForEach([0.4, 0.6], id: \.self) { x in
                Circle().fill(Color(hex: 0xEBE2CC)).frame(width: size * 0.1)
                    .overlay { Circle().fill(Color(hex: 0x2A2A2A)).frame(width: size * 0.036).offset(x: -size * 0.014, y: -size * 0.012) }
                    .position(x: size * x, y: size * eyes)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private static func path(_ form: Form, _ size: CGFloat) -> Path {
        func rounded(_ points: [(Double, Double)], _ radius: Double) -> Path {
            var path = Path()
            let points = points.map { CGPoint(x: $0.0 * size, y: $0.1 * size) }, last = points[points.count - 1]
            path.move(to: CGPoint(x: (last.x + points[0].x) / 2, y: (last.y + points[0].y) / 2))
            for (i, point) in points.enumerated() { path.addArc(tangent1End: point, tangent2End: points[(i + 1) % points.count], radius: radius * size) }
            path.closeSubpath()
            return path
        }
        func circle(_ x: Double, _ y: Double, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: (x - r) * size, y: (y - r) * size, width: 2 * r * size, height: 2 * r * size)) }
        switch form {
        case .circle: return circle(0.5, 0.5, 0.4)
        case .square: return rounded([(0.13, 0.16), (0.87, 0.16), (0.87, 0.84), (0.13, 0.84)], 0.12)
        case .hexagon: return rounded([(0.5, 0.08), (0.87, 0.29), (0.87, 0.71), (0.5, 0.92), (0.13, 0.71), (0.13, 0.29)], 0.05)
        case .triangle: return rounded([(0.5, 0.06), (0.96, 0.86), (0.04, 0.86)], 0.1)
        case .cloud:
            var cloud = Path(roundedRect: CGRect(x: 0.08 * size, y: 0.44 * size, width: 0.84 * size, height: 0.36 * size), cornerRadius: 0.18 * size)
            for part in [circle(0.45, 0.38, 0.23), circle(0.7, 0.53, 0.2)] { cloud = Path(cloud.cgPath.union(part.cgPath)) }
            return cloud
        }
    }
}

enum BotPicture: Equatable {
    case face(BotFace)
    case photo(Data)

    static var random: BotPicture { .face(BotFace(form: BotFace.Form.allCases.randomElement()!, color: BotFace.colors.randomElement()!)) }

    @ViewBuilder func view() -> some View {
        switch self {
        case .face(let face): face
        case .photo(let data):
            if let image = PlatformImage.make(data) { Color.clear.aspectRatio(1, contentMode: .fit).overlay { image.resizable().scaledToFill() }.clipShape(Circle()) }
        }
    }

    /// Small enough for the hub (200 KB).
    @MainActor var png: Data? {
        for size in [256.0, 160, 96] {
            let renderer = ImageRenderer(content: view().frame(width: size, height: size))
            renderer.scale = 1
            let data = NSMutableData()
            guard let image = renderer.cgImage,
                  let out = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(out, image, nil)
            if CGImageDestinationFinalize(out), data.length <= 200_000 { return data as Data }
        }
        return nil
    }
}

struct BotPicturePicker: View {
    @Binding var picture: BotPicture
    #if os(macOS)
    @State private var importing = false
    #else
    @State private var photo: PhotosPickerItem?
    #endif

    private var face: BotFace { if case .face(let face) = picture { return face } else { return BotFace(form: .circle, color: BotFace.colors[0]) } }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            picture.view().frame(width: 96, height: 96).accessibilityLabel("Vorschau")
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(BotFace.Form.allCases, id: \.self) { form in
                        let selected = picture == .face(BotFace(form: form, color: face.color))
                        Button { picture = .face(BotFace(form: form, color: face.color)) } label: {
                            BotFace(form: form, color: face.color).frame(width: 30, height: 30).padding(4)
                                .background(selected ? Theme.cardStrong : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                        }
                        .accessibilityLabel(["cloud": "Wolke", "hexagon": "Sechseck", "square": "Quadrat", "circle": "Kreis", "triangle": "Dreieck"][form.rawValue]!)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                HStack(spacing: 6) {
                    ForEach(Array(BotFace.colors.enumerated()), id: \.element) { index, color in
                        let selected = picture == .face(BotFace(form: face.form, color: color))
                        Button { picture = .face(BotFace(form: face.form, color: color)) } label: {
                            Circle().fill(Color(hex: color)).frame(width: 18, height: 18).padding(3)
                                .overlay { if selected { Circle().strokeBorder(Theme.text, lineWidth: 1.5) } }.contentShape(Rectangle())
                        }
                        .accessibilityLabel("Farbe \(index + 1)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                #if os(macOS)
                Button("Eigenes Foto …") { importing = true }.font(.ui(13)).foregroundStyle(Theme.accentLight)
                #else
                PhotosPicker("Eigenes Foto …", selection: $photo, matching: .images).font(.ui(14)).foregroundStyle(Theme.accentLight)
                #endif
            }
            .buttonStyle(.plain)
        }
        #if os(macOS)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let allowed = url.startAccessingSecurityScopedResource()
            defer { if allowed { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url), PlatformImage.make(data) != nil { picture = .photo(data) }
        }
        #else
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task { if let data = try? await item.loadTransferable(type: Data.self), PlatformImage.make(data) != nil { picture = .photo(data) } }
        }
        #endif
    }
}

// MARK: - Small parts

struct BotField<Content: View>: View {
    var title: String
    var hint: String?
    var urgent = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.ui(13).weight(.medium)).foregroundStyle(Theme.text)
            content()
            if let hint { Text(hint).font(.ui(12)).foregroundStyle(urgent ? Theme.peach : Theme.soft).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BotTextEditor: View {
    @Binding var text: String
    var height: CGFloat

    var body: some View {
        TextEditor(text: $text).font(.ui(14)).foregroundStyle(Theme.text).scrollContentBackground(.hidden)
            .frame(height: height)
            .padding(6)
            .botCard(padding: 0)
    }
}

extension View {
    func botInput() -> some View { font(.ui(14)).foregroundStyle(Theme.text).padding(.horizontal, 12).padding(.vertical, 9).botCard(padding: 0) }

    func botCard(padding: CGFloat = 14) -> some View {
        self.padding(.horizontal, padding)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line).allowsHitTesting(false) }
    }
}

/// Rows in one card, with lines between them.
struct BotList<Item: Identifiable, Row: View>: View {
    var items: [Item]
    var row: (Item) -> Row
    init(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) { self.items = items; self.row = row }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id { Rectangle().fill(Theme.line).frame(height: 1) }
            }
        }
        .botCard()
    }
}

struct BotTapRow<Content: View>: View {
    var action: () -> Void
    @ViewBuilder var content: () -> Content
    var body: some View {
        Button(action: action) { content().frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}

struct BotSwitchRow: View {
    var title: String
    var about: String
    var note: String?
    var quietNote = false
    var on: Bool
    var canChange: Bool
    /// Shows more about it.
    var tap: (() -> Void)?
    var turn: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let tap { Button(action: tap) { words.contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityHint("Zeigt den Text") } else { words }
            BotToggle(title: title, on: on, canChange: canChange, turn: turn)
        }
        .padding(.vertical, 10)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.ui(14)).foregroundStyle(Theme.text)
            if !about.isEmpty { Text(about).font(.ui(12)).foregroundStyle(Theme.soft).lineLimit(2).multilineTextAlignment(.leading) }
            if let note { Text(note).font(.ui(12)).foregroundStyle(quietNote ? Theme.soft : Theme.peach) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BotToggle: View {
    var title: String
    var on: Bool
    var canChange: Bool
    var turn: (Bool) -> Void

    var body: some View {
        Toggle(title, isOn: Binding(get: { on }, set: turn)).labelsHidden().toggleStyle(.switch).tint(Theme.accent).disabled(!canChange)
            #if os(macOS)
            .controlSize(.small)
            #endif
    }
}

struct BotMissing: View {
    var body: some View { Text("Das sagt Hermes gerade nicht. Lade die Seite später neu.").font(.ui(13)).foregroundStyle(Theme.soft) }
}

/// The models Hermes can use for this bot, by provider.
struct BotModelMenu: View {
    var draft: BotDraft
    var load: (() async throws -> HermesModelCatalog)?
    var choose: (_ provider: String, _ model: String) -> Void
    @State private var catalog: HermesModelCatalog?

    private var usual: String { (catalog?.model).flatMap { $0.isEmpty ? nil : "Wie Hermes: \($0)" } ?? "Wie Hermes" }

    var body: some View {
        Menu {
            ForEach(catalog?.providers.filter { !$0.models.isEmpty } ?? []) { provider in
                Menu(provider.name) {
                    ForEach(provider.models, id: \.self) { model in
                        Toggle(model, isOn: Binding(get: { draft.model == model && draft.provider == provider.slug }, set: { _ in choose(provider.slug, model) }))
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(draft.model ?? usual).lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11)).foregroundStyle(Theme.soft)
            }
            .botInput()
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(maxWidth: 360)
        .disabled(catalog == nil)
        .task { catalog = try? await load?() }
        .accessibilityLabel("Modell: \(draft.model ?? "wie Hermes")")
    }
}
