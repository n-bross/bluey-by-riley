import AppKit
import CoreGraphics
import SwiftUI
import GooglyShared

/// The Mac's workspace backend: the local store, no network in between.
@MainActor
final class LocalWorkspaceBackend: WorkspaceBackend {
    private let store: WorkspaceStore
    init(store: WorkspaceStore) { self.store = store }
    var isConnected: Bool { true }
    func push(_ partial: WorkspaceSnapshot) { store.apply(partial) }
    func send(_ request: ChatRequest) async throws -> UUID { try store.send(request) }
    func stop(threadID: UUID) { store.stop(threadID) }
    func upload(_ data: Data, name: String, mime: String) async throws -> ChatAttachment {
        try store.storeAttachment(data, name: name, mime: mime)
    }
    func attachmentData(_ id: UUID) async -> Data? { await store.loadAttachment(id) }
    func setDefaultModel(_ id: String) { store.setDefaultModel(id) }
}

@MainActor
private final class MacWorkspacePanels: ObservableObject {
    @Published var showHermesScreen = false
}

/// The Keramik app window on the Mac: the same screens as on the iPhone, with a sidebar.
@MainActor
final class WorkspaceWindow: NSObject, NSWindowDelegate {
    let model: WorkspaceModel
    private let backend: LocalWorkspaceBackend
    private var window: NSWindow?
    private let panels = MacWorkspacePanels()
    private var detachedHermes: NSWindow?
    var openSettingsWindow: (() -> Void)?
    var openPomodoroSettings: (() -> Void)?
    var phoneName: () -> String? = { nil }
    /// For screenshots (`screencapture -l`).
    var windowNumber: Int { window?.windowNumber ?? 0 }
    var sheetNumber: Int { window?.attachedSheet?.windowNumber ?? 0 }

    init(store: WorkspaceStore) {
        backend = LocalWorkspaceBackend(store: store)
        model = WorkspaceModel(snapshot: store.snapshot)
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(displaysChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        model.backend = backend
        model.openHermesScreen = { [weak self] _ in
            guard let self else { return }
            if let floating = self.detachedHermes { floating.makeKeyAndOrderFront(nil) }
            else { self.panels.showHermesScreen = true }
        }
        model.detachHermesScreen = { [weak self] in self?.detachHermes() }
        model.setConnected(true)
        store.listen(snapshot: { [weak model] in model?.receive($0) }, delta: { [weak model] in model?.receive($0) })
        model.botCenter.bots = store.snapshot.bots ?? []
        model.botCenter.hub = { HubSettings.configured ? (HubSettings.url, HubSettings.key) : nil }
        model.botCenter.onBots = { [weak store] in store?.setBots($0) }
    }

    /// The task list, ready to type.
    func writeTask() {
        show(tab: .todos)
        model.wantsNewTask = true
    }

    /// `inBack` keeps it behind your windows and leaves the keyboard alone (previews, tests).
    func show(tab: WorkspaceTab? = nil, inBack: Bool = CommandLine.arguments.contains("--in-back")) {
        if let tab { UserDefaults.standard.set(tab.rawValue, forKey: "workspaceTab") }
        let first = window == nil
        defer { if first { LaunchClock.mark("window open"); LaunchClock.afterFirstFrame { LaunchClock.mark("window drawn") } } }
        if window == nil {
            let root = MacWorkspaceRoot(model: model, panels: panels, phoneName: phoneName, openSettingsWindow: openSettingsWindow, openPomodoroSettings: openPomodoroSettings)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Keramik"
            Self.integrateTitleBar(window)
            window.minSize = NSSize(width: 760, height: 520)
            window.contentViewController = NSHostingController(rootView: root)
            window.setFrameAutosaveName("BlueyWorkspace")
            if !window.setFrameUsingName("BlueyWorkspace") { window.center() }
            Self.keepVisible(window)
            window.isReleasedWhenClosed = false
            window.delegate = self
            self.window = window
            // Otherwise the first text field (search, a meeting's title) starts out selected.
            DispatchQueue.main.async { window.makeFirstResponder(nil) }
        }
        // A real app while the window is open: Dock icon, ⌘Tab and a menu bar with Edit (copy/paste).
        NSApp.mainMenu = mainMenu()
        if inBack { window?.orderBack(nil); return }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The content reaches up to the window's edge and the traffic lights sit centered in its 52 pt top bar.
    static func integrateTitleBar(_ window: NSWindow) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.backgroundColor = NSColor(Theme.background)
    }

    private func detachHermes() {
        guard detachedHermes == nil else { return }
        panels.showHermesScreen = false
        let floating = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        floating.title = "Keramik · Hermes Live"
        floating.titleVisibility = .hidden
        floating.titlebarAppearsTransparent = true
        floating.backgroundColor = NSColor(Theme.panel)
        floating.minSize = NSSize(width: 320, height: 400)
        floating.isReleasedWhenClosed = false
        floating.contentViewController = NSHostingController(rootView:
            MacHermesScreenPane(model: model,
                                close: { [weak floating] in floating?.close() },
                                move: { [weak self, weak floating] in
                                    floating?.close()
                                    self?.show(tab: .chat)
                                    self?.panels.showHermesScreen = true
                                }, detached: true,
                                snap: { [weak self, weak floating] placement in
                                    guard let floating, let screen = floating.screen ?? NSScreen.main else { return }
                                    floating.setFrame(placement.frame(in: screen.visibleFrame, current: floating.frame), display: true, animate: true)
                                    self?.saveHermesFrame(floating)
                                })
                .tint(Theme.accentLight)
        )
        Self.restoreHermesFrame(floating, fallback: window?.screen)
        floating.delegate = self
        detachedHermes = floating
        model.hermesScreenDetached = true
        floating.makeKeyAndOrderFront(nil)
    }

    private static let hermesDisplayKey = "BlueyHermesLive.lastDisplay"
    private static func displayKey(for screen: NSScreen) -> String {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else {
            return screen.localizedName
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private static func restoreHermesFrame(_ window: NSWindow, fallback: NSScreen?) {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: hermesDisplayKey)
        guard let screen = NSScreen.screens.first(where: { displayKey(for: $0) == previous })
            ?? fallback ?? NSScreen.main else { return }
        let key = displayKey(for: screen)
        let bounds = screen.visibleFrame
        let restored = defaults.string(forKey: "BlueyHermesLive.frame." + key).map(NSRectFromString)
        // Saved origins are relative to their screen so changing monitor order is safe.
        let frame = restored.map { $0.offsetBy(dx: bounds.minX, dy: bounds.minY) }
        let initial = frame.flatMap { $0.isEmpty ? nil : $0 }
            ?? HermesWindowPlacement.center.frame(in: bounds, current: window.frame)
        window.setFrame(bounded(initial, inside: bounds), display: false)
    }

    private func saveHermesFrame(_ window: NSWindow) {
        guard window === detachedHermes, let screen = window.screen else { return }
        let key = Self.displayKey(for: screen)
        let frame = window.frame.offsetBy(dx: -screen.visibleFrame.minX, dy: -screen.visibleFrame.minY)
        let defaults = UserDefaults.standard
        defaults.set(NSStringFromRect(frame), forKey: "BlueyHermesLive.frame." + key)
        defaults.set(key, forKey: Self.hermesDisplayKey)
    }

    private static func bounded(_ frame: NSRect, inside bounds: NSRect) -> NSRect {
        let width = min(frame.width, bounds.width)
        let height = min(frame.height, bounds.height)
        return NSRect(x: min(max(frame.minX, bounds.minX), bounds.maxX - width),
                      y: min(max(frame.minY, bounds.minY), bounds.maxY - height),
                      width: width, height: height)
    }

    private static func keepVisible(_ window: NSWindow) {
        guard let bounds = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let frame = bounded(window.frame, inside: bounds)
        if frame != window.frame { window.setFrame(frame, display: false) }
    }

    func windowDidMove(_ notification: Notification) {
        if let window = notification.object as? NSWindow { saveHermesFrame(window) }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if let window = notification.object as? NSWindow { saveHermesFrame(window) }
    }

    var keepsDockIcon = false

    @objc private func displaysChanged() {
        if let window { Self.keepVisible(window) }
        if let detachedHermes { Self.keepVisible(detachedHermes) }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window.screen == nil { Self.keepVisible(window) }
        saveHermesFrame(window)
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow, closing === detachedHermes {
            saveHermesFrame(closing)
            detachedHermes = nil
            model.hermesScreenDetached = false
            if window?.isVisible != true, !keepsDockIcon { NSApp.setActivationPolicy(.accessory) }
            return
        }
        panels.showHermesScreen = false
        if !keepsDockIcon, detachedHermes == nil { NSApp.setActivationPolicy(.accessory) }
    }

    @objc private func selectWorkspaceTab(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tab = WorkspaceTab(rawValue: raw) else { return }
        show(tab: tab)
    }

    @objc private func showHermesFromMenu() {
        show(tab: .chat)
        model.openHermesScreen?(model.selectedWorkspaceThread)
    }

    @objc private func showSettings() { openSettingsWindow?() }

    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let app = NSMenu()
        let settings = app.addItem(withTitle: "Einstellungen …", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Keramik ausblenden", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Keramik beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = app
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Bearbeiten")
        edit.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        let viewItem = NSMenuItem()
        main.addItem(viewItem)
        let viewMenu = NSMenu(title: "Ansicht")
        for (index, tab) in WorkspaceTab.allCases.filter({ $0 != .meetings || model.meetingsPane != nil }).enumerated() {
            let item = viewMenu.addItem(withTitle: tab.title, action: #selector(selectWorkspaceTab(_:)),
                                        keyEquivalent: String(index + 1))
            item.representedObject = tab.rawValue
            item.target = self
        }
        viewMenu.addItem(.separator())
        let hermesItem = viewMenu.addItem(withTitle: "Hermes Live", action: #selector(showHermesFromMenu), keyEquivalent: "")
        hermesItem.target = self
        viewItem.submenu = viewMenu
        let windowItem = NSMenuItem(); main.addItem(windowItem)
        let windowMenu = NSMenu(title: "Fenster")
        windowMenu.addItem(withTitle: "Schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimieren", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        return main
    }
}

private struct MacWorkspaceRoot: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var panels: MacWorkspacePanels
    var phoneName: () -> String?
    var openSettingsWindow: (() -> Void)?
    var openPomodoroSettings: (() -> Void)?
    @AppStorage("workspaceTab") private var tabRaw = WorkspaceTab.chat.rawValue
    @State private var showSettings = false

    var body: some View {
        WorkspaceRootView(model: model,
                          tab: Binding(get: { WorkspaceTab(rawValue: tabRaw) ?? .chat }, set: { tabRaw = $0.rawValue }),
                          connectionName: phoneName().map { "iPhone: \($0)" } ?? "Dieser Mac",
                          settings: { EmptyView() },  // the Mac has its own settings window
                          showSettings: $showSettings,
                          showHermesScreen: $panels.showHermesScreen,
                          openSettingsWindow: openSettingsWindow,
                          openPomodoroSettings: openPomodoroSettings)
            .frame(minWidth: 760, minHeight: 520)
    }
}

/// `GooglyMac --workspace-preview [--data <folder>] [--in-back]`: the window and web app on port 4787+, nothing else
/// (no phone server, cursor or hot keys), so it can run next to the real Keramik while developing. With `--in-back`
/// it opens behind your windows and doesn't take the keyboard.
@MainActor
final class WorkspacePreview: NSObject, NSApplicationDelegate {
    private var store: WorkspaceStore!
    private var web: WebServer!
    private var window: WorkspaceWindow!
    private var meetings: AnyObject?
    private var settingsWindow: SettingsWindowController?
    private let robot = AvatarWindow()

    /// Settings with throwaway focus history; nothing here talks to the real Keramik.
    private func settings(in folder: URL) -> SettingsWindowController {
        if let settingsWindow { return settingsWindow }
        let focus = FocusCompanion(historyFile: folder.appendingPathComponent("focus-history.json"), settings: nil)
        let settingsModel = SettingsModel(focus: focus, hermes: HermesGateway())
        let tools = MacToolsController()
        tools.start()
        settingsModel.macTools = tools
        settingsModel.tasks = TaskRouter(store: store, settings: UserDefaults(suiteName: "keramik-preview") ?? .standard, ask: { _, _ in "" })
        let controller = SettingsWindowController(model: settingsModel)
        settingsWindow = controller
        return controller
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchClock.mark("ready to start")
        Fonts.registerBundled()
        Settings.shared.appearance.apply()
        let args = CommandLine.arguments
        let folder = args.firstIndex(of: "--data").flatMap { args.indices.contains($0 + 1) ? URL(fileURLWithPath: args[$0 + 1]) : nil }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("bluey-workspace-preview")
        store = WorkspaceStore(folder: folder)
        store.start()
        web = WebServer(store: store)
        web.publishesPort = false  // the real Keramik owns web-port
        web.start(port: 4787)
        window = WorkspaceWindow(store: store)
        window.keepsDockIcon = true
        if #available(macOS 15, *) {
            // Never the real archive: loading it rewrites interrupted recordings' mac-call.json, which could end a
            // session the real Keramik is recording. A fixture copy can be passed with BLUEY_NOTES_DIR.
            if (ProcessInfo.processInfo.environment["BLUEY_NOTES_DIR"] ?? "").isEmpty {
                setenv("BLUEY_NOTES_DIR", folder.appendingPathComponent("Bluey Notes", isDirectory: true).path, 1)
            }
            let meetings = MeetingWindow()
            self.meetings = meetings
            meetings.workspace = window.model
            window.model.meetingsPane = { [weak meetings] part, search in
                meetings?.embeddedView(part, search: search) ?? AnyView(EmptyView())
            }
            window.model.newMeeting = { [weak meetings] in meetings?.startNewTimedMeeting() }
        }
        window.openSettingsWindow = { [weak self] in self?.settings(in: folder).show() }
        if let i = args.firstIndex(of: "--settings"), args.indices.contains(i + 1),
           let section = SettingsSection(rawValue: args[i + 1]) {
            let controller = settings(in: folder)
            controller.show(section: section)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                print("Window: \(controller.windowNumber)")
                fflush(stdout)
            }
            return
        }
        // `--robot <mood or reaction>` shows the desktop robot (from the app bundle, which holds his parts).
        if let i = args.firstIndex(of: "--robot"), args.indices.contains(i + 1) {
            let what = args[i + 1]
            robot.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [robot] in
                if KeramikTest.moods.contains(where: { $0.id == what }) { robot.test(mood: what) } else { robot.react(what) }
            }
        }
        let tab = args.firstIndex(of: "--tab").flatMap { args.indices.contains($0 + 1) ? WorkspaceTab(rawValue: args[$0 + 1]) : nil }
        // `--select` opens the newest chat and note, so screenshots show content.
        if args.contains("--select") { window.model.selectedWorkspaceThread = window.model.snapshot.visibleThreads.first?.id }
        // `--bot <id>` opens a bot's page, `--bot new` the form for a new one; needs `-hubURL … -hubKey …`.
        if let i = args.firstIndex(of: "--bot"), args.indices.contains(i + 1) {
            let center = window.model.botCenter
            if args[i + 1] != "new" { center.selected = args[i + 1] }
            window.model.loadHermesModels = { try await HermesGateway().modelCatalog(bot: $0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { center.creating = args[i + 1] == "new" }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [window] in print("Sheet: \(window?.sheetNumber ?? 0)"); fflush(stdout) }
        }
        // `--computer "<task>"` really works in this Mac's apps (needs CuaDriver and Codex) and prints the answer.
        if let i = args.firstIndex(of: "--computer"), args.indices.contains(i + 1) {
            let codex = CodexController()
            store.computer = { try await codex.runComputerTask($0, chat: $1, earlier: $2, onStep: $3) }
            if let chat = try? store.send(ChatRequest(threadID: nil, text: args[i + 1], model: ChatModelInfo.computer.id)) {
                window.model.selectedWorkspaceThread = chat
                Task {
                    let answer = await store.answer(in: chat)
                    print("Computer: \(answer?.status.rawValue ?? "-") \(answer?.error ?? "") \(answer?.text ?? "")")
                    fflush(stdout)
                }
            }
        }
        window.show(tab: args.contains("--meetings") ? .meetings : tab)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            print("Web app: \(self.web.url.absoluteString)")
            print("Window: \(self.window.windowNumber)")
            fflush(stdout)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { store.save() }
}
