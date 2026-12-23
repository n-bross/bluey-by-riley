import SwiftUI

/// Hermes' bots on the phone: the list, a page for each and the form for a new one.
struct HubBotsView: View {
    @ObservedObject var hub: HubClient
    @ObservedObject var center: BotCenter
    var openDrawer: () -> Void
    var openChat: (ThreadsHomeView.ChatTarget) -> Void
    @State private var open: HermesBot?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                T3Header(title: "Bots", subtitle: center.problems[""], openDrawer: openDrawer) {
                    if center.canChange { T3IconButton(symbol: "plus", label: "Neuer Bot", prominent: true) { center.creating = true } }
                }
                List(center.all) { bot in
                    Button { open = bot } label: { row(bot) }
                        .buttonStyle(.plain)
                        .listRowBackground(T3.screen)
                        .listRowSeparatorTint(T3.separator)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await center.refresh() }
            }
            .background(T3.screen.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $open) { bot in page(center.all.first { $0.id == bot.id } ?? bot) }
        }
        .task { await center.refresh() }
        .sheet(isPresented: $center.creating) { BotCreateSheet(center: center) }
        // A new bot opens right away; a deleted one closes.
        .onChange(of: center.selected) { _, id in open = id == BotCenter.hermes.id ? nil : center.current }
        .onChange(of: center.bots) { _, _ in if let bot = open, !center.all.contains(where: { $0.id == bot.id }) { open = nil } }
    }

    private func page(_ bot: HermesBot) -> some View {
        let id = bot.id == BotCenter.hermes.id ? nil : bot.id
        return BotPage(center: center, bot: bot, startChat: {
            openChat(.init(id: hub.newSessionID(), title: "Neuer Chat", writable: true, fresh: true, bot: id))
        }, open: { chat in
            guard chat.source == "api_server" else { return nil }
            return { openChat(.init(id: chat.id, title: chat.title ?? bot.name, writable: true, fresh: false, bot: id)) }
        }, loadModels: { try await hub.modelCatalog(bot: id) })
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
    }

    private func row(_ bot: HermesBot) -> some View {
        HStack(spacing: 14) {
            BotAvatar(bot: bot, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(bot.name).t3Text(.base, .medium).lineLimit(1)
                Text(bot.about ?? "Noch ohne Beschreibung").t3Text(.sm, color: T3.foregroundSecondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(T3.iconMuted)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}
