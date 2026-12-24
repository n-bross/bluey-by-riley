#if os(macOS)
import SwiftUI
import GooglyShared

/// The Mac's bots section: the bot picked in the sidebar.
struct BotsTab: View {
    @ObservedObject var center: BotCenter
    @ObservedObject var model: WorkspaceModel
    var showChat: () -> Void

    var body: some View {
        Group {
            if center.hasHub {
                let bot = center.current
                BotPage(center: center, bot: bot, startChat: {
                    model.selectedWorkspaceThread = nil
                    model.chatDrafts[nil, default: .init()].model = bot.id == BotCenter.hermes.id ? "hermes" : bot.model
                    model.chatDrafts[nil]?.hermesOptions = nil
                    showChat()
                }, open: { chat in
                    // The app's own chats carry its id; everything else happened somewhere else.
                    guard let id = HermesHistory.thread(chat.id), model.thread(id) != nil else { return nil }
                    return { model.selectedWorkspaceThread = id; showChat() }
                }, loadModels: model.loadHermesModels.map { load in { try await load(bot.id == BotCenter.hermes.id ? nil : bot.id) } })
                .id(bot.id)
            } else {
                VStack(spacing: 0) {
                    WorkspacePaneHeader(title: "Bots", leading: { EmptyView() }, actions: { EmptyView() })
                    WorkspaceEmptyState(title: "Noch kein Hub verbunden", subtitle: "Deine Bots wohnen in Hermes. Trag den Hub in den Einstellungen unter Hermes ein.", symbol: "person.2")
                }
            }
        }
        .task { await center.refresh() }
        .sheet(isPresented: $center.creating) { BotCreateSheet(center: center) }
    }
}
#endif
