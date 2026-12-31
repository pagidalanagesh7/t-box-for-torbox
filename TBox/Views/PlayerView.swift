import SwiftUI
import AVKit

/// El motor avanzado permite subtítulos externos y duales. Apple sigue disponible para video nativo.
struct PlayerHost: View {
    let item: IdentifiedURL
    @AppStorage("player.advanced") private var advancedByDefault = true
    @State private var useAdvanced: Bool?

    private var name: String { item.title.isEmpty ? item.url.lastPathComponent : item.title }

    private var canSwitch: Bool {
        guard !item.engine, item.key?.hasPrefix("stream-") != true else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return ["mp4", "mov", "m4v"].contains(ext)
    }

    var body: some View {
        if item.engine || (canSwitch && (useAdvanced ?? advancedByDefault)) {
            EnginePlayerView(url: item.url, title: name, resumeKey: item.key,
                             cloudSubtitles: item.cloudSubtitles,
                             onUseNative: canSwitch ? { useAdvanced = false } : nil)
        } else {
            PlayerView(url: item.url, resumeKey: item.key,
                       onUseAdvanced: canSwitch ? { useAdvanced = true } : nil)
        }
    }
}

/// Reproductor nativo: pantalla completa, PiP y AirPlay.
/// Sirve para MP4/MOV/M4V. MKV y otros contenedores van a `EnginePlayerView`.
/// Con `resumeKey`, recuerda dónde quedó el video y sigue desde ahí la próxima vez.
struct PlayerView: View {
    let url: URL
    var resumeKey: String? = nil
    var onUseAdvanced: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            AVPlayerControllerView(url: url, resumeKey: resumeKey).ignoresSafeArea()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(.leading, 16)
            .padding(.top, 8)
            .accessibilityLabel(L("Cerrar"))
            if let onUseAdvanced {
                HStack {
                    Spacer()
                    Button(action: onUseAdvanced) {
                        Image(systemName: "captions.bubble")
                            .font(.headline).foregroundStyle(.white).padding(10)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel(subtitleL("Usar reproductor avanzado"))
                }
                .padding(.trailing, 16).padding(.top, 8)
            }
        }
    }
}

private struct AVPlayerControllerView: UIViewControllerRepresentable {
    let url: URL
    let resumeKey: String?

    func makeCoordinator() -> PlaybackKeeper { PlaybackKeeper() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        let player = AVPlayer(url: url)
        player.allowsExternalPlayback = true
        vc.player = player
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        if let resumeKey {
            let saved = PlaybackPositions.get(resumeKey)
            if saved > 10 { player.seek(to: CMTime(seconds: saved, preferredTimescale: 600)) }
            context.coordinator.follow(player, key: resumeKey)
        }
        player.play()
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: PlaybackKeeper) {
        coordinator.stop()
        vc.player?.pause()
    }
}

/// Guarda cada pocos segundos dónde va la reproducción.
final class PlaybackKeeper {
    private var player: AVPlayer?
    private var token: Any?
    private var key: String?

    func follow(_ player: AVPlayer, key: String) {
        self.player = player
        self.key = key
        token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 1),
                                               queue: .main) { [weak self] time in
            self?.save(time)
        }
    }

    private func save(_ time: CMTime) {
        guard let key, let item = player?.currentItem else { return }
        let seconds = time.seconds
        guard seconds.isFinite, seconds > 0 else { return }
        let duration = item.duration.seconds
        // Casi al final se da por visto: la próxima vez parte desde el principio.
        if duration.isFinite, duration > 0, seconds > duration * 0.95 {
            PlaybackPositions.clear(key)
        } else {
            PlaybackPositions.set(key, seconds)
        }
    }

    func stop() {
        if let player {
            save(player.currentTime())
            if let token { player.removeTimeObserver(token) }
        }
        token = nil
        player = nil
    }
}
