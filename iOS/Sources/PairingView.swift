import SwiftUI

/// Shown until the phone finds the Mac, with the ways to go on.
struct PairingView: View {
    var onPlay: () -> Void
    /// Chats, todos and notes work without the Mac (through the hub).
    var openHub: () -> Void
    var openWorkspace: () -> Void

    var body: some View {
        HStack(spacing: 56) {
            AppMark(size: 120)

            VStack(alignment: .leading, spacing: 14) {
                Text("Verbinde deinen Mac")
                    .font(.fredoka(32))
                    .foregroundStyle(Color(hex: 0xF4F1FA))
                Text("Öffne auf dem Mac das Keramik-Menü und wähle „iPhone koppeln (QR)“. Einmal scannen reicht, danach verbinden sich beide im selben WLAN von selbst.")
                    .font(.plexSans(16))
                    .foregroundStyle(Color(hex: Palette.inkSoft))
                    .frame(maxWidth: 380, alignment: .leading)
                HStack(spacing: 10) {
                    ProgressView().tint(Color(hex: Palette.blue1))
                    Text("Suche deinen Mac …")
                        .font(.plexMono(13))
                        .foregroundStyle(Color(hex: Palette.inkSoft))
                }
                .padding(.top, 4)
                Button(action: onPlay) {
                    Text("Mac koppeln (QR scannen)")
                        .font(.plexSans(15).weight(.semibold))
                        .foregroundStyle(Color(hex: 0xF4F1FA))
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(Color(hex: Palette.panel), in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                Button(action: openHub) {
                    Text("Hub öffnen")
                        .font(.plexSans(15).weight(.semibold))
                        .foregroundStyle(Color(hex: 0xF4F1FA))
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(Color(hex: 0x346BF1), in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                Button("Chats, Todos und Notizen öffnen", action: openWorkspace)
                    .font(.plexSans(15).weight(.semibold))
                    .foregroundStyle(Color(hex: 0xF4F1FA))
                    .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 72)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}
