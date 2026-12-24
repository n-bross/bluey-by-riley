import SwiftUI

/// The iPhone app: a menu on the left with every section, and the open section on the right.
/// Tasks, notes, chats and bots come from Keramik Hub, so it works without the Mac. The face has its own screen.
struct PhoneRootView: View {
    @ObservedObject var hub: HubClient
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var ui: WorkspaceUI
    @ObservedObject var hermes: HermesClient
    @ObservedObject var voice: SessionStore
    @Binding var tab: WorkspaceTab
    var openFace: () -> Void
    var openHermes: () -> Void
    var openFocus: () -> Void
    var openSettings: () -> Void
    @State private var openChat: ThreadsHomeView.Place?

    var body: some View {
        ZStack(alignment: .leading) {
            section
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(ui.menu)
            if ui.menu {
                Color.black.opacity(0.35).ignoresSafeArea()
                    .onTapGesture { ui.menu = false }
                    .transition(.opacity)
                    .accessibilityLabel("Menü schließen")
                menu.transition(.move(edge: .leading))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: ui.menu)
        .background(T3.screen.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(Theme.accentLight)
        .onChange(of: tab) { _, _ in ui.endSearch() }
        .onChange(of: ui.requestedTab) { _, requested in
            guard let requested else { return }
            tab = requested
            ui.requestedTab = nil
        }
        .onChange(of: ui.requestedChat) { _, requested in
            guard let requested else { return }
            openChat = place(of: requested)
            ui.requestedChat = nil
        }
        .onChange(of: hub.bots) { _, bots in show(bots) }
        .onAppear { show(hub.bots) }
    }

    /// A chat from the Mac: with Hermes it's in the hub, too, and goes on there.
    private func place(of chat: UUID) -> ThreadsHomeView.Place {
        guard let session = hub.sessions.first(where: { $0.id == ChatThread.hermesSession(chat) }) else { return .mac(chat) }
        return .hub(.init(session, fresh: false))
    }

    /// Tasks can go to them, too.
    private func show(_ bots: [HermesBot]) {
        guard !bots.isEmpty else { return }
        var partial = WorkspaceSnapshot()
        partial.bots = bots
        model.receive(partial)
    }

    @ViewBuilder private var section: some View {
        switch tab {
        case .chat: ThreadsHomeView(hub: hub, model: model, ui: ui, open: $openChat)
        case .todos: TodosTab(model: model, ui: ui)
        case .notes: PhoneNotesView(model: model, ui: ui, voice: voice)
        case .pomodoro: PomodoroTab(model: model, ui: ui, openSessions: openFocus)
        case .stats: StatsTab(model: model, ui: ui)
        case .bots:
            HubBotsView(hub: hub, center: hub.botCenter, openDrawer: { ui.menu = true }) { chat in
                openChat = .hub(chat)
                tab = .chat
            }
        }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                MiniKeramikBadge()
                VStack(alignment: .leading, spacing: 1) {
                    Text("Keramik").t3Text(.lg, .bold, color: T3.drawerForeground)
                    HStack(spacing: 10) {
                        state("Hub", hub.online)
                        state("Mac", model.connected)
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 22)

            ForEach(WorkspaceTab.allCases) { item in
                row(item.title, item.icon, selected: tab == item, detail: item == .todos && openTodos > 0 ? "\(openTodos)" : nil) { tab = item }
            }

            Rectangle().fill(T3.drawerBorder).frame(height: 1).padding(.vertical, 12)

            if !hermes.waiting.isEmpty {
                row("Hermes wartet auf dich", "exclamationmark.bubble.fill", color: Theme.yellow, action: openHermes)
            }
            row("Gesicht", "face.smiling", action: openFace)
            row("Einstellungen", "gearshape", action: openSettings)
            Spacer()
        }
        .frame(width: 290)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(T3.drawer.ignoresSafeArea())
        .overlay(alignment: .trailing) { Rectangle().fill(T3.drawerBorder).frame(width: 1).ignoresSafeArea() }
    }

    private var openTodos: Int { model.snapshot.visibleTodos.lazy.filter { !$0.done }.count }

    private func state(_ name: String, _ on: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(on ? T3.success : T3.drawerForegroundMuted.opacity(0.5)).frame(width: 6, height: 6)
            Text(name).t3Text(.xs2, color: T3.drawerForegroundMuted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) \(on ? "verbunden" : "nicht erreichbar")")
    }

    private func row(_ title: String, _ symbol: String, selected: Bool = false, detail: String? = nil, color: Color = T3.drawerForeground,
                     action: @escaping () -> Void) -> some View {
        Button {
            ui.menu = false
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium)).frame(width: 22)
                Text(title).t3Text(.base, .medium, color: color)
                Spacer()
                if let detail { Text(detail).t3Text(.xs2, .medium, color: T3.drawerForegroundMuted) }
            }
            .foregroundStyle(color)
            .padding(.horizontal, 14).frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? T3.rowActive : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A tiny Keramik head for the drawer header.
struct MiniKeramikBadge: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white)
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color(white: 0.82), lineWidth: 1))
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(white: 0.11)).padding(5)
            HStack(spacing: 5) {
                ForEach(0..<2, id: \.self) { _ in Capsule().fill(Color.white).frame(width: 4, height: 8) }
            }
        }
        .frame(width: 36, height: 34)
    }
}

/// T3's screen header: drawer button, large title, trailing actions.
struct T3Header<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var openDrawer: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                T3IconButton(symbol: "sidebar.left", label: "Menü", action: openDrawer)
                Spacer()
                trailing
            }
            Text(title).t3Text(.xl3, .bold)
            if let subtitle { Text(subtitle).t3Text(.sm, color: T3.foregroundSecondary) }
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
    }
}

struct T3IconButton: View {
    let symbol: String
    let label: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(prominent ? T3.primaryForeground : T3.icon)
                .frame(width: 44, height: 44)
                .background(Circle().fill(prominent ? T3.primary : T3.subtle))
                .overlay(Circle().stroke(prominent ? Color.clear : T3.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// T3's search field (the mail-style toolbar search).
struct T3SearchField: View {
    @Binding var text: String
    var placeholder = "Suchen"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(T3.iconMuted)
            TextField(placeholder, text: $text).font(T3.font(.base)).foregroundStyle(T3.foreground)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(T3.iconMuted) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(T3.input))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(T3.inputBorder, lineWidth: 1))
        .padding(.horizontal, 16)
    }
}

/// Relative time like T3's list ("jetzt", "5m", "3h", "Di", "12. Nov.").
enum T3Time {
    static func short(_ date: Date) -> String {
        let s = Date().timeIntervalSince(date)
        if s < 60 { return "jetzt" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        let german = Locale(identifier: "de_DE")
        if s < 6 * 86400 { return date.formatted(.dateTime.weekday(.abbreviated).locale(german)) }
        return date.formatted(.dateTime.day().month(.abbreviated).locale(german))
    }
}
