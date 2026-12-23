import SwiftUI
import PhotosUI
import WebKit
import UniformTypeIdentifiers
#if canImport(GooglyShared)
import GooglyShared
#endif

/// Chat with Keramik, like T3 Code: threads, a composer with attachments, model picker and web search.
struct ChatTab: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var ui: WorkspaceUI
    var info: HeaderInfo
    #if os(macOS)
    @Binding var liveScreen: Bool
    @State private var width: CGFloat = 900
    private var selected: UUID? {
        get { model.selectedWorkspaceThread }
        nonmutating set { model.selectedWorkspaceThread = newValue }
    }
    #else
    @State private var selected: UUID?
    #endif
    #if os(iOS)
    @State private var composingNew = false
    @State private var modelFilter: String?

    private func matchingThreads(in visibleThreads: [ChatThread]) -> [ChatThread] {
        let searchActive = ui.search.contains { $0 != " " }
        return visibleThreads.filter { thread in
            guard modelFilter == nil || thread.model == modelFilter else { return false }
            return !searchActive || ui.matches(thread.title, thread.messages.suffix(20).map(\.text).joined(separator: " "))
        }
    }
    #endif

    var body: some View {
        #if os(iOS)
        NavigationStack {
            VStack(spacing: 0) {
                header
                threadList
            }
            .background(Theme.background)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: Binding(get: { selected != nil || composingNew },
                                                        set: { if !$0 { selected = nil; composingNew = false } })) {
                ConversationView(model: model, threadID: $selected, focusOnAppear: composingNew)
                    .toolbarBackground(Theme.panel, for: .navigationBar)
                    .onAppear { ui.inDetail = true }
                    .onDisappear { ui.inDetail = false }
            }
        }
        .onChange(of: ui.composeCount) { _, _ in newChat() }
        .onChange(of: ui.requestedChat, initial: true) { _, chat in if let chat { selected = chat; ui.requestedChat = nil } }
        #else
        HStack(spacing: 0) {
            ConversationView(model: model, threadID: $model.selectedWorkspaceThread, composeCount: ui.composeCount,
                             layoutControls: AnyView(liveScreenButton))
                .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            if liveScreen {
                Rectangle().fill(Theme.line).frame(width: 1)
                MacHermesScreenPane(model: model, close: { liveScreen = false }, move: model.detachHermesScreen)
                    .frame(minWidth: 260, idealWidth: 400, maxWidth: 440)
                    .environment(\.paneLeadingInset, 0)
            }
        }
        // Too narrow for sidebar, chat and live screen together: whatever was opened last wins.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: liveScreen) { _, open in if open, width < 700 { ui.sidebarVisible = false } }
        .onChange(of: ui.sidebarVisible) { _, open in if open, width < 957 { liveScreen = false } }
        .onChange(of: ui.requestedChat, initial: true) { _, chat in if let chat { selected = chat; ui.requestedChat = nil } }
        .onChange(of: ui.composeCount) { _, _ in newChat() }
        #endif
    }

    #if os(macOS)
    private var liveScreenButton: some View {
        PaneIconButton(title: "Hermes-Bildschirm live", symbol: "display", selected: liveScreen || model.hermesScreenDetached) {
            if liveScreen { liveScreen = false }
            else { model.openHermesScreen?(selected) }
        }
        .overlay(alignment: .topTrailing) {
            if let thread = model.hermesScreenThread(), model.screenTool(for: thread) != nil {
                Circle().fill(Theme.green).frame(width: 6, height: 6).allowsHitTesting(false)
            }
        }
    }
    #endif

    private func newChat() {
        ui.endSearch()
        selected = nil
        #if os(iOS)
        composingNew = true
        #endif
    }

    #if os(iOS)
    private var header: some View {
        TabHeader(ui: ui, model: model, tab: .chat, connectionName: info.connectionName, onSettings: info.onSettings) {
            let usedModels = Array(Set(model.snapshot.threads.lazy.filter { !$0.deleted }.map(\.model))).sorted()
            if usedModels.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Menu {
                            Button("Alle Modelle") { modelFilter = nil }
                            ForEach(usedModels, id: \.self) { id in
                                Button(model.modelName(id)) { modelFilter = id }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(modelFilter.map { id in model.modelName(id) } ?? "Alle Modelle")
                                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                            }
                            .font(.ui(15))
                            .foregroundStyle(modelFilter == nil ? Theme.soft : Theme.text)
                            .padding(.horizontal, 16)
                            .frame(height: 38)
                            .background(Theme.card, in: Capsule())
                            .overlay(Capsule().stroke(Theme.card))
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .fixedSize()
                    }
                }
            }
        }
    }

    private var threadList: some View {
        let visibleThreads = model.snapshot.visibleThreads
        let threads = matchingThreads(in: visibleThreads)
        return Group {
            if visibleThreads.isEmpty {
                WorkspaceEmptyState(title: "Noch keine Chats", subtitle: "Frag Keramik etwas oder häng Bilder, PDFs und Dateien an.")
            } else if threads.isEmpty {
                WorkspaceEmptyState(title: "Nichts gefunden", subtitle: "Versuch ein anderes Wort.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(threads) { thread in
                            Button { selected = thread.id; composingNew = false } label: {
                                ThreadRow(thread: thread, modelName: model.modelName(thread.model), bots: model.bots, selected: selected == thread.id)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) { delete(thread) } label: { Label("Löschen", systemImage: "trash") }
                            }
                        }
                    }
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private func delete(_ thread: ChatThread) {
        if selected == thread.id { selected = nil }
        model.delete(thread)
    }
    #endif
}

#if os(iOS)
/// A thread row like T3 Code: badge, big title, a subtitle line, time on the right.
private struct ThreadRow: View {
    var thread: ChatThread
    var modelName: String
    var bots: [HermesBot]
    var selected = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Group {
                    if HermesBot.id(in: thread.model) == nil { AppMark(size: 30, busy: thread.isStreaming) }
                    else { ChatPartnerIcon(model: thread.model, bots: bots, size: 34).frame(width: 30) }
                }
                .padding(.top, 2)
                VStack(alignment: .leading, spacing: 6) {
                    Text(thread.title)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if HermesBot.isHermes(thread.model) { HermesModelIcon(size: 14) }
                        else { Image(systemName: "cpu").font(.system(size: 12)) }
                        Text(thread.hermesOptions?.model ?? modelName)
                        if thread.webSearch { Image(systemName: "globe").font(.system(size: 12)) }
                        if thread.messages.contains(where: { !$0.attachments.isEmpty }) { Image(systemName: "paperclip").font(.system(size: 12)) }
                    }
                    .font(.ui(14))
                    .foregroundStyle(Theme.soft)
                    .lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 10) {
                    Text(RelativeAge.short(thread.updatedAt)).font(.ui(14)).foregroundStyle(Theme.soft)
                    if thread.isStreaming {
                        ProgressView().controlSize(.small)
                    } else if thread.messages.last?.status == .failed {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.peach)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(selected ? Theme.cardStrong : Color.clear)
            .contentShape(Rectangle())
            Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 66)
        }
    }

}
#endif

/// One conversation plus the composer.
struct ConversationView: View {
    @ObservedObject var model: WorkspaceModel
    @Binding var threadID: UUID?
    var focusOnAppear = false
    var composeCount = 0
    var layoutControls: AnyView?
    #if os(macOS)
    @StateObject private var dictation = MacChatDictation()
    #endif
    @State private var showModelPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var importing = false
    @FocusState private var composerFocused: Bool

    #if os(macOS)
    private static let contentWidth = MacChrome.contentWidth
    #else
    private static let contentWidth: CGFloat = 820
    #endif

    private var thread: ChatThread? { model.thread(threadID) }
    private var composerDraft: WorkspaceChatDraft { model.chatDrafts[threadID] ?? .init() }
    private var draftBinding: Binding<String> {
        let target = threadID
        return Binding(
            get: { model.chatDrafts[target]?.text ?? "" },
            set: { model.chatDrafts[target, default: .init()].text = $0 }
        )
    }
    private var currentModel: String { composerDraft.model ?? thread?.model ?? model.defaultModel }

    private var withHermes: Bool { HermesBot.isHermes(currentModel) }
    private var bot: HermesBot? { HermesBot.id(in: currentModel).map { id in model.bots.first { $0.id == id } ?? HermesBot(id: id, name: id) } }
    /// Your usual partner, Hermes and its bots, for a new chat.
    private var partners: [(model: String, name: String)] {
        guard !model.bots.isEmpty else { return [] }
        var ids = [model.defaultModel]
        if !withoutHermes, !ids.contains("hermes") { ids.append("hermes") }
        return (ids + model.bots.map(\.model)).map { ($0, model.modelName($0)) }
    }
    private var withoutHermes: Bool { !model.models.contains { $0.id == "hermes" } }
    private func choosePartner(_ id: String) {
        model.chatDrafts[threadID, default: .init()].model = id
        model.chatDrafts[threadID]?.hermesOptions = nil
    }

    private var hermesOptions: HermesChatOptions { composerDraft.hermesOptions ?? thread?.hermesOptions ?? HermesChatOptions() }
    private var webSearch: Bool { composerDraft.webSearch ?? thread?.webSearch ?? false }
    /// Working in the Mac's apps: a switch in the composer, not a model.
    private var onMac: Bool { currentModel == ChatModelInfo.computer.id }
    private var canWorkOnMac: Bool { model.models.contains(.computer) }
    private func toggleOnMac() {
        model.chatDrafts[threadID, default: .init()].model = onMac ? model.defaultModel : ChatModelInfo.computer.id
    }
    private var placeholder: String {
        if onMac { return "Was soll ich am Mac erledigen?" }
        return withHermes ? "Nachricht an \(bot?.name ?? "Hermes") …" : "Frag Keramik etwas oder gib eine Aufgabe …"
    }
    private var currentModelLabel: String {
        if withHermes { return hermesOptions.model ?? bot?.name ?? "Hermes" }
        return model.modelName(currentModel)
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            WorkspacePaneHeader(section: withHermes ? bot?.name ?? "Hermes" : "Keramik", title: thread?.title ?? "Neuer Chat", leading: {
                ChatPartnerIcon(model: currentModel, bots: model.bots, size: bot == nil ? 17 : 22)
            }, actions: { layoutControls })
            #endif
            messages
            composer
        }
        .background(Theme.background)
        #if os(iOS)
        .navigationTitle(thread?.title ?? "Neuer Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let open = model.openHermesScreen {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { open(threadID) } label: { Image(systemName: "display") }
                        .accessibilityLabel("Hermes Live-Bildschirm öffnen")
                }
            }
            if let startCall = model.startCall {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { startCall(threadID) } label: { Image(systemName: "phone") }
                        .accessibilityLabel("Keramik anrufen")
                }
            }
        }
        #endif
        #if os(macOS)
        .sheet(isPresented: $showModelPicker) { modelPicker }
        .onDisappear { dictation.stop() }
        #else
        .sheet(isPresented: $showModelPicker) {
            modelPicker.presentationDetents([.large])
        }
        #endif
        #if os(macOS)
        .onChange(of: threadID) { _, _ in dictation.stop() }
        #endif
        .onAppear {
            if focusOnAppear { composerFocused = true }
        }
        .task(id: composeCount) {
            guard composeCount > 0 else { return }
            composerFocused = false
            await Task.yield()
            guard !Task.isCancelled else { return }
            composerFocused = true
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            let target = threadID
            for item in items { Task { await importPhoto(item, target: target) } }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            let target = threadID
            if case .success(let urls) = result {
                for url in urls { Task { await importFile(url, target: target) } }
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            let target = threadID
            for provider in providers { Task { await importProvider(provider, target: target) } }
            return true
        }
    }

    // MARK: Messages

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let thread, !thread.messages.isEmpty {
                        ForEach(thread.messages) { message in
                            if let tool = model.liveTools[message.id], let open = model.openHermesScreen {
                                HermesLiveToolRow(tool: tool) { open(threadID) }
                            }
                            MessageBubble(model: model, message: message).id(message.id)
                        }
                    } else if !onMac, model.connected, !partners.isEmpty {
                        VStack(spacing: 22) {
                            VStack(spacing: 10) {
                                Text("Mit wem willst du reden?").font(.heading(22)).foregroundStyle(Theme.text)
                                Text(bot.map { $0.about ?? "Ein eigener Bot aus deinem Hermes." } ?? "Frag was, oder gib eine Aufgabe ab.")
                                    .font(.ui(14)).foregroundStyle(Theme.soft).multilineTextAlignment(.center)
                                    .lineLimit(3, reservesSpace: true)
                                    .frame(maxWidth: 460, alignment: .top)
                            }
                            ChatPartnerPicker(partners: partners, bots: model.bots, selected: currentModel, choose: choosePartner)
                        }
                        .frame(maxWidth: .infinity, minHeight: 360)
                    } else {
                        WorkspaceEmptyState(title: onMac ? "Was soll ich am Mac erledigen?" : "Worüber wollen wir reden?",
                                        subtitle: onMac ? "Ich arbeite im Hintergrund in deinen Apps. Maus und Fenster bleiben bei dir."
                                                  : model.connected ? "Frag mich was, oder häng ein Bild, PDF oder eine Datei an."
                                                                  : "Zum Chatten brauche ich die Verbindung zu deinem Mac.")
                            .frame(minHeight: 360)
                    }
                    if let threadID, let respond = model.answerHermesApproval {
                        ForEach(model.hermesApprovals.filter { $0.threadID == threadID }) { approval in
                            WorkspaceHermesPromptCard(prompt: approval.prompt) { answer in
                                try await respond(approval, answer)
                            }
                        }
                    }
                    Color.clear.frame(height: 4).id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: Self.contentWidth)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: thread?.messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: model.streaming) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: model.hermesApprovals.filter { $0.threadID == threadID }) { _, approvals in
                if !approvals.isEmpty { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = composerDraft.error {
                Text(error).font(.ui(12)).foregroundStyle(Theme.peach)
            }
            if !composerDraft.attachments.isEmpty || composerDraft.uploads > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(composerDraft.attachments) { attachment in
                            AttachmentChip(attachment: attachment) {
                                model.chatDrafts[threadID, default: .init()].attachments.removeAll { $0.id == attachment.id }
                            }
                        }
                        if composerDraft.uploads > 0 { ProgressView().controlSize(.small).padding(.horizontal, 8) }
                    }
                }
            }
            TextField(placeholder, text: draftBinding, axis: .vertical)
                .lineLimit(1...10)
                .font(.ui(15))
                .textFieldStyle(.plain)
                .focused($composerFocused)
                .onSubmit(send)
                #if os(macOS)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    send(); return .handled
                }
                .frame(minHeight: 44, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture { composerFocused = true }
                #endif
            HStack(spacing: Self.touch ? 10 : 4) {
                if !onMac { Menu {
                    PhotosPicker(selection: $photoItems, maxSelectionCount: 6, matching: .images) {
                        Label("Fotos", systemImage: "photo")
                    }
                    Button { importing = true } label: { Label("Datei", systemImage: "doc") }
                } label: { composerIcon("paperclip") }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Fotos oder Dateien anhängen")
                .accessibilityLabel("Anhang hinzufügen") }

                if !withHermes, !onMac {
                    switchButton("Web", symbol: "globe", on: webSearch, help: webSearch ? "Websuche ist an" : "Im Web suchen") {
                        model.chatDrafts[threadID, default: .init()].webSearch = !webSearch
                    }
                    .accessibilityLabel("Websuche")
                }
                if canWorkOnMac || onMac {
                    switchButton("Am Mac", symbol: "cursorarrow.rays", on: onMac,
                                 help: onMac ? "Keramik arbeitet in deinen Apps" : "In deinen Mac-Apps erledigen lassen", action: toggleOnMac)
                    .accessibilityLabel("Am Mac erledigen")
                }

                Spacer(minLength: 0)

                if !onMac { Button { showModelPicker = true } label: {
                    HStack(spacing: 6) {
                        if let bot { BotAvatar(bot: bot, size: 20) } else { ProviderModelIcon(hermes: withHermes, size: 15) }
                        Text(currentModelLabel).fontWeight(.medium).lineLimit(1)
                        if withHermes, let thinking = hermesOptions.thinking {
                            Text(thinking.title).foregroundStyle(Theme.soft).lineLimit(1)
                        }
                    }
                    .font(.ui(13.5))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 8)
                    .frame(minHeight: Self.controlSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Modell wählen")
                .accessibilityLabel("Modell: \(currentModelLabel)") }

                #if os(macOS)
                Button {
                    if dictation.listening || dictation.starting {
                        dictation.stop()
                    } else {
                        let target = threadID
                        let draft = composerDraft.text
                        let prefix = draft.isEmpty || draft.hasSuffix(" ") ? draft : draft + " "
                        Task {
                            await dictation.start(onText: { model.chatDrafts[target, default: .init()].text = prefix + $0 },
                                                  onError: { model.chatDrafts[target, default: .init()].error = $0 })
                        }
                    }
                } label: { composerIcon(dictation.listening ? "mic.fill" : "mic", tint: dictation.listening ? Theme.red : Theme.soft) }
                .buttonStyle(.plain)
                .help(dictation.listening ? "Diktat beenden" : "Nachricht diktieren")
                .accessibilityLabel(dictation.listening ? "Diktat beenden" : "Nachricht diktieren")
                #else
                if let startCall = model.startCall {
                    Button { startCall(threadID) } label: { composerIcon("mic") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Sprachanruf starten")
                }
                #endif

                if thread?.isStreaming == true {
                    roundButton(Theme.redFill, label: "Antwort stoppen", action: { if let id = threadID { model.stop(threadID: id) } }) {
                        Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                    }
                } else {
                    roundButton(canSend ? Theme.accent : Theme.accent.opacity(0.35), label: "Senden", action: send) {
                        if composerDraft.sending { ProgressView().controlSize(.small).tint(.white) }
                        else { Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold)) }
                    }
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, Self.touch ? 14 : 10)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.raised)
                .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, Self.touch ? 10 : 20)
        .frame(maxWidth: Self.contentWidth + 24)
        .frame(maxWidth: .infinity)
    }

    #if os(iOS)
    private static let touch = true
    private static let controlSize: CGFloat = 40
    #else
    private static let touch = false
    private static let controlSize: CGFloat = 30
    #endif

    private func composerIcon(_ symbol: String, tint: Color = Theme.soft) -> some View {
        Image(systemName: symbol)
            .font(.system(size: Self.touch ? 17 : 15))
            .foregroundStyle(tint)
            .frame(width: Self.controlSize, height: Self.controlSize)
            .contentShape(Rectangle())
    }

    private func roundButton(_ fill: Color, label: String, action: @escaping () -> Void,
                             @ViewBuilder icon: () -> some View) -> some View {
        let size: CGFloat = Self.touch ? 38 : 32
        return Button(action: action) {
            icon().foregroundStyle(.white).frame(width: size, height: size).background(fill, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 4)
        .help(label)
        .accessibilityLabel(label)
    }

    /// An icon that grows into a labelled pill while it's on.
    private func switchButton(_ title: String, symbol: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: Self.touch ? 16 : 14))
                if on { Text(title).font(.ui(13)) }
            }
            .foregroundStyle(on ? Theme.accentLight : Theme.soft)
            .padding(.horizontal, on ? 10 : 0)
            .frame(minWidth: Self.controlSize, minHeight: Self.controlSize)
            .background(on ? Theme.accent.opacity(0.12) : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityAddTraits(on ? .isSelected : [])
        .fixedSize()
    }

    private var modelPicker: some View {
        ChatModelPicker(
            blueyModels: model.models.filter { $0.id != "hermes" && $0 != .computer },
            activeModel: Binding(get: { currentModel }, set: { id in
                model.chatDrafts[threadID, default: .init()].model = id
                model.setModel(id, for: thread)
            }),
            options: Binding(get: { hermesOptions }, set: { model.chatDrafts[threadID, default: .init()].hermesOptions = $0 }),
            loadHermesModels: model.loadHermesModels.map { load in { [bot = bot?.id] in try await load(bot) } }
        )
    }

    private var canSend: Bool {
        let draft = composerDraft
        return !draft.sending && draft.uploads == 0 && thread?.isStreaming != true &&
            (!draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty)
    }

    private func send() {
        guard canSend else { return }
        #if os(macOS)
        dictation.stop()
        #endif
        let target = threadID
        let text = composerDraft.text
        let files = composerDraft.attachments
        let selectedModel = currentModel
        let searchingWeb = webSearch
        let options = withHermes ? hermesOptions : nil
        model.chatDrafts[target, default: .init()].sending = true
        model.chatDrafts[target, default: .init()].error = nil
        Task {
            defer { model.chatDrafts[target, default: .init()].sending = false }
            do {
                let id = try await model.send(threadID: target, text: text, attachments: files, model: selectedModel,
                                              webSearch: searchingWeb, hermesOptions: options)
                if model.chatDrafts[target]?.text == text { model.chatDrafts[target]?.text = "" }
                let sentFiles = Set(files.map(\.id))
                model.chatDrafts[target]?.attachments.removeAll { sentFiles.contains($0.id) }
                if target == nil, model.chatDrafts[nil]?.text.isEmpty == true, model.chatDrafts[nil]?.attachments.isEmpty == true {
                    model.chatDrafts[nil]?.model = nil
                    model.chatDrafts[nil]?.webSearch = nil
                    model.chatDrafts[nil]?.hermesOptions = nil
                }
                if threadID == target, target == nil { threadID = id }
            } catch {
                model.chatDrafts[target, default: .init()].error = error.localizedDescription
            }
        }
    }

    // MARK: Attachments

    private func add(_ data: Data, name: String, mime: String, target: UUID?) async {
        model.chatDrafts[target, default: .init()].uploads += 1
        defer { model.chatDrafts[target, default: .init()].uploads -= 1 }
        do {
            let attachment = try await model.upload(data, name: name, mime: mime)
            model.chatDrafts[target, default: .init()].attachments.append(attachment)
            model.chatDrafts[target]?.error = nil
        } catch {
            model.chatDrafts[target]?.error = error.localizedDescription
        }
    }

    private func importPhoto(_ item: PhotosPickerItem, target: UUID?) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            model.chatDrafts[target, default: .init()].error = "Das Foto konnte nicht geladen werden."
            return
        }
        let type = item.supportedContentTypes.first
        let ext = type?.preferredFilenameExtension ?? "jpg"
        await add(data, name: "Foto.\(ext)", mime: type?.preferredMIMEType ?? "image/jpeg", target: target)
    }

    private func importFile(_ url: URL, target: UUID?) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            model.chatDrafts[target, default: .init()].error = "„\(url.lastPathComponent)“ konnte nicht gelesen werden."
            return
        }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? ChatAttachment.mime(forName: url.lastPathComponent)
        await add(data, name: url.lastPathComponent, mime: mime, target: target)
    }

    private func importProvider(_ provider: NSItemProvider, target: UUID?) async {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { done in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
            }
            if let url { await importFile(url, target: target) }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let data: Data? = await withCheckedContinuation { done in
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in done.resume(returning: data) }
            }
            if let data { await add(data, name: "Bild.png", mime: "image/png", target: target) }
        }
    }
}

private struct AttachmentChip: View {
    var attachment: ChatAttachment
    var remove: (() -> Void)?
    var body: some View {
        HStack(spacing: 6) {
            AttachmentIcon(attachment: attachment).frame(width: 26, height: 26)
            Text(attachment.name).font(.ui(12)).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: 140)
            if let remove {
                Button(action: remove) { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.soft) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Anhang entfernen")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Theme.card, in: Capsule())
    }
}

struct AttachmentIcon: View {
    var attachment: ChatAttachment
    var body: some View {
        if let thumb = attachment.thumbnail.flatMap({ Data(base64Encoded: $0) }), let image = PlatformImage.make(thumb) {
            image.resizable().scaledToFill().clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            Image(systemName: attachment.isPDF ? "doc.richtext" : attachment.isText ? "doc.text" : attachment.isImage ? "photo" : attachment.isAudio ? "waveform" : "doc")
                .foregroundStyle(Theme.accentLight)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.cardStrong, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

enum PlatformImage {
    static func make(_ data: Data) -> Image? {
        #if canImport(UIKit)
        return UIImage(data: data).map(Image.init(uiImage:))
        #elseif canImport(AppKit)
        return NSImage(data: data).map(Image.init(nsImage:))
        #else
        return nil
        #endif
    }
}

private struct MessageBubble: View {
    @ObservedObject var model: WorkspaceModel
    var message: ChatMessage
    @State private var madeTask = false
    #if os(macOS)
    @State private var copied = false
    #endif

    private func makeTask() {
        guard !madeTask else { return }
        let task = ChatMessage.task(from: message.text)
        madeTask = model.addTodo(task.title, notes: task.notes) != nil
    }

    /// "Rechner · 8 Schritte": where a task on the Mac took place, from the answer's last line.
    private var macSummary: String? {
        guard message.model == ChatModelInfo.computer.id, message.status == .done,
              let line = message.text.components(separatedBy: "\n\n").last, line.hasPrefix("*"), line.hasSuffix("*"), !line.hasPrefix("**") else { return nil }
        return String(line.dropFirst().dropLast())
    }

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 6) {
                    if !message.attachments.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(message.attachments) { a in
                                if a.isAudio {
                                    AudioAttachmentPlayer(model: model, attachment: a)
                                } else if a.thumbnail != nil {
                                    AttachmentIcon(attachment: a).frame(width: 90, height: 90)
                                } else {
                                    AttachmentChip(attachment: a)
                                }
                            }
                        }
                    }
                    if !message.text.isEmpty {
                        Text(message.text)
                            .font(.ui(15))
                            .foregroundStyle(Theme.text)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line).allowsHitTesting(false) }
                            .contextMenu { Button("Als Aufgabe übernehmen", systemImage: "checklist", action: makeTask) }
                    }
                }
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                #if os(iOS)
                AppMark(size: 28, busy: message.status == .streaming)
                #endif
                VStack(alignment: .leading, spacing: 8) {
                    let text = model.text(of: message)
                    if text.isEmpty && message.status == .streaming {
                        HStack(spacing: 8) {
                            TypingDots()
                        }
                    } else if message.model == ChatModelInfo.computer.id, message.status != .done {
                        MacSteps(text: text, running: message.status == .streaming)
                    } else {
                        MarkdownText(text: macSummary == nil ? text : String(text[..<(text.range(of: "\n\n", options: .backwards)?.lowerBound ?? text.endIndex)]))
                    }
                    ForEach(message.attachments) { a in
                        if a.isAudio {
                            AudioAttachmentPlayer(model: model, attachment: a)
                        } else {
                            AttachmentChip(attachment: a)
                        }
                    }
                    switch message.status {
                    case .failed:
                        Label(message.error ?? "Fehlgeschlagen", systemImage: "exclamationmark.triangle")
                            .font(.ui(12)).foregroundStyle(Theme.peach)
                    case .stopped:
                        Text("Gestoppt").font(.ui(11)).foregroundStyle(Theme.soft)
                    default:
                        EmptyView()
                    }
                    if message.status == .done, let used = message.model {
                        HStack(spacing: 8) {
                            #if os(macOS)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(message.text, forType: .string)
                                copied = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                            } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 16, height: 16).contentShape(Rectangle()) }
                            .buttonStyle(.plain).help("Antwort kopieren").accessibilityLabel("Antwort kopieren")
                            Button(action: makeTask) {
                                Image(systemName: madeTask ? "checkmark" : "checklist").frame(width: 16, height: 16).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(madeTask).help("Als Aufgabe übernehmen").accessibilityLabel("Als Aufgabe übernehmen")
                            #endif
                            Text([model.modelName(used), macSummary].compactMap { $0 }.joined(separator: " · "))
                        }
                        .font(.ui(11.5)).foregroundStyle(Theme.soft)
                    }
                }
                Spacer(minLength: 20)
            }
            #if os(iOS)
            .contextMenu {
                if message.status == .done {
                    Button("Als Aufgabe übernehmen", systemImage: "checklist", action: makeTask)
                    Button("Kopieren", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                }
            }
            #endif
        }
    }
}

/// What Keramik is doing in the Mac's apps, one line per step, while there's no answer yet.
private struct MacSteps: View {
    var text: String
    var running: Bool

    var body: some View {
        let steps = text.split(separator: "\n").map(String.init)
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                let current = running && i == steps.count - 1
                HStack(spacing: 8) {
                    Image(systemName: step.hasPrefix("Nicht erlaubt") ? "nosign" : current ? "cursorarrow.rays" : "checkmark")
                        .font(.system(size: 12)).frame(width: 16)
                        .foregroundStyle(current ? Theme.accentLight : Theme.soft)
                    Text(step).font(.ui(13.5)).foregroundStyle(current ? Theme.text : Theme.soft)
                }
            }
            if running { TypingDots() }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct TypingDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(Theme.soft)
                        .frame(width: 7, height: 7)
                        .opacity(0.35 + 0.65 * max(0, sin(t * 6 - Double(i) * 0.8)))
                }
            }
            .padding(.vertical, 8)
        }
    }
}

/// Light markdown: inline styles, links, lists and fenced code blocks.
struct MarkdownText: View {
    var text: String

    private enum Block: Hashable { case text(String), code(String) }

    private var blocks: [Block] {
        var result: [Block] = []
        var current: [String] = []
        var inCode = false
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                let chunk = current.joined(separator: "\n")
                if inCode { result.append(.code(chunk)) } else if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(.text(chunk)) }
                current = []
                inCode.toggle()
            } else {
                current.append(line)
            }
        }
        let rest = current.joined(separator: "\n")
        if inCode { result.append(.code(rest)) } else if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(.text(rest)) }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let s):
                    Text(Self.attributed(s))
                        .font(.ui(15))
                        .lineSpacing(4)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(let s):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(s).font(.code(13)).foregroundStyle(Theme.text).textSelection(.enabled).padding(12)
                    }
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line).allowsHitTesting(false) }
                }
            }
        }
    }

    static func attributed(_ s: String) -> AttributedString {
        // Headings and bullets become plain lines with a bold heading / bullet sign.
        let lines = s.components(separatedBy: "\n").map { line -> String in
            var l = line
            if let match = l.range(of: #"^#{1,6}\s+"#, options: .regularExpression) { l = "**" + l[match.upperBound...] + "**" }
            if let match = l.range(of: #"^\s*[-*]\s+"#, options: .regularExpression) { l = "•  " + l[match.upperBound...] }
            return l
        }
        let joined = lines.joined(separator: "\n")
        return (try? AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(joined)
    }
}

/// Keeps the provider, model and thinking settings together in Keramik's model menu.
struct ChatModelPicker: View {
    var blueyModels: [ChatModelInfo] = []
    @Binding var activeModel: String
    @Binding var options: HermesChatOptions
    var loadHermesModels: (() async throws -> HermesModelCatalog)?
    @State private var showHermes = false
    @State private var catalog: HermesModelCatalog?
    @State private var search = ""
    @State private var loading = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    /// Hermes, or the bot this chat is with: another model doesn't change who answers.
    private var partner: String { HermesBot.isHermes(activeModel) ? activeModel : "hermes" }
    private var canChooseHermes: Bool { loadHermesModels != nil }
    private var supportsThinking: Bool {
        guard let model = options.model ?? catalog?.model,
              let provider = options.provider ?? catalog?.provider else { return false }
        return catalog?.providers.first { $0.slug == provider }?.capabilities?[model]?.reasoning == true
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            if !blueyModels.isEmpty && canChooseHermes {
                HStack(spacing: 8) {
                    providerButton("OpenAI", hermes: false)
                    providerButton("Hermes", hermes: true)
                    Spacer(minLength: 0)
                }
                .padding([.top, .horizontal], 12)
            }
            #endif
            HStack(spacing: 0) {
                #if os(macOS)
                if !blueyModels.isEmpty && canChooseHermes {
                    VStack(spacing: 8) {
                        providerButton("OpenAI", hermes: false)
                        providerButton("Hermes", hermes: true)
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    Divider().overlay(Theme.line)
                }
                #endif
                modelList
                #if os(macOS)
                if showHermes {
                    Divider().overlay(Theme.line)
                    thinkingColumn.frame(width: 170)
                }
                #endif
            }
            Divider().overlay(Theme.line)
            HStack {
                Spacer()
                Button("Fertig") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    #if os(iOS)
                    .controlSize(.large)
                    #else
                    .keyboardShortcut(.cancelAction)
                    #endif
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .background(Theme.panel)
        .workspaceColorScheme()
        #if os(macOS)
        .frame(width: 620, height: 390)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
        .onAppear { showHermes = canChooseHermes && (HermesBot.isHermes(activeModel) || blueyModels.isEmpty) }
        .task(id: showHermes) {
            if showHermes && catalog == nil { await loadCatalog() }
        }
    }

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.soft)
                TextField("Modelle suchen", text: $search).textFieldStyle(.plain)
            }
            .padding(10)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if showHermes { hermesModels }
                    else {
                        ForEach(blueyModels.filter { matches($0.name) }) { entry in
                            row(entry.name, selected: entry.id == activeModel, brand: false) { activeModel = entry.id }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            #if os(iOS)
            if showHermes && supportsThinking {
                Divider().overlay(Theme.line)
                LabeledContent("Denkaufwand") {
                    Picker("Denkaufwand", selection: $options.thinking) {
                        Text("Standard").tag(HermesChatOptions.Thinking?.none)
                        ForEach(HermesChatOptions.Thinking.allCases, id: \.self) { value in
                            Text(value.title).tag(Optional(value))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
                .frame(minHeight: 44)
                .onChange(of: options.thinking) { _, _ in activeModel = partner }
            }
            #endif
        }
        .padding(12)
    }

    #if os(macOS)
    private var thinkingColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Denkaufwand").font(.headline)
            Text(options.model ?? catalog?.model ?? "Hermes")
                .font(.caption).foregroundStyle(Theme.soft)
                .fixedSize(horizontal: false, vertical: true)
            Divider().overlay(Theme.line)
            if supportsThinking {
                ScrollView {
                    VStack(spacing: 3) {
                        thinkingRow("Standard", value: nil)
                        ForEach(HermesChatOptions.Thinking.allCases, id: \.self) { value in
                            thinkingRow(value.title, value: value)
                        }
                    }
                }
            } else if catalog != nil {
                Text("Für dieses Modell nicht verfügbar.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func thinkingRow(_ title: String, value: HermesChatOptions.Thinking?) -> some View {
        row(title, selected: options.thinking == value) {
            options.thinking = value
            activeModel = partner
        }
    }
    #endif

    @ViewBuilder private var hermesModels: some View {
        if search.isEmpty {
            let usual = HermesBot.id(in: activeModel) == nil ? "Hermes-Standard" : "Standard des Bots"
            row(catalog?.model.map { "\(usual) · \($0)" } ?? usual, selected: activeModel == partner && options.model == nil, brand: true) {
                let effort = options.thinking
                options = HermesChatOptions(thinking: effort)
                if !supportsThinking { options.thinking = nil }
                activeModel = partner
            }
        }
        if loading { ProgressView().padding(8) }
        if let problem {
            Text(problem).font(.caption).foregroundStyle(.secondary)
            Button("Erneut laden") { Task { await loadCatalog() } }
        }
        ForEach(catalog?.providers ?? []) { provider in
            let matches = provider.models.filter { self.matches($0) }
            if !matches.isEmpty {
                Text(provider.name).font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                ForEach(matches, id: \.self) { id in
                    row(id, selected: activeModel == partner && options.provider == provider.slug && options.model == id,
                        brand: provider.slug.hasPrefix("openai") ? false : nil) {
                        let thinking = provider.capabilities?[id]?.reasoning == true ? options.thinking : nil
                        options = HermesChatOptions(provider: provider.slug, model: id, thinking: thinking)
                        activeModel = partner
                    }
                }
            }
        }
    }

    private func matches(_ name: String) -> Bool {
        search.isEmpty || name.localizedCaseInsensitiveContains(search)
    }

    private func providerButton(_ title: String, hermes: Bool) -> some View {
        Button {
            search = ""
            showHermes = hermes
        } label: {
            VStack(spacing: 3) {
                ProviderModelIcon(hermes: hermes, size: 23)
                Text(title).font(.caption2)
            }
            .frame(width: 55, height: 46)
            .background(showHermes == hermes ? Theme.cardStrong : .clear, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(showHermes == hermes ? .isSelected : [])
    }

    private func row(_ title: String, selected: Bool, brand: Bool? = nil, choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            HStack(spacing: 8) {
                if let brand { ProviderModelIcon(hermes: brand, size: 17) }
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").foregroundStyle(Theme.accentLight) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            #if os(iOS)
            .frame(minHeight: 44)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.cardStrong : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help(title)
        #endif
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func loadCatalog() async {
        guard let loadHermesModels else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do { catalog = try await loadHermesModels() }
        catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
}

struct HermesLiveToolRow: View {
    let tool: HermesLiveTool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: tool.symbol)
                Text(tool.title).fontWeight(.medium)
                ProgressView().controlSize(.mini)
                Spacer(minLength: 8)
                Text("Live ansehen")
                Image(systemName: "arrow.up.right")
            }
            .font(.caption)
            .padding(10)
            .background(Theme.cardStrong, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }
}

struct HermesModelIcon: View {
    let size: CGFloat
    var body: some View { ProviderModelIcon(hermes: true, size: size) }
}

private struct ProviderModelIcon: View {
    let hermes: Bool
    let size: CGFloat

    var body: some View {
        let name = hermes ? "HermesModelIcon" : "OpenAIModelIcon"
        Group {
            #if os(macOS)
            if let url = Bundle.main.url(forResource: name, withExtension: "png"),
               let icon = NSImage(contentsOf: url) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else { fallback }
            #else
            if let url = Bundle.main.url(forResource: name, withExtension: "png"),
               let icon = UIImage(contentsOfFile: url.path) {
                Image(uiImage: icon).resizable().scaledToFit()
            } else { fallback }
            #endif
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: hermes ? size * 0.17 : 0))
        .accessibilityHidden(true)
    }

    private var fallback: some View {
        Image(systemName: hermes ? "bird" : "cpu").font(.system(size: size))
    }
}

/// Styles the Hub viewer in the app while preserving its connection and control logic.
enum HermesViewerPresentation {
    private static func colors(canvas: UInt32, raised: UInt32, edge: UInt32, text: UInt32, muted: UInt32) -> String {
        [("canvas", canvas), ("raised", raised), ("edge", edge), ("text", text), ("muted", muted)]
            .map { "--\($0): #\(String(format: "%06X", $1));" }.joined(separator: " ")
    }

    static func apply(to configuration: WKWebViewConfiguration) {
        #if os(iOS)
        let touchRules = "header button, form button, input { min-height: 44px; }"
        #else
        let touchRules = ""
        #endif
        let source = """
            const display = document.querySelector('#display');
            const controls = document.querySelector('header');
            if (display && controls) {
                document.body.insertBefore(display, controls);
                document.documentElement.lang = 'de';
                document.querySelector('#take').textContent = 'Übernehmen';
                document.querySelector('#release').textContent = 'Zurückgeben';
                document.querySelector('#text').placeholder = 'Text am entfernten Computer';
                document.querySelector('#keyboard button[type=submit]').textContent = 'Eingeben';
                const status = document.querySelector('#status');
                const german = {
                    'Connecting…': 'Verbindung wird aufgebaut …',
                    'Watching Hermes': 'Zuschauen',
                    'You have control': 'Du steuerst',
                    'Control was taken in another viewer. Reconnect to watch.': 'Ein anderes Fenster steuert. Verbinde dich erneut.',
                    'Disconnected. Tap Reconnect to open a new stream.': 'Getrennt. Verbinde dich erneut.',
                    "Couldn't connect to Hermes Bot Desktop.": 'Der Hermes-Desktop konnte nicht verbunden werden.',
                    'Hermes refused the display request.': 'Hermes hat die Bildschirmfreigabe abgelehnt.',
                    'Hermes dashboard token file is empty.': 'Die Anmeldedatei für das Hermes-Dashboard ist leer.'
                };
                const translate = () => {
                    if (german[status.textContent]) status.textContent = german[status.textContent];
                };
                new MutationObserver(translate).observe(status, {childList:true});
                translate();
                const style = document.createElement('style');
                style.textContent = `
                    :root { \(Self.colors(canvas: 0xFCFCFC, raised: 0xFFFFFF, edge: 0xE4E4E7, text: 0x18181B, muted: 0x71717A))
                        color-scheme: light dark; background: var(--canvas); color: var(--text); font: 13px system-ui; }
                    @media (prefers-color-scheme: dark) { :root { \(Self.colors(canvas: Palette.workspaceCanvas, raised: Palette.workspaceRaised, edge: Palette.workspaceEdge, text: Palette.workspaceText, muted: Palette.workspaceMuted)) } }
                    body { box-sizing: border-box; padding: 10px 12px; gap: 8px; background: var(--canvas); }
                    main { border: 1px solid var(--edge); border-radius: 12px; background: var(--raised); }
                    header, form { background: none; padding: 0; flex-wrap: wrap; }
                    header span { color: var(--muted); font-size: 12px; }
                    button, input { background: var(--raised); color: var(--text); border-color: var(--edge); padding: 6px 9px; }
                    header button:hover:not(:disabled) { text-decoration: underline; }
                    #release:disabled, header:has(#release:not(:disabled)) #take { display: none; }
                    #release:not(:disabled) { background: #047857; color: white; }
                    \(touchRules)
                `;
                document.head.appendChild(style);
            }
            """
        configuration.userContentController.addUserScript(WKUserScript(
            source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true
        ))
    }
}

struct WorkspaceHermesActivity: View {
    let title: String
    var tool: HermesLiveTool?
    var stop: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: tool?.symbol ?? "waveform")
                .foregroundStyle(Theme.accentLight)
            Text(title)
                .lineLimit(2)
            Spacer(minLength: 0)
            if let stop {
                Button("Stoppen", systemImage: "stop.circle", action: stop)
                    .buttonStyle(.plain)
                    .tint(Theme.red)
                    .foregroundStyle(Theme.red)
                    #if os(iOS)
                    .frame(minHeight: 44)
                    #endif
            }
        }
        .font(.ui(13))
        .foregroundStyle(Theme.text)
    }
}

struct WorkspaceHermesPromptCard: View {
    let prompt: HermesPrompt
    let submit: (String) async throws -> Void
    @State private var text = ""
    @State private var sending = false
    @State private var sent = false
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(prompt.kind == .approval ? "Freigabe erforderlich" : "Hermes hat eine Frage",
                  systemImage: prompt.kind == .approval ? "exclamationmark.shield" : "questionmark.bubble")
                .foregroundStyle(Theme.yellow)
            Text(prompt.text).textSelection(.enabled)
            if let detail = prompt.detail, !detail.isEmpty, detail != prompt.text {
                Text(detail).font(.caption.monospaced()).foregroundStyle(Theme.soft)
                    .textSelection(.enabled)
            }
            if prompt.kind == .clarify {
                TextField("Antwort", text: $text).textFieldStyle(.roundedBorder)
                    .onSubmit { send(text) }
                Button("Antwort senden") { send(text) }
                    .buttonStyle(.bordered)
                    #if os(iOS)
                    .controlSize(.large)
                    #endif
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !prompt.choices.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(prompt.choices, id: \.self) { choice in
                            Button(prompt.kind == .approval ? HermesPrompt.choiceTitle(choice) : choice) { send(choice) }
                                .buttonStyle(.bordered)
                                #if os(iOS)
                                .controlSize(.large)
                                #endif
                                .tint(prompt.kind == .approval && choice == "deny" ? Theme.red : Theme.accentLight)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if let issue { Text(issue).foregroundStyle(Theme.red) }
            if sent { Text("An Hermes gesendet").foregroundStyle(Theme.soft) }
        }
        .font(.ui(13))
        .disabled(sending || sent)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
    }

    private func send(_ choice: String) {
        guard !sending, !sent, !choice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        sending = true
        issue = nil
        Task {
            defer { sending = false }
            do { try await submit(choice); sent = true }
            catch { issue = error.localizedDescription }
        }
    }


}
