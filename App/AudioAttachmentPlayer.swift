import SwiftUI
import AVFoundation
#if canImport(GooglyShared)
import GooglyShared
#endif

/// Plays audio attachments in the chat. One at a time; nothing starts on its own.
@MainActor
final class ChatAudioPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = ChatAudioPlayback()

    @Published private(set) var currentID: UUID?
    @Published private(set) var isPlaying = false
    @Published private(set) var position: TimeInterval = 0
    /// The player's own clock (position is its 5 Hz copy for the UI).
    var elapsed: TimeInterval { player?.currentTime ?? position }

    private var player: AVAudioPlayer?
    private var ticker: Timer?
    #if os(iOS)
    private var previousCategory: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    #endif

    func toggle(_ id: UUID, data: Data) throws {
        if currentID == id, let player {
            if player.isPlaying { pause() } else { resume(player) }
            return
        }
        stop()
        let next = try AVAudioPlayer(data: data)
        next.delegate = self
        next.prepareToPlay()
        player = next
        currentID = id
        position = 0
        resume(next)
    }

    func seek(_ id: UUID, to fraction: Double) {
        guard currentID == id, let player else { return }
        player.currentTime = max(0, min(1, fraction)) * player.duration
        position = player.currentTime
    }

    func stop() {
        player?.stop()
        player = nil
        currentID = nil
        isPlaying = false
        position = 0
        ticker?.invalidate(); ticker = nil
        restoreSession()
    }

    private func resume(_ player: AVAudioPlayer) {
        prepareSession()
        player.play()
        isPlaying = true
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                self.position = player.currentTime
            }
        }
    }

    private func pause() {
        player?.pause()
        isPlaying = false
        ticker?.invalidate(); ticker = nil
        position = player?.currentTime ?? position
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }

    private func prepareSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // During a call the session already plays and records; leave it alone.
        guard session.category != .playAndRecord, previousCategory == nil else { return }
        previousCategory = (session.category, session.mode, session.categoryOptions)
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        #endif
    }

    private func restoreSession() {
        #if os(iOS)
        guard let previous = previousCategory else { return }
        previousCategory = nil
        try? AVAudioSession.sharedInstance().setCategory(previous.0, mode: previous.1, options: previous.2)
        #endif
    }
}

/// A compact player for an audio attachment: play/pause, progress, duration, loading and error states.
struct AudioAttachmentPlayer: View {
    init(model: WorkspaceModel, attachment: ChatAttachment) {
        self.init(attachment: attachment) { [weak model] in await model?.attachmentData(attachment.id) }
    }

    init(attachment: ChatAttachment, fetch: @escaping () async -> Data?) {
        self.attachment = attachment; self.fetch = fetch
    }

    var attachment: ChatAttachment
    /// Fetches the bytes (from the Mac workspace, or from the hub in the phone-only Threads tab).
    var fetch: () async -> Data?
    @ObservedObject private var playback = ChatAudioPlayback.shared

    enum LoadState: Equatable { case idle, loading, ready(Data, TimeInterval), failed(String) }
    @State private var state: LoadState = .idle

    private var isCurrent: Bool { playback.currentID == attachment.id }
    private var duration: TimeInterval? { if case .ready(_, let d) = state { return d } else { return nil } }

    var body: some View {
        HStack(spacing: 10) {
            button
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(attachment.name).font(.plexSans(12)).foregroundStyle(.white).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(timeLabel).font(.plexMono(11)).foregroundStyle(Theme.soft).monospacedDigit()
                }
                if case .failed(let message) = state {
                    Text(message).font(.plexSans(11)).foregroundStyle(Theme.peach).lineLimit(2)
                } else {
                    progressBar
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: 320, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .task(id: attachment.id) { await load() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Audio \(attachment.name), \(timeLabel)")
    }

    @ViewBuilder private var button: some View {
        Button(action: tap) {
            ZStack {
                Circle().fill(Theme.accent)
                switch state {
                case .loading:
                    ProgressView().controlSize(.small).tint(.white)
                case .failed:
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                default:
                    Image(systemName: isCurrent && playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .offset(x: isCurrent && playback.isPlaying ? 0 : 1)
                }
            }
            .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .disabled(state == .loading)
        .accessibilityLabel(failedState ? "Erneut laden" : isCurrent && playback.isPlaying ? "Pause" : "Abspielen")
    }

    private var failedState: Bool { if case .failed = state { return true } else { return false } }

    private var progressBar: some View {
        GeometryReader { geo in
            let fraction = progress
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(Theme.accentLight).frame(width: max(0, geo.size.width * fraction))
            }
            .frame(height: 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                guard isCurrent, geo.size.width > 0 else { return }
                playback.seek(attachment.id, to: value.location.x / geo.size.width)
            })
        }
        .frame(height: 12)
    }

    private var progress: Double {
        guard isCurrent, let duration, duration > 0 else { return 0 }
        return min(1, playback.position / duration)
    }

    private var timeLabel: String {
        switch state {
        case .loading: return "Lädt …"
        case .failed: return "Fehler"
        case .idle: return "–:––"
        case .ready(_, let duration):
            return isCurrent ? "\(Self.format(playback.position)) / \(Self.format(duration))" : Self.format(duration)
        }
    }

    static func format(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func load() async {
        if case .ready = state { return }
        state = .loading
        guard let data = await fetch(), !data.isEmpty else {
            state = .failed("Audio nicht verfügbar. Ist der Mac bzw. Bluey Hub erreichbar?")
            return
        }
        guard let probe = try? AVAudioPlayer(data: data) else {
            state = .failed("Diese Audiodatei kann nicht abgespielt werden.")
            return
        }
        state = .ready(data, probe.duration)
    }

    private func tap() {
        switch state {
        case .ready(let data, _):
            do { try playback.toggle(attachment.id, data: data) }
            catch { state = .failed("Diese Audiodatei kann nicht abgespielt werden.") }
        case .failed, .idle:
            Task { await load() }
        case .loading:
            break
        }
    }
}
