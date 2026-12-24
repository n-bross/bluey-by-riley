import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

/// Under a task: who does it, why, and how far it is.
struct TaskDestination: View {
    @ObservedObject var model: WorkspaceModel
    var todo: TodoItem
    /// Shows the chat Hermes works in.
    var openChat: (UUID) -> Void
    @Environment(\.openURL) private var openURL

    private var sorting: TaskSorting? { model.snapshot.sorting }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { place; note.lineLimit(1); Spacer(minLength: 8); action }
                VStack(alignment: .leading, spacing: 6) {
                    place
                    HStack(spacing: 8) { note.lineLimit(2); Spacer(minLength: 8); action }
                }
            }
            if let route = todo.route, let result = route.result, !result.isEmpty, route.state == .finished || route.state == .failed {
                Text(result)
                    .font(.ui(13))
                    .foregroundStyle(route.state == .failed ? Theme.red : Theme.text.opacity(0.8))
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
        }
        .padding(.top, 2)
    }

    // MARK: Where it goes

    @ViewBuilder private var place: some View {
        if let route = todo.route, route.isActive || route.state == .finished {
            label(route).foregroundStyle(Theme.soft)
        } else {
            Menu {
                choice("Hermes", symbol: "sparkles", chosen: todo.route?.place == .hermes && todo.route?.bot == nil) { model.route(todo, to: .hermes) }
                choice("Für mich", symbol: "person", chosen: todo.route?.place == .me) { model.route(todo, to: .me) }
                if !model.bots.isEmpty {
                    Section("Bots") {
                        ForEach(model.bots) { bot in
                            choice(bot.name, symbol: "person.crop.circle", chosen: todo.route?.bot?.id == bot.id) { model.route(todo, to: .hermes, bot: bot) }
                        }
                    }
                }
                let projects = sorting?.projects ?? []
                if !projects.isEmpty {
                    Section("T3 Code") {
                        ForEach(projects.prefix(8)) { projectChoice($0) }
                        if projects.count > 8 {
                            Menu("Alle Projekte") { ForEach(projects.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) { projectChoice($0) } }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if let route = todo.route { label(route) }
                    else if sorting?.busy == true { Text("Hermes überlegt …") }
                    else { Text("Wohin?") }
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.soft)
                }
                .foregroundStyle(todo.route == nil ? Theme.soft : Theme.text)
                .padding(.horizontal, 8)
                .frame(height: chipHeight)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .font(.ui(12).weight(.medium))
            .accessibilityLabel("Wer macht das? \(todo.route?.label ?? "Noch offen")")
        }
    }

    private func label(_ route: TaskRoute) -> some View {
        HStack(spacing: 5) {
            if let bot = model.bots.first(where: { $0.id == route.bot?.id }) { BotAvatar(bot: bot, size: 16) }
            else { Image(systemName: Self.symbol(route.place)).font(.system(size: 10)) }
            Text(route.place == .t3 && route.project == nil ? "T3 Code · Projekt wählen" : route.label).lineLimit(1)
        }
        .font(.ui(12).weight(.medium))
    }

    static func symbol(_ place: TaskRoute.Place) -> String {
        switch place {
        case .me: return "person"
        case .hermes: return "sparkles"
        case .t3: return "chevron.left.forwardslash.chevron.right"
        }
    }

    private func choice(_ title: String, symbol: String, chosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: chosen ? "checkmark" : symbol) }
    }

    private func projectChoice(_ project: TaskProject) -> some View {
        let chosen = todo.route?.place == .t3 && todo.route?.project?.path == project.path
        return Button { model.route(todo, to: .t3, project: project) } label: {
            if chosen { Label(project.name, systemImage: "checkmark") } else { Text(project.name) }
        }
    }

    // MARK: How far it is

    @ViewBuilder private var note: some View {
        Group {
            switch todo.route?.state {
            case .requested?: Text("Startet …")
            case .running?: Text(todo.route?.place == .hermes ? "\(todo.route?.label ?? "Hermes") ist dran" : "Ein Agent ist dran")
            case .waiting?: Text("Braucht kurz deine Antwort").foregroundStyle(Theme.peach)
            case .finished?: Text("Fertig, schau kurz drüber").foregroundStyle(Theme.green)
            case .failed?: Text("Hat nicht geklappt").foregroundStyle(Theme.red)
            case .proposed?, nil: Text(todo.route?.reason ?? "")
            }
        }
        .font(.ui(12))
        .foregroundStyle(Theme.soft)
    }

    @ViewBuilder private var action: some View {
        if let route = todo.route {
            HStack(spacing: 8) {
                if route.state == .running || route.state == .requested { ProgressView().controlSize(.small) }
                if route.state != .proposed, let open = opener(route) {
                    Button(route.state == .waiting ? "Antworten" : "Ansehen", action: open).buttonStyle(QuietButton())
                }
                if route.canStart {
                    Button(route.state == .failed ? "Nochmal" : "Los") { model.start(todo) }.buttonStyle(QuietButton(strong: true))
                        .help(route.place == .hermes ? "\(route.label) erledigt das jetzt" : "Startet einen Agenten in T3 Code")
                }
            }
        }
    }

    private func opener(_ route: TaskRoute) -> (() -> Void)? {
        if let chat = route.chatID, model.thread(chat) != nil { return { openChat(chat) } }
        if let link = route.link.flatMap(URL.init(string:)), link.scheme == "https" { return { openURL(link) } }
        return nil
    }

    #if os(iOS)
    private let chipHeight: CGFloat = 32
    #else
    private let chipHeight: CGFloat = 24
    #endif
}

/// A small outlined button for things in a list, so the one blue button of a view stays the only one.
struct QuietButton: ButtonStyle {
    var strong = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(12).weight(.medium))
            .fixedSize()
            .foregroundStyle(strong ? Theme.accentLight : Theme.text)
            .padding(.horizontal, 10)
            #if os(iOS)
            .frame(height: 32)
            #else
            .frame(height: 24)
            #endif
            .background(configuration.isPressed ? Theme.cardStrong : .clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line) }
            .contentShape(Rectangle())
    }
}
