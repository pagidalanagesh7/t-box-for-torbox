import SwiftUI
import AVKit
import AetherEngine
import UniformTypeIdentifiers

/// El motor de video propio (AetherEngine): lee con FFmpeg lo que el reproductor de Apple no abre
/// (MKV, AVI, DTS, TrueHD…) y lo muestra con el mismo reproductor del sistema.
/// Uno solo para toda la app, como pide el motor.
@MainActor
enum EnginePlayer {
    static let shared: AetherEngine? = {
        guard let engine = try? AetherEngine() else { return nil }
        // Aquí no hay AVPlayerViewController, así que nadie más activa el audio al reproducir.
        engine.nativeAudioSessionActivationEnabled = true
        return engine
    }()
}

/// Reproductor para MKV y otros formatos que iOS no abre. Controles propios: el motor no trae ninguno.
struct EnginePlayerView: View {
    let url: URL
    let title: String
    var resumeKey: String? = nil
    var cloudSubtitles: [CloudSubtitleSource] = []
    var onUseNative: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var phase: PlaybackPhase = .loading
    @State private var time: Double = 0
    @State private var sourceTime: Double = 0
    @State private var duration: Double = 0
    @State private var audioTracks: [TrackInfo] = []
    @State private var subtitleTracks: [TrackInfo] = []
    @State private var activeAudio: Int?
    @State private var activeSubtitle: Int?
    @State private var cues: [SubtitleCue] = []
    @State private var secondaryCues: [SubtitleCue] = []
    @State private var activeSecondary: Int?
    @State private var importedTracks: [ExternalSubtitleTrack] = []
    @State private var subtitleTask: Task<Void, Never>?
    @State private var subtitleBusy = false
    @State private var sessionClosed = false
    @State private var subtitleError: String?
    @State private var showImporter = false
    @State private var showOnline = false
    @State private var showSubtitleOptions = false
    @State private var subtitleDelay: Double = 0
    @AppStorage("player.subtitle.language") private var subtitleLanguage = ""
    @AppStorage("player.subtitle.size") private var subtitleSize = 21.0
    @AppStorage("player.subtitle.opacity") private var subtitleOpacity = 0.35
    @AppStorage("player.subtitle.color") private var subtitleColor = "white"
    @AppStorage("player.subtitle.position") private var subtitlePosition = "bottom"
    @State private var showControls = true
    @State private var scrubbing: Double?
    @State private var failure: String?
    @State private var lastSaved: Double = 0
    @State private var hideTask: Task<Void, Never>?
    @State private var pip: PictureInPictureSession?
    @State private var pipPossible = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let engine = EnginePlayer.shared {
                AetherPlayerSurface(engine: engine)
                    .ignoresSafeArea()
                    .onReceive(engine.$playbackPhase) { new in
                        phase = new
                        if case .error(let text) = new { failure = text }
                    }
                    .onReceive(engine.$duration) { duration = $0 }
                    .onReceive(engine.$audioTracks) { audioTracks = $0 }
                    .onReceive(engine.$subtitleTracks) { subtitleTracks = $0 }
                    .onReceive(engine.$activeAudioTrackIndex) { activeAudio = $0 }
                    .onReceive(engine.$activeSubtitleTrackIndex) { activeSubtitle = $0 }
                    .onReceive(engine.$subtitleCues) { cues = $0 }
                    .onReceive(engine.$secondarySubtitleCues) { secondaryCues = $0 }
                    .onReceive(engine.$activeSecondarySubtitleTrackIndex) { activeSecondary = $0 }
                    .onReceive(engine.clock.$currentTime) { tick($0) }
                    .onReceive(engine.clock.$sourceTime) { sourceTime = $0 }
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    .onTapGesture { toggleControls() }
                if isBusy, failure == nil { ProgressView().tint(.white).controlSize(.large) }
                if showControls || failure != nil { controls(engine) }
                // Encima de los controles, para que su sombra no apague el texto.
                subtitles
                if subtitleBusy { ProgressView().tint(.white).padding(16).background(.ultraThinMaterial, in: Capsule()) }
            } else {
                VStack(spacing: 12) {
                    message(L("No se pudo iniciar el reproductor."))
                    Button(L("Cerrar")) { dismiss() }.buttonStyle(.bordered)
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(!showControls)
        .task { await start() }
        .onDisappear { close() }
        .onChange(of: subtitleDelay) { _, value in EnginePlayer.shared?.setSoftwareSubtitleDelay(value) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let selected = urls.first { importLocalSubtitle(selected) }
            case .failure(let error):
                if !TorBoxAPI.isCancellation(error) { subtitleError = error.localizedDescription }
            }
            scheduleHide()
        }
        .sheet(isPresented: $showSubtitleOptions, onDismiss: scheduleHide) {
            SubtitleOptionsView(language: $subtitleLanguage, size: $subtitleSize, opacity: $subtitleOpacity,
                                color: $subtitleColor, position: $subtitlePosition, delay: $subtitleDelay)
        }
        .sheet(isPresented: $showOnline, onDismiss: scheduleHide) {
            OnlineSubtitleView(videoName: title, preferredLanguage: subtitleLanguage) { data, name, language in
                try await attachSubtitle(data: data, name: name, language: language)
            }
        }
        .alert(subtitleL("Error de subtítulos"), isPresented: Binding(get: { subtitleError != nil },
            set: { if !$0 { subtitleError = nil } })) {
            Button("OK", role: .cancel) { subtitleError = nil }
        } message: { Text(subtitleError ?? "") }
    }

    // MARK: Subtítulos

    private func visibleCues(_ list: [SubtitleCue]) -> [SubtitleCue] {
        let adjustedTime = SubtitleFiles.cueTime(source: sourceTime, delay: subtitleDelay)
        return list.filter { $0.startTime <= adjustedTime && adjustedTime < $0.endTime }
    }

    private var subtitles: some View {
        GeometryReader { geo in
            let primary = visibleCues(cues)
            let secondary = visibleCues(secondaryCues)
            VStack(spacing: 4) {
                cueGroup(subtitlePosition == "top" ? primary : secondary, width: geo.size.width, height: geo.size.height)
                Spacer(minLength: 0)
                cueGroup(subtitlePosition == "top" ? secondary : primary, width: geo.size.width, height: geo.size.height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, showControls ? 70 : 18)
            .padding(.bottom, showControls ? 110 : 28)
            .padding(.horizontal, 24)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private func cueGroup(_ list: [SubtitleCue], width: CGFloat, height: CGFloat) -> some View {
        ForEach(list) { cue in
            switch cue.body {
            case .text(let text):
                subtitleText(text)
            case .richText(let runs):
                // Preserve the readable text; authored ASS styling/placement is not reproduced here.
                subtitleText(runs.map(\.text).joined())
            case .image(let image):
                Image(decorative: image.cgImage, scale: 1)
                    .resizable().scaledToFit()
                    .frame(maxWidth: width * 0.8, maxHeight: height * 0.25)
            }
        }
    }

    private func subtitleText(_ text: String) -> some View {
        Text(verbatim: text.trimmingCharacters(in: .whitespacesAndNewlines))
            .font(.system(size: CGFloat(subtitleSize), weight: .semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(subtitleColor == "yellow" ? Color.yellow : Color.white)
            .shadow(color: .black, radius: 2, x: 0, y: 1)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Color.black.opacity(subtitleOpacity), in: RoundedRectangle(cornerRadius: 4))
    }

    private func openSubtitlePanel(_ action: () -> Void) {
        hideTask?.cancel()
        showControls = true
        action()
    }

    private var canImportSubtitle: Bool {
        switch phase {
        case .playing, .paused: return !subtitleBusy && failure == nil
        default: return false
        }
    }

    private func importLocalSubtitle(_ selected: URL) {
        performSubtitleImport {
            let data = try await SubtitleIO.readLocal(selected)
            try await attachSubtitle(data: data, name: selected.lastPathComponent,
                                     language: SubtitleFiles.languageHint(selected.lastPathComponent, video: title))
        }
    }

    private func importCloudSubtitle(_ source: CloudSubtitleSource) {
        performSubtitleImport {
            let remote = try await source.resolve()
            let data = try await SubtitleIO.fetch(URLRequest(url: remote))
            try await attachSubtitle(data: data, name: source.name, language: source.language)
        }
    }

    private func performSubtitleImport(_ action: @escaping @MainActor () async throws -> Void) {
        guard !subtitleBusy else { return }
        showControls = true
        hideTask?.cancel()
        subtitleBusy = true
        subtitleTask = Task { @MainActor in
            defer { subtitleBusy = false; subtitleTask = nil; scheduleHide() }
            do { try await action() }
            catch is CancellationError {}
            catch {
                if !Task.isCancelled { subtitleError = subtitleL("No se pudo cargar el subtítulo") + ": " + error.localizedDescription }
            }
        }
    }

    @MainActor private func attachSubtitle(data: Data, name: String, language: String?) async throws {
        guard !sessionClosed, let engine = EnginePlayer.shared else { throw CancellationError() }
        try Task.checkCancellation()
        let local = try SubtitleIO.temporaryFile(data: data, fileName: name)
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: local) } }
        let track = ExternalSubtitleTrack(url: local, name: (name as NSString).lastPathComponent,
                                          language: language, httpHeaders: [:])
        // Decode with resource limits before replacing the existing track.
        let candidate = try await engine.prepareExternalSubtitle(track)
        defer { candidate.discard() }
        try Task.checkCancellation()
        guard !sessionClosed else { throw CancellationError() }
        _ = try engine.commitExternalSubtitle(candidate)
        committed = true
        importedTracks.append(track)
    }

    private func nearbySubtitles() -> [ExternalSubtitleTrack] {
        guard url.isFileURL else { return [] }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let siblings = (try? FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(),
                        includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        return siblings.filter { SubtitleFiles.matches($0.lastPathComponent, video: url.lastPathComponent) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { file in
                guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                      values.isSymbolicLink != true, let size = values.fileSize,
                      SubtitleFiles.allowedSize(Int64(size)) else { return nil }
                return ExternalSubtitleTrack(url: file, name: file.lastPathComponent,
                                             language: SubtitleFiles.languageHint(file.lastPathComponent, video: url.lastPathComponent),
                                             httpHeaders: [:], formatHint: SubtitleFiles.fileExtension(file.lastPathComponent))
            }
    }

    // MARK: Controles

    private var isBusy: Bool {
        switch phase {
        case .loading, .seeking, .rebuffering, .stalled: return true
        default: return false
        }
    }

    private var isPlaying: Bool {
        if case .playing = phase { return true }
        return false
    }

    private var isEnded: Bool {
        if case .ended = phase { return true }
        return false
    }

    private func controls(_ engine: AetherEngine) -> some View {
        VStack {
            HStack(spacing: 14) {
                round("xmark", L("Cerrar")) { dismiss() }
                Text(verbatim: title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if pipPossible { round("pip.enter", L("Imagen flotante")) { pip?.start() } }
                RoutePicker().frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
                    .accessibilityLabel(Text("AirPlay"))
                tracksMenu(engine)
            }
            Spacer()
            if let failure {
                message(failure)
            } else {
                HStack(spacing: 44) {
                    big("gobackward.10", L("Retroceder 10 segundos")) { jump(-10, engine) }
                    big(isEnded ? "arrow.counterclockwise" : isPlaying ? "pause.fill" : "play.fill",
                        isEnded ? L("Ver de nuevo") : isPlaying ? L("Pausar") : L("Reproducir"), size: 44) {
                        // Al terminar, el motor no vuelve a partir solo: hay que cargar de nuevo.
                        if isEnded { Task { await load(from: 0) } } else { engine.togglePlayPause() }
                        scheduleHide()
                    }
                    big("goforward.30", L("Avanzar 30 segundos")) { jump(30, engine) }
                }
            }
            Spacer()
            if failure == nil, duration > 0 {
                VStack(spacing: 4) {
                    Slider(value: Binding(get: { scrubbing ?? min(time, duration) },
                                          set: { scrubbing = $0 }),
                           in: 0...duration) { editing in
                        if editing { hideTask?.cancel(); return }
                        guard let target = scrubbing else { return }
                        Task {
                            await engine.seek(to: target)
                            scrubbing = nil
                            scheduleHide()
                        }
                    }
                    .tint(Brand.accent)
                    HStack {
                        Text(verbatim: clock(scrubbing ?? time))
                        Spacer()
                        Text(verbatim: clock(duration))
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.6)],
                                   startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false))
    }

    private func tracksMenu(_ engine: AetherEngine) -> some View {
        Menu {
            if audioTracks.count > 1 {
                Section("Audio") {
                    ForEach(audioTracks) { track in
                        Button { engine.selectAudioTrack(index: track.id) } label: {
                            trackRow(EngineTrackLabel.text(track), selected: track.id == activeAudio)
                        }
                    }
                }
            }
            Section(subtitleL("Subtítulo principal")) {
                Button { engine.clearSubtitle(); scheduleHide() } label: {
                    trackRow(L("Ninguno"), selected: activeSubtitle == nil)
                }
                ForEach(subtitleTracks) { track in
                    Button { engine.selectSubtitleTrack(index: track.id); scheduleHide() } label: {
                        trackRow(EngineTrackLabel.text(track), selected: track.id == activeSubtitle)
                    }
                }
            }
            Menu(subtitleL("Segundo subtítulo")) {
                Button { engine.clearSecondarySubtitle(); scheduleHide() } label: {
                    trackRow(L("Ninguno"), selected: activeSecondary == nil)
                }
                ForEach(subtitleTracks) { track in
                    Button { engine.selectSecondarySubtitleTrack(index: track.id); scheduleHide() } label: {
                        trackRow(EngineTrackLabel.text(track), selected: track.id == activeSecondary)
                    }
                }
            }
            Section {
                Button { openSubtitlePanel { showImporter = true } } label: {
                    Label(subtitleL("Cargar archivo de subtítulos"), systemImage: "folder")
                }.disabled(!canImportSubtitle)
                if !cloudSubtitles.isEmpty {
                    Menu(subtitleL("Subtítulos de la descarga")) {
                        ForEach(cloudSubtitles) { source in
                            Button { importCloudSubtitle(source) } label: { Text(verbatim: source.name) }
                        }
                    }.disabled(!canImportSubtitle)
                }
                Button { openSubtitlePanel { showOnline = true } } label: {
                    Label(subtitleL("Subtítulos en línea"), systemImage: "magnifyingglass")
                }.disabled(!canImportSubtitle)
                Button { openSubtitlePanel { showSubtitleOptions = true } } label: {
                    Label(subtitleL("Ajustes de subtítulos"), systemImage: "slider.horizontal.3")
                }
                if let onUseNative {
                    Button(action: onUseNative) {
                        Label(subtitleL("Usar reproductor de Apple"), systemImage: "play.rectangle")
                    }
                }
            }
        } label: {
            Image(systemName: "captions.bubble").font(.headline).foregroundStyle(.white)
                .frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel(Text("Audio y subtítulos"))
    }

    @ViewBuilder private func trackRow(_ text: String, selected: Bool) -> some View {
        if selected { Label(text, systemImage: "checkmark") } else { Text(verbatim: text) }
    }

    private func round(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.headline).foregroundStyle(.white)
                .frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel(label)
    }

    private func big(_ icon: String, _ label: String, size: CGFloat = 30, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 64, height: 64).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private func message(_ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.title).foregroundStyle(.orange)
            Text(verbatim: text).multilineTextAlignment(.center).foregroundStyle(.white)
            Text("Prueba abrirlo en Infuse, VLC, VidHub u Outplayer.").font(.footnote).foregroundStyle(.white.opacity(0.7))
            if let onUseNative {
                Button(subtitleL("Usar reproductor de Apple"), action: onUseNative).buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
    }

    // MARK: Acciones

    private func start() async {
        guard let engine = EnginePlayer.shared else { return }
        let session = PictureInPictureSession(engine: engine)
        session.canStartAutomaticallyFromInline = true
        session.onRestoreUserInterface = { done in done(true) }
        pip = session
        await load(from: resumeKey.map(PlaybackPositions.get) ?? 0)
        for await possible in session.$isPossible.values { pipPossible = possible }
    }

    private func load(from saved: Double) async {
        guard let engine = EnginePlayer.shared else { return }
        failure = nil
        do {
            var options = LoadOptions(preferredAudioLanguages: EngineTrackLabel.preferredLanguages)
            options.preferredSubtitleLanguages = subtitleLanguage.isEmpty ? [] : [subtitleLanguage]
            options.externalSubtitles = nearbySubtitles() + importedTracks
            engine.maximumSubtitleOffsetSeconds = 10
            engine.setSoftwareSubtitleDelay(subtitleDelay)
            _ = try await engine.load(url: url, startPosition: saved > 10 ? saved : nil, options: options)
            scheduleHide()
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }

    private func close() {
        sessionClosed = true
        hideTask?.cancel()
        subtitleTask?.cancel()
        save(time, force: true)
        pip?.stop()
        EnginePlayer.shared?.stop()
        EnginePlayer.shared?.setSoftwareSubtitleDelay(0)
        for track in importedTracks { try? FileManager.default.removeItem(at: track.url) }
        importedTracks.removeAll()
    }

    private func tick(_ seconds: Double) {
        time = seconds
        save(seconds, force: false)
    }

    /// Guarda cada pocos segundos dónde va, igual que el reproductor de MP4.
    private func save(_ seconds: Double, force: Bool) {
        guard let resumeKey, seconds.isFinite, seconds > 0 else { return }
        guard force || abs(seconds - lastSaved) >= 5 else { return }
        lastSaved = seconds
        if duration > 0, seconds > duration * 0.95 {
            PlaybackPositions.clear(resumeKey)
        } else {
            PlaybackPositions.set(resumeKey, seconds)
        }
    }

    private func jump(_ delta: Double, _ engine: AetherEngine) {
        guard !isEnded else { return }
        let target = max(0, duration > 0 ? min(time + delta, duration - 1) : time + delta)
        Task { await engine.seek(to: target) }
        scheduleHide()
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
        if showControls { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard !sessionClosed else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, isPlaying, scrubbing == nil, !subtitleBusy,
                  !showImporter, !showOnline, !showSubtitleOptions else { return }
            withAnimation(.easeInOut(duration: 0.2)) { showControls = false }
        }
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension EngineTrackLabel {
    static func text(_ track: TrackInfo) -> String {
        text(name: track.name, language: track.language, codec: track.codec, channels: track.channels)
    }
}

/// El botón de AirPlay del sistema.
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor(Brand.accent)
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
