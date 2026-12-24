import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

/// Everything about one of Hermes' bots, and everything you can change about it. The same page on Mac and iPhone.
struct BotPage: View {
    @ObservedObject var center: BotCenter
    var bot: HermesBot
    var startChat: () -> Void
    /// Goes on with one of its chats; nil where it can only be read.
    var open: (BotChat) -> (() -> Void)?
    var loadModels: (() async throws -> HermesModelCatalog)?

    enum Part: String, CaseIterable, Identifiable {
        case overview, chats, skills, tools, jobs, memory, log
        var id: String { rawValue }
        var title: String {
            switch self {
            case .overview: return "Übersicht"
            case .chats: return "Chats"
            case .skills: return "Skills"
            case .tools: return "Werkzeuge"
            case .jobs: return "Zeitpläne"
            case .memory: return "Gedächtnis"
            case .log: return "Protokoll"
            }
        }
    }

    @AppStorage("botPagePart") private var partName = Part.overview.rawValue
    @State private var problem: String?
    @State private var busy: String?
    @State private var changingPicture = false
    @State private var deleting = false

    private var part: Part { Part(rawValue: partName) ?? .overview }
    private var details: BotDetails? { center.details[bot.id] }
    private var isHermes: Bool { bot.id == BotCenter.hermes.id }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            WorkspacePaneHeader(section: "Bots", title: bot.name, leading: { EmptyView() }, actions: {
                PaneIconButton(title: "Neu laden", symbol: "arrow.clockwise") { Task { await center.load(bot.id) } }
            })
            #endif
            VStack(alignment: .leading, spacing: 16) {
                identity
                // All in sight: a row that scrolls hides the last ones.
                ViewThatFits(in: .horizontal) {
                    tabs(Part.allCases)
                    VStack(alignment: .leading, spacing: 4) { tabs(Array(Part.allCases.prefix(4))); tabs(Array(Part.allCases.dropFirst(4))) }
                }
                if let line = problem ?? (details == nil ? nil : center.problems[bot.id]) { warning(line) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .workspaceColumn()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.background)
        .disabled(busy != nil)
        .overlay {
            if let busy {
                VStack(spacing: 12) { ProgressView(); Text(busy).font(.ui(14)).foregroundStyle(Theme.text) }
                    .padding(24)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if center.isChanged(bot.id) { saveBar } }
        .task(id: bot.id) { problem = nil; await center.load(bot.id) }
        .sheet(isPresented: $changingPicture) {
            BotPictureSheet { data in try await center.change(bot.id, ["avatar": data.base64EncodedString()]) }
        }
    }

    private var deleteButton: some View {
        Button(role: .destructive) { deleting = true } label: { Text("Bot löschen …").font(.ui(13)).foregroundStyle(Theme.red) }
            .buttonStyle(.plain)
            .confirmationDialog("„\(bot.name)“ löschen?", isPresented: $deleting, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { run("\(bot.name) wird gesichert und gelöscht …") { try await center.delete(bot.id) } }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Seine Chats, sein Gedächtnis und seine Zeitpläne sind dann weg. Hermes packt vorher eine Sicherung auf dem Server.")
            }
    }

    private func run(_ what: String? = nil, _ work: @escaping () async throws -> Void) {
        problem = nil
        busy = what
        Task {
            do { try await work() } catch is CancellationError {} catch { problem = error.localizedDescription }
            busy = nil
        }
    }

    // MARK: Top

    private var identity: some View {
        HStack(spacing: 14) {
            if isHermes || !center.canChange { BotAvatar(bot: bot, size: 56) }
            else {
                Button { changingPicture = true } label: {
                    BotAvatar(bot: bot, size: 56).overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.text)
                            .frame(width: 20, height: 20)
                            .background(Theme.raised, in: Circle())
                            .overlay { Circle().strokeBorder(Theme.line) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Bild ändern").accessibilityLabel("Bild ändern")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(bot.name).font(.heading(24)).foregroundStyle(Theme.text).lineLimit(1)
                Text(usage).font(.ui(13)).foregroundStyle(Theme.soft).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(action: startChat) {
                Label("Chat", systemImage: "square.and.pencil").font(.ui(13).weight(.medium)).foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Neuer Chat mit \(bot.name)")
        }
    }

    private func tabs(_ parts: [Part]) -> some View {
        HStack(spacing: 4) {
            ForEach(parts) { item in
                Button { partName = item.rawValue } label: {
                    Text(item.title).font(.ui(Self.phone ? 15 : 13)).fixedSize()
                        .foregroundStyle(part == item ? Theme.text : Theme.soft)
                        .padding(.horizontal, 10).frame(height: Self.phone ? 36 : 28)
                        .background(part == item ? Theme.cardStrong : .clear, in: RoundedRectangle(cornerRadius: Self.phone ? 9 : 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(part == item ? .isSelected : [])
            }
        }
    }

    #if os(iOS)
    private static let phone = true
    #else
    private static let phone = false
    #endif

    private var usage: String {
        guard let details else { return isHermes ? "Dein Haupt-Agent" : " " }
        guard let use = details.usage else { return "Wie viel er arbeitet, sagt Hermes gerade nicht." }
        guard use.calls > 0 else { return "In den letzten 30 Tagen nicht benutzt" }
        let format = IntegerFormatStyle<Int>.number.locale(Locale(identifier: "de"))
        return "30 Tage: \(use.calls.formatted(format)) \(use.calls == 1 ? "Antwort" : "Antworten"), \(use.tokens.formatted(format.notation(.compactName))) Tokens"
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.peach)
            Text(text).foregroundStyle(Theme.text).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(.ui(13))
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
    }

    private var saveBar: some View {
        HStack(spacing: 10) {
            Text("Noch nicht gesichert").font(.ui(13)).foregroundStyle(Theme.soft)
            Spacer(minLength: 8)
            Button("Verwerfen") { center.drafts[bot.id] = nil; problem = nil }
            Button("Sichern") { run("Wird gesichert …") { try await center.save(bot.id) } }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .workspaceColumn()
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    // MARK: Parts

    @ViewBuilder private var content: some View {
        switch part {
        case .chats: BotChats(center: center, bot: bot, open: open).id(bot.id)
        case .log: BotLog(center: center, bot: bot).id(bot.id)
        default:
            if let details {
                ScrollView {
                    Group {
                        switch part {
                        case .skills: BotSkills(center: center, bot: bot, skills: details.skills, turn: turn).id(bot.id)
                        case .tools: tools(details)
                        case .jobs: BotJobs(center: center, bot: bot, details: details, run: { work in run(nil, work) }).id(bot.id)
                        case .memory: memory(details)
                        default: overview(details)
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                    .workspaceColumn()
                }
                #if os(iOS)
                .refreshable { await center.load(bot.id) }
                .scrollDismissesKeyboard(.interactively)
                #endif
            } else if let line = center.problems[bot.id] {
                VStack(spacing: 14) {
                    WorkspaceEmptyState(title: "Ich komme nicht an \(bot.name)", subtitle: line, symbol: "wifi.exclamationmark")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Noch mal versuchen") { Task { await center.refresh(); await center.load(bot.id) } }
                }
            } else { ProgressView() }
        }
    }

    /// Edits go into a draft; "Sichern" sends them.
    private func edit(_ field: WritableKeyPath<BotDraft, String>) -> Binding<String> {
        Binding(get: { (center.drafts[bot.id] ?? center.details[bot.id].map(BotDraft.init))?[keyPath: field] ?? "" },
                set: { new in change { $0[keyPath: field] = new } })
    }

    private func change(_ edit: (inout BotDraft) -> Void) {
        guard let details, center.canChange else { return }
        var draft = center.drafts[bot.id] ?? BotDraft(details)
        edit(&draft)
        center.drafts[bot.id] = draft == BotDraft(details) ? nil : draft
    }

    private func turn(_ kind: BotCenter.Switch, _ name: String, _ on: Bool) {
        run { try await center.turn(kind, name, on: on, for: bot.id) }
    }

    @ViewBuilder private func overview(_ details: BotDetails) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            if !isHermes {
                BotField(title: "Name") { TextField("Name", text: edit(\.name)).textFieldStyle(.plain).botInput() }
                BotField(title: "Wofür ist er da?",
                         hint: edit(\.about).wrappedValue.isEmpty ? "Fehlt noch. Ohne diesen Satz schlägt Hermes ihn nie für deine Aufgaben vor." : "Daran erkennt Hermes, welche deiner Aufgaben zu ihm passen.",
                         urgent: edit(\.about).wrappedValue.isEmpty) {
                    TextField("Zum Beispiel: Plant Reisen und vergleicht Preise.", text: edit(\.about), axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...6).botInput()
                }
            }
            BotField(title: "Anweisung", hint: "Wie er sich verhält. Gilt in jedem Chat mit ihm.") {
                BotTextEditor(text: edit(\.soul), height: 240)
            }
            BotField(title: "Modell") { BotModelMenu(draft: center.drafts[bot.id] ?? BotDraft(details), load: loadModels) { provider, model in
                change { $0.provider = provider; $0.model = model }
            } }
            if !isHermes, center.canChange {
                deleteButton
            }
        }
        .disabled(!center.canChange)
    }

    @ViewBuilder private func tools(_ details: BotDetails) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let tools = details.tools {
                Text("Was er benutzen darf. Eine Änderung gilt ab dem nächsten neuen Chat.").font(.ui(13)).foregroundStyle(Theme.soft).padding(.bottom, 4)
                BotList(tools.filter { $0.name != "memory" }) { tool in  // has its own page
                    BotSwitchRow(title: tool.words.title, about: tool.words.about, note: tool.enabled && !tool.ready ? "Braucht noch eine Anmeldung in Hermes." : nil,
                                 on: tool.enabled, canChange: center.canChange) { turn(.tools, tool.name, $0) }
                }
            } else { BotMissing() }
            if let servers = details.servers {
                SectionLabel("Verbundene Dienste (MCP)").padding(.top, 18).padding(.bottom, 2)
                if servers.isEmpty { Text("Noch keine. Du verbindest sie in Hermes.").font(.ui(13)).foregroundStyle(Theme.soft) }
                else {
                    BotList(servers) { server in
                        BotSwitchRow(title: server.name, about: "", on: server.enabled, canChange: center.canChange) { turn(.servers, server.name, $0) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func memory(_ details: BotDetails) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                BotList([bot]) { _ in
                    BotSwitchRow(title: "Gedächtnis", about: details.memory.on ? "Er liest das hier vor jedem Chat und ergänzt es selbst." : "Aus: Er vergisst nach jedem Chat alles.",
                                 on: details.memory.on, canChange: center.canChange) { on in run { try await center.change(bot.id, ["memory_on": on]) } }
                }
                if let service = details.memory.provider {
                    Text("Dazu merkt er sich Dinge bei „\(service)“. Die stehen nicht hier.").font(.ui(12)).foregroundStyle(Theme.soft)
                }
            }
            Group {
                BotField(title: "Was er sich gemerkt hat", hint: length(edit(\.notes).wrappedValue, details.memory.notes_limit)) {
                    BotTextEditor(text: edit(\.notes), height: 200)
                }
                BotField(title: "Was er über dich weiß", hint: length(edit(\.user).wrappedValue, details.memory.user_limit)) {
                    BotTextEditor(text: edit(\.user), height: 150)
                }
                Text("Zwischen zwei Einträgen steht eine Zeile mit §.").font(.ui(12)).foregroundStyle(Theme.soft)
            }
            .opacity(details.memory.on ? 1 : 0.6)
            .disabled(!center.canChange)
        }
    }

    private func length(_ text: String, _ limit: Int) -> String { "\(text.count.formatted()) von \(limit.formatted()) Zeichen" }
}

// MARK: - Chats

/// Every chat it had, wherever that was. Tapping one shows it.
private struct BotChats: View {
    @ObservedObject var center: BotCenter
    var bot: HermesBot
    var open: (BotChat) -> (() -> Void)?
    @State private var chats: [BotChat]?
    @State private var offset = 0
    @State private var more = false
    @State private var loading = false
    @State private var problem: String?
    @State private var reading: BotChat?

    var body: some View {
        Group {
            if let reading { BotChatReader(center: center, bot: bot, chat: reading, goOn: open(reading)) { self.reading = nil } }
            else if let chats, !chats.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(chats) { chat in
                            BotTapRow { reading = chat } content: { row(chat) }
                            if chat.id != chats.last?.id { Rectangle().fill(Theme.line).frame(height: 1) }
                        }
                    }
                    .botCard()
                    .padding(.horizontal, 16).padding(.top, 4)
                    .workspaceColumn()
                    if more {
                        Button(loading ? "Lädt …" : "Mehr laden") { Task { await load() } }.disabled(loading).padding(.top, 10)
                    }
                    Color.clear.frame(height: 24)
                }
            } else if let problem { WorkspaceEmptyState(title: "Chats sind gerade nicht da", subtitle: problem, symbol: "wifi.exclamationmark") }
            else if chats != nil { WorkspaceEmptyState(title: "Noch keine Chats", subtitle: "Schreib \(bot.name) etwas, dann steht es hier.", symbol: "text.bubble") }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task { if chats == nil { await load() } }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await center.chats(of: bot.id, after: offset)
            let known = Set((chats ?? []).map(\.id))
            chats = (chats ?? []) + page.chats.filter { !known.contains($0.id) }
            offset += 50
            more = page.more
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    private func row(_ chat: BotChat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(chat.name).font(.ui(14).weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 4)
                Text(RelativeAge.short(Date(timeIntervalSince1970: chat.last))).font(.ui(12)).monospacedDigit().foregroundStyle(Theme.soft)
            }
            Text("\(chat.place) · \(chat.messages) \(chat.messages == 1 ? "Nachricht" : "Nachrichten")").font(.ui(12)).foregroundStyle(Theme.soft)
        }
    }
}

private extension BotChat {
    var name: String { title ?? (preview.isEmpty ? "Ohne Titel" : preview) }
}

private struct BotChatReader: View {
    @ObservedObject var center: BotCenter
    var bot: HermesBot
    var chat: BotChat
    var goOn: (() -> Void)?
    var close: () -> Void
    @State private var messages: [BotChatMessage]?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: close) { Label("Alle Chats", systemImage: "chevron.left").font(.ui(13)) }.buttonStyle(.plain).foregroundStyle(Theme.accentLight)
                    #if os(macOS)
                    .keyboardShortcut(.cancelAction)
                    #endif
                Text(chat.name).font(.ui(13).weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 4)
                if let goOn { Button("Weiterschreiben", action: goOn).font(.ui(13)).buttonStyle(.plain).foregroundStyle(Theme.accentLight).fixedSize() }
            }
            .padding(.horizontal, 16).padding(.bottom, 10)
            .workspaceColumn()
            if let messages {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if messages.isEmpty { Text("Hier steht nichts.").font(.ui(13)).foregroundStyle(Theme.soft) }
                        ForEach(Array(messages.enumerated()), id: \.offset) { _, message in bubble(message) }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 24)
                    .workspaceColumn()
                }
                .defaultScrollAnchor(.bottom)
            } else if let problem { WorkspaceEmptyState(title: "Der Chat ist gerade nicht da", subtitle: problem, symbol: "wifi.exclamationmark") }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task {
            do { messages = try await center.messages(of: bot.id, chat: chat.id) }
            catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }

    @ViewBuilder private func bubble(_ message: BotChatMessage) -> some View {
        switch message.role {
        case "user":
            Text(message.text).font(.ui(14)).foregroundStyle(Theme.text).textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 40)
        case "tool":
            Label(message.tool ?? "Werkzeug", systemImage: "wrench.and.screwdriver").font(.ui(12)).foregroundStyle(Theme.soft).help(message.text)
        default: MarkdownText(text: message.text)
        }
    }
}

// MARK: - Skills

private struct BotSkills: View {
    @ObservedObject var center: BotCenter
    var bot: HermesBot
    var skills: [BotDetails.Skill]?
    var turn: (BotCenter.Switch, String, Bool) -> Void
    @State private var search = ""
    @State private var reading: BotDetails.Skill?

    /// What it learned itself comes first.
    private func groups(_ skills: [BotDetails.Skill]) -> [(title: String, skills: [BotDetails.Skill])] {
        let found = skills.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.about.localizedCaseInsensitiveContains(search) }
        let own = found.filter { $0.origin == "agent" }
        let rest = Dictionary(grouping: found.filter { $0.origin != "agent" }) { $0.category ?? "" }
        return (own.isEmpty ? [] : [("Selbst gelernt", own)]) + rest.keys.sorted { ($0.isEmpty ? 1 : 0, $0) < ($1.isEmpty ? 1 : 0, $1) }.map { key in
            (key.isEmpty ? "Weitere" : key.split(separator: "-").map { $0 == "ai" ? "AI" : $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " "), rest[key]!)
        }
    }

    var body: some View {
        if let skills {
            LazyVStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Theme.soft)
                    TextField("Skills durchsuchen", text: $search).textFieldStyle(.plain).font(.ui(14))
                    Text("\(skills.filter(\.enabled).count) von \(skills.count) an").font(.ui(12)).foregroundStyle(Theme.soft).fixedSize()
                }
                .botInput()
                let groups = groups(skills)
                if groups.isEmpty { Text(skills.isEmpty ? "Er hat noch keine Skills." : "Nichts gefunden.").font(.ui(13)).foregroundStyle(Theme.soft).padding(.top, 8) }
                ForEach(groups, id: \.title) { group in
                    SectionLabel(group.title).padding(.top, 12)
                    BotList(group.skills) { skill in
                        BotSwitchRow(title: skill.name, about: skill.about, note: skill.uses > 0 ? "\(skill.uses)-mal benutzt" : nil, quietNote: true,
                                     on: skill.enabled, canChange: center.canChange, tap: { reading = skill }) { turn(.skills, skill.name, $0) }
                    }
                }
            }
            .sheet(item: $reading) { skill in
                BotSkillSheet(name: skill.name) { try await center.skillText(of: bot.id, skill.name) }
            }
        } else { BotMissing() }
    }
}

private struct BotSkillSheet: View {
    var name: String
    var load: () async throws -> String
    @State private var text: String?
    @State private var problem: String?

    var body: some View {
        BotSheet(title: name, done: "Fertig") {
            ScrollView {
                if let text { Text(text).font(.code(12)).foregroundStyle(Theme.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16) }
                else if let problem { Text(problem).font(.ui(13)).foregroundStyle(Theme.soft).padding(24) }
                else { ProgressView().padding(24) }
            }
        }
        .task { do { text = try await load() } catch { problem = error.localizedDescription } }
        #if os(macOS)
        .frame(width: 640, height: 520)
        #endif
    }
}

// MARK: - Schedules

private struct BotJobs: View {
    @ObservedObject var center: BotCenter
    var bot: HermesBot
    var details: BotDetails
    var run: (@escaping () async throws -> Void) -> Void
    @State private var adding = false
    @State private var deleting: BotDetails.Job?

    /// How far Hermes' clock is ahead of this device's.
    private var ahead: Int { details.utc_offset - TimeZone.current.secondsFromGMT() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let jobs = details.jobs {
                HStack(alignment: .firstTextBaseline) {
                    Text(jobs.isEmpty ? "Lass ihn etwas von allein tun, zum Beispiel jeden Morgen deinen Tag zusammenfassen." : "Das macht er von allein.")
                        .font(.ui(13)).foregroundStyle(Theme.soft)
                    Spacer(minLength: 8)
                    if center.canChange { Button { adding = true } label: { Label("Neuer Zeitplan", systemImage: "plus").font(.ui(13)) }.fixedSize() }
                }
                if !jobs.isEmpty { BotList(jobs) { row($0) } }
            } else { BotMissing() }
        }
        .sheet(isPresented: $adding) {
            BotJobSheet(bot: bot) { name, prompt, schedule in
                try await center.addJob(to: bot.id, name: name, prompt: prompt, when: schedule.cron(ahead: ahead))
            }
        }
    }

    private func more(_ job: BotDetails.Job) -> some View {
        let asking = Binding(get: { deleting?.id == job.id }, set: { if !$0 { deleting = nil } })
        return Menu {
            Button { run { try await center.job(job.id, .run, of: bot.id) } } label: { Label("Jetzt ausführen", systemImage: "play") }
            Button(role: .destructive) { deleting = job } label: { Label("Löschen …", systemImage: "trash") }
        } label: { Image(systemName: "ellipsis").foregroundStyle(Theme.soft).frame(width: 28, height: 24).contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Mehr zu \(job.name)")
            .confirmationDialog("„\(job.name)“ löschen?", isPresented: asking, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { run { try await center.deleteJob(job.id, of: bot.id) } }
                Button("Abbrechen", role: .cancel) {}
            }
    }

    private func row(_ job: BotDetails.Job) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(job.name).font(.ui(14).weight(.medium)).foregroundStyle(Theme.text)
                Text(job.prompt).font(.ui(13)).foregroundStyle(Theme.soft).lineLimit(3)
                Text(BotSchedule.text(for: job.when, ahead: ahead) + (next(job).map { " · nächstes Mal \($0)" } ?? "")).font(.ui(12)).foregroundStyle(Theme.text)
                if let last = last(job) { Text(last).font(.ui(12)).foregroundStyle(job.error == nil ? Theme.soft : Theme.peach).lineLimit(3) }
            }
            Spacer(minLength: 8)
            if center.canChange {
                more(job)
            }
            BotToggle(title: job.name, on: job.enabled, canChange: center.canChange) { on in run { try await center.job(job.id, on ? .resume : .pause, of: bot.id) } }
        }
        .padding(.vertical, 10)
    }

    private func next(_ job: BotDetails.Job) -> String? {
        guard job.enabled, let date = BotDetails.date(job.next) else { return nil }
        return Self.when(date)
    }

    private func last(_ job: BotDetails.Job) -> String? {
        guard let date = BotDetails.date(job.last) else { return nil }
        return "Zuletzt \(Self.when(date)): " + (job.error ?? (job.status == "ok" || job.status == nil ? "hat geklappt" : job.status!))
    }

    private static func when(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de"); f.timeStyle = .short; f.dateStyle = .medium; f.doesRelativeDateFormatting = true
        f.formattingContext = .middleOfSentence  // "morgen", not "Morgen"
        return f.string(from: date)
    }
}

// MARK: - Log

private struct BotLog: View {
    @ObservedObject var center: BotCenter
    var bot: HermesBot
    @State private var errors = false
    @State private var lines: [String]?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Picker("Zeigen", selection: $errors) { Text("Alles").tag(false); Text("Nur Fehler").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 190)
                Spacer(minLength: 4)
                Button { Task { await load() } } label: { Label("Neu laden", systemImage: "arrow.clockwise").font(.ui(13)) }
            }
            .padding(.horizontal, 16)
            .workspaceColumn()
            if let lines, !lines.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.code(11)).foregroundStyle(line.contains(" ERROR ") ? Theme.red : line.contains(" WARNING ") ? Theme.peach : Theme.text)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                }
                .defaultScrollAnchor(.bottom)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 16).padding(.bottom, 16)
                .workspaceColumn()
            } else if let problem { WorkspaceEmptyState(title: "Das Protokoll ist gerade nicht da", subtitle: problem, symbol: "wifi.exclamationmark") }
            else if lines != nil { WorkspaceEmptyState(title: errors ? "Keine Fehler" : "Noch nichts passiert", subtitle: errors ? "So soll es sein." : "Hier steht, was er im Hintergrund macht.", symbol: "checkmark.circle") }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task(id: errors) { await load() }
    }

    private func load() async {
        do { lines = try await center.log(of: bot.id, errors: errors); problem = nil }
        catch is CancellationError {} catch { problem = error.localizedDescription; lines = nil }
    }
}
