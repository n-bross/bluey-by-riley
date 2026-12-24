import SwiftUI
#if canImport(GooglyShared)
import GooglyShared
#endif

/// A bot's own picture from Hermes, or its first letter.
struct BotAvatar: View {
    var bot: HermesBot
    var size: CGFloat = 32

    var body: some View {
        Group {
            if let image = bot.avatar.flatMap(PlatformImage.make) {
                image.resizable().interpolation(.high).scaledToFit()
            } else if bot.id == BotCenter.hermes.id {
                HermesModelIcon(size: size * 0.88)
            } else {
                Circle().fill(Theme.accent).padding(size * 0.06)
                    .overlay { Text(bot.name.prefix(1).uppercased()).font(.system(size: size * 0.42, weight: .semibold, design: .rounded)).foregroundStyle(.white) }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Who answers in a chat, as a picture: a bot, Hermes itself or the app.
struct ChatPartnerIcon: View {
    var model: String
    var bots: [HermesBot]
    var size: CGFloat = 14

    var body: some View {
        if let id = HermesBot.id(in: model) { BotAvatar(bot: bots.first { $0.id == id } ?? HermesBot(id: id, name: id), size: size) }
        else if model == "hermes" { HermesModelIcon(size: size) }
        else { AppMark(size: size) }
    }
}

/// Pick who a new chat is with: the app's usual partner or one of Hermes' bots.
struct ChatPartnerPicker: View {
    /// Chat models: the usual one first, then the bots.
    var partners: [(model: String, name: String)]
    var bots: [HermesBot]
    var selected: String
    var choose: (String) -> Void

    var body: some View {
        // Everybody stays in sight: one row, or as few even rows as fit.
        ViewThatFits(in: .horizontal) {
            ForEach([1, 2, 3], id: \.self) { rows(of: (partners.count + $0 - 1) / $0) }
            rows(of: 3)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mit wem willst du reden?")
    }

    private func rows(of count: Int) -> some View {
        VStack(spacing: 4) {
            ForEach(Array(stride(from: 0, to: partners.count, by: max(count, 1))), id: \.self) { start in
                HStack(spacing: 4) {
                    ForEach(partners[start..<min(start + max(count, 1), partners.count)], id: \.model) { partner in
                        PartnerButton(partner: partner, bots: bots, selected: partner.model == selected) { choose(partner.model) }
                    }
                }
            }
        }
    }

    private struct PartnerButton: View {
        var partner: (model: String, name: String)
        var bots: [HermesBot]
        var selected: Bool
        var action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                VStack(spacing: 6) {
                    ChatPartnerIcon(model: partner.model, bots: bots, size: 36)
                        .frame(width: 40, height: 40)
                    Text(partner.name).font(.ui(12).weight(selected ? .medium : .regular)).lineLimit(1)
                        .foregroundStyle(selected ? Theme.text : Theme.soft)
                }
                .padding(.vertical, 8)
                .frame(width: 92)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                    if selected { shape.fill(Theme.raised).overlay(shape.strokeBorder(Theme.line)) }
                    else if hovering { shape.fill(Theme.card) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(bots.first { $0.model == partner.model }?.about ?? partner.name)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}
