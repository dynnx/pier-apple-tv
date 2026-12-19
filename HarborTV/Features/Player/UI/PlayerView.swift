import SwiftUI

/// Harbor's full-screen player. Present it over everything while `PlayerPresenter.shared.current` is set:
///
///     if let request = PlayerPresenter.shared.current { PlayerView(request: request) }
///
/// Passing a new request (next episode, another stream, another channel) swaps playback in place, so do
/// not give the view an `.id` tied to the request.
struct PlayerView: View {
    let request: PlaybackRequest
    /// Called instead of `PlayerPresenter.shared.dismiss()` when the player closes (for embedding).
    var onClose: (() -> Void)?

    @State private var controls: PlayerControls?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controls {
                PlayerScreen(controls: controls)
                    .id(ObjectIdentifier(controls))
            }
        }
        .task(id: request.id) { open(request) }
        .onDisappear {
            // A session handed to picture in picture plays on without the player.
            if let session = controls?.session, !PlayerPiP.shared.isHolding(session) { session.stop() }
        }
    }

    private func open(_ request: PlaybackRequest) {
        guard controls?.session.request.id != request.id else { return }
        // Normally the outgoing session already stopped itself; this covers a request replaced from outside.
        controls?.session.stop(.replacing)
        // Coming back from picture in picture: the session is still playing, so wrap the player around it.
        if let held = PlayerPiP.shared.takeSession(for: request) {
            controls = PlayerControls(session: held)
            return
        }
        let session = PlayerSession(request: request)
        if let onClose { session.onClose = onClose }
        controls = PlayerControls(session: session)
        session.start()
    }
}

/// Trailers and loose clips: the same player without resume, progress or Up Next.
struct TrailerPlayerView: View {
    let request: PlaybackRequest
    var onClose: (() -> Void)?

    init(url: URL, title: String, headers: [String: String] = [:], onClose: (() -> Void)? = nil) {
        request = PlaybackRequest(kind: .trailer, url: url, headers: headers, title: title)
        self.onClose = onClose
    }

    init(request: PlaybackRequest, onClose: (() -> Void)? = nil) {
        var trailer = request
        if trailer.kind == .video { trailer.kind = .trailer }
        self.request = trailer
        self.onClose = onClose
    }

    var body: some View {
        PlayerView(request: request, onClose: onClose)
    }
}

struct PlayerScreen: View {
    let controls: PlayerControls
    @Environment(\.theme) private var theme

    private var session: PlayerSession { controls.session }

    var body: some View {
        ZStack {
            PlayerSurface(videoLayer: session.engine?.videoLayer, acceptsInput: controls.surfaceHasFocus, onBack: controls.back,
                          onPlayPause: controls.playPauseFromMenu, onActivity: controls.remoteTouched) { command in
                controls.handle(command)
            }
            .ignoresSafeArea()

            // Everything in this group is display only; hit testing is off so it can never shadow the surface's focus.
            Group {
                PlayerLoadingBackdrop(session: session)
                if !session.request.parts.isEmpty { PlayerSoundBackdrop(session: session) }
                if controls.mode == .transport || controls.mode == .menu {
                    PlayerTransportOverlay(controls: controls)
                        .transition(.opacity)
                }
                SublingLayer(controls: controls)
                PlayerStatusLayer(session: session)
                PlayerPrompts(controls: controls)
                TogetherPlayerOverlay()
                if session.showStats { PlayerStatsHUD(session: session) }
                PlayerRecordingBadge(session: session)
            }
            .allowsHitTesting(false)

            if controls.mode == .menu {
                PlayerMenuRow(controls: controls, interactive: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.bottom, PlayerLayout.bottomInset)
                    .ignoresSafeArea()
            }
            if controls.mode == .wordCard, let card = controls.subling.card {
                SublingCardView(card: card, controls: controls)
                    .transition(.playerSide)
            }
            if case .panel(let kind) = controls.mode {
                PlayerPanelHost(kind: kind, controls: controls)
                    .id(kind)
                    .transition(.playerSide)
            }
            if case .failed(let failure) = session.phase {
                PlayerErrorView(failure: failure, session: session)
            }
        }
        .animation(.player(0.22), value: controls.mode)
        .animation(.player(0.22), value: session.phase)
        #if DEBUG
        .task { await PlayerDebugRoutes.drive(controls) }
        #endif
        // The controls stay longer on a paused picture; start over with the right time.
        .onChange(of: session.state.paused) { controls.noteActivity() }
        .onChange(of: controls.mode, initial: true) { _, mode in
            session.setControlsUp(mode == .transport || mode == .menu)
        }
        .onChange(of: session.phase) { _, phase in
            // The error screen takes over the remote; a panel left open underneath would fight it for focus.
            if case .failed = phase { controls.dismissPanels() }
        }
    }
}

enum PlayerLayout {
    static let bottomInset: CGFloat = 56
    static let menuRowHeight: CGFloat = 70
    /// Between the rows of a panel.
    static var rowSpacing: CGFloat { Studio.on ? 4 : 12 }
}

extension Animation {
    static func player(_ duration: Double) -> Animation? { Studio.on ? .studio(duration) : .easeOut(duration: duration) }
}

extension AnyTransition {
    /// How panels, cards and prompts come in from the right.
    static var playerSide: AnyTransition { (Studio.on ? AnyTransition.offset(x: 28) : .move(edge: .trailing)).combined(with: .opacity) }
}

extension PlayerSession {
    /// Studio's loading screen covers the player: nothing to see yet, and no cover of an audiobook to show instead.
    var showsLoader: Bool { Studio.on && phase == .opening && !state.hasVideo && request.parts.isEmpty }
}

/// What is listened to: its cover, and the chapter being read.
private struct PlayerSoundBackdrop: View {
    let session: PlayerSession

    var body: some View {
        let request = session.request
        let studio = Studio.on
        ZStack {
            RemoteImage(url: request.artwork, maxPixel: 600) { Color.black }
                .scaledToFill().blur(radius: 70).opacity(studio ? 0.34 : 0.5)
            VStack(spacing: 34) {
                RemoteImage(url: request.artwork, maxPixel: 900, contentMode: .fit) { ArtPlaceholder(symbol: "headphones") }
                    .frame(width: 460, height: 460)
                    .clipShape(RoundedRectangle(cornerRadius: studio ? Studio.groupRadius : 22, style: .continuous))
                    .opacity(session.phase == .opening ? 0.4 : 1)
                if let chapter = request.chapter(at: session.state.position) {
                    Text(chapter.title).font(studio ? .studio(30, .medium) : .harborRowTitle).foregroundStyle(.white.opacity(0.85)).lineLimit(2).multilineTextAlignment(.center)
                        .frame(maxWidth: 1100)
                }
            }
            .padding(.bottom, 120)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .clipped()
        .ignoresSafeArea()
    }
}

/// Artwork behind the spinner until the first frame arrives.
private struct PlayerLoadingBackdrop: View {
    let session: PlayerSession

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    /// The artwork, dim and out of focus, with the title's logo, what is happening and where it comes from.
    @ViewBuilder
    private var studio: some View {
        if session.showsLoader {
            let request = session.request
            ZStack {
                Color.black
                    .overlay {
                        RemoteImage(url: request.item?.backdrop ?? request.episode?.thumbnail, maxPixel: 900) { Color.black }
                            .blur(radius: 24, opaque: true)
                            .opacity(0.34)
                    }
                    .clipped()
                VStack(spacing: 16) {
                    name(request)
                    PlayerStudioLine(session: session)
                    HStack(spacing: 16) {
                        ProgressView()
                        Text(session.isReconnecting ? "Reconnecting…" : "Loading…").font(.studio(Studio.labelSize)).foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(.top, 22)
                    if let people = TorrentEngine.shared.line(for: request) {
                        Text(people).font(.studio(Studio.metaSize)).foregroundStyle(.white.opacity(0.65)).monospacedDigit()
                    }
                    if let source = request.sourceLabel?.split(separator: "\n").first, !source.isEmpty {
                        Text(source).font(.studio(Studio.metaSize)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1000)
            }
            .ignoresSafeArea()
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func name(_ request: PlaybackRequest) -> some View {
        let text = Text(request.title).font(.studioTitle(52)).foregroundStyle(.white).lineLimit(2)
        if let logo = request.item?.logo {
            StudioLogo(url: logo, box: CGSize(width: 900, height: 170), alignment: .center) { text }
                .frame(width: 900, height: 170)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(request.title)
        } else {
            text
        }
    }

    @ViewBuilder
    private var classic: some View {
        if session.phase == .opening, !session.state.hasVideo, let backdrop = session.request.item?.backdrop ?? session.request.episode?.thumbnail {
            RemoteImage(url: backdrop, maxPixel: 1920) { Color.black }
                .overlay(Color.black.opacity(0.6))
                .ignoresSafeArea()
                .transition(.opacity)
        }
    }
}

/// Spinner, buffering percentage and short notices.
private struct PlayerStatusLayer: View {
    let session: PlayerSession
    @Environment(\.theme) private var theme

    private var status: String? {
        let state = session.state
        if case .failed = session.phase { return nil }
        if session.showsLoader { return nil }
        let people = TorrentEngine.shared.line(for: session.request).map { "  \($0)" } ?? ""
        if session.phase == .opening { return (session.isReconnecting ? "Reconnecting…" : "Loading…") + people }
        if state.pausedForCache { return (state.cachePercent > 0 ? "Buffering \(min(99, state.cachePercent))%" : "Buffering…") + people }
        return nil
    }

    var body: some View {
        ZStack {
            if let status, Studio.on {
                HStack(spacing: 18) {
                    ProgressView()
                    Text(status).font(.studio(Studio.labelSize, .medium)).foregroundStyle(.white).monospacedDigit()
                }
                .padding(.horizontal, 30).frame(height: 76)
                .background(Studio.onArt, in: Capsule())
                .transition(.opacity)
            } else if let status {
                VStack(spacing: 22) {
                    ProgressView().scaleEffect(1.6)
                    Text(status).font(.harborLabel).foregroundStyle(.white.opacity(0.9)).monospacedDigit()
                }
                .padding(.horizontal, 44).padding(.vertical, 34)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .transition(.opacity)
            }
            if let boost = session.boostSpeed {
                Label(String(format: "%g× while held", boost), systemImage: "forward.fill")
                    .font(.harborLabel).foregroundStyle(.white).monospacedDigit()
                    .padding(.horizontal, 30).padding(.vertical, 16)
                    .background(Studio.on ? Studio.onArt : .black.opacity(0.7), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 150)
                    .transition(.opacity)
            } else if let notice = session.notice {
                Text(notice)
                    .font(.harborLabel).foregroundStyle(.white)
                    .padding(.horizontal, 30).padding(.vertical, 16)
                    .background(Studio.on ? Studio.onArt : .black.opacity(0.7), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 150)
                    .transition((Studio.on ? AnyTransition.offset(y: -16) : .move(edge: .top)).combined(with: .opacity))
            }
        }
        .animation(.player(0.2), value: status)
        .animation(.player(0.2), value: session.notice)
        .animation(.player(0.2), value: session.boostSpeed)
    }
}

/// The error screen: what went wrong and what the viewer can do about it.
private struct PlayerErrorView: View {
    let failure: PlayerFailure
    let session: PlayerSession
    @Environment(\.theme) private var theme
    @FocusState private var first: Bool
    /// The YouTube app did not open: a code to scan instead.
    @State private var youTubeCode: String?

    var body: some View {
        ZStack {
            if Studio.on { studio } else { classic }
        }
        .onAppear {
            // The UIKit surface lets go of focus a moment after this appears, and nothing else asks for it.
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                first = true
            }
        }
    }

    private var studio: some View {
        ZStack {
            theme.canvas.opacity(0.92).ignoresSafeArea()
            VStack(spacing: 0) {
                if let youTubeCode { code(youTubeCode).padding(.bottom, 40) } else {
                    StudioEmpty(symbol: "exclamationmark.triangle", title: failure.title, message: failure.detail)
                        .padding(.bottom, -24)
                }
                buttons
            }
        }
    }

    private var classic: some View {
        ZStack {
            Color.black.opacity(0.82).ignoresSafeArea()
            VStack(spacing: 26) {
                if let youTubeCode { code(youTubeCode) } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 64)).foregroundStyle(theme.danger)
                    Text(failure.title).font(.harborTitle).foregroundStyle(theme.ink).multilineTextAlignment(.center)
                    if let detail = failure.detail {
                        Text(detail).font(.harborBody).foregroundStyle(theme.inkMuted)
                            .multilineTextAlignment(.center).lineLimit(3).frame(maxWidth: 1100)
                    }
                }
                buttons.padding(.top, 14)
            }
            .padding(60)
        }
    }

    private func code(_ link: String) -> some View {
        VStack(spacing: 24) {
            QRCodeView(string: link, size: 320)
            Text("YouTube didn't open on this Apple TV. Scan the code to watch on your phone.")
                .font(.harborBody).foregroundStyle(theme.inkMuted)
        }
    }

    private func openYouTube(_ id: String) {
        let link = "www.youtube.com/watch?v=\(id)"
        guard let url = URL(string: "youtube://\(link)") else { return }
        UIApplication.shared.open(url) { opened in
            Task { @MainActor in if !opened { youTubeCode = "https://\(link)" } }
        }
    }

    private var buttons: some View {
        HStack(spacing: 28) {
            if let id = failure.youtubeID, youTubeCode == nil {
                Button("Open in YouTube") { openYouTube(id) }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .focused($first)
            }
            if failure.canTryAnotherStream {
                Button("Try another stream") { session.tryAnotherStream() }
                    .buttonStyle(HarborButtonStyle(failure.youtubeID == nil ? .primary : .secondary))
                    .modifier(FocusWhen(focus: $first, active: failure.youtubeID == nil))
            }
            Button("Retry") { session.retry() }
                .buttonStyle(HarborButtonStyle(failure.canTryAnotherStream || failure.youtubeID != nil ? .secondary : .primary))
                .modifier(FocusWhen(focus: $first, active: !failure.canTryAnotherStream && failure.youtubeID == nil))
            Button("Close") { session.close() }
                .buttonStyle(HarborButtonStyle(.secondary))
        }
    }

    private struct FocusWhen: ViewModifier {
        let focus: FocusState<Bool>.Binding
        let active: Bool
        func body(content: Content) -> some View {
            if active { content.focused(focus) } else { content }
        }
    }
}

/// Live playback numbers in the corner (toggled from the Info panel).
struct PlayerStatsHUD: View {
    let session: PlayerSession

    var body: some View {
        let state = session.state
        VStack(alignment: .leading, spacing: 6) {
            ForEach(PlayerStats.lines(session: session, state: state, compact: true), id: \.0) { line in
                HStack(spacing: 14) {
                    Text(line.0).foregroundStyle(.white.opacity(0.6)).frame(width: 150, alignment: .leading)
                    Text(line.1).foregroundStyle(.white)
                }
            }
        }
        .font(.system(size: 20, weight: .medium)).monospacedDigit()
        .padding(22)
        .background(Studio.on ? Studio.onArt : .black.opacity(0.6), in: RoundedRectangle(cornerRadius: Studio.on ? Studio.groupRadius : 18, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.leading, Metrics.gutter).padding(.top, 190)
    }
}

/// The rows of the Info panel and the stats overlay.
@MainActor
enum PlayerStats {
    static func lines(session: PlayerSession, state: PlayerEngineState, compact: Bool) -> [(String, String)] {
        var lines: [(String, String)] = []
        if !compact, let source = session.request.sourceLabel, !source.isEmpty { lines.append(("Source", source)) }
        if let video = state.video {
            lines.append(("Resolution", "\(video.width)×\(video.height)" + (state.fps > 0 ? String(format: " · %.3g fps", state.fps) : "")))
            let output = video.isHDR ? (session.hdrOutputActive ? "HDR output" : "tone mapped to SDR") : nil
            lines.append(("Picture", [video.dynamicRangeLabel, output, video.primaries.isEmpty ? nil : video.primaries].compactMap { $0 }.joined(separator: " · ")))
        }
        if !state.videoCodec.isEmpty {
            let decoder = state.hwdec.isEmpty || state.hwdec == "no" ? "software decoding" : "hardware (\(state.hwdec))"
            lines.append(("Video", "\(shortCodec(state.videoCodec)) · \(decoder)"))
        }
        if state.videoBitrate > 0 { lines.append(("Video bitrate", PlayerTimeFormat.bitrate(state.videoBitrate))) }
        if !state.audioCodec.isEmpty {
            let parts = [PlayerTrackSelection.codecLabel(state.audioCodec), state.audioChannels.isEmpty ? nil : state.audioChannels,
                         state.audioBitrate > 0 ? PlayerTimeFormat.bitrate(state.audioBitrate) : nil]
            lines.append(("Audio", parts.compactMap { $0 }.joined(separator: " · ")))
        }
        lines.append(("Dropped", "\(state.droppedFrames) output · \(state.decoderDroppedFrames) decoder"))
        let speed = state.cacheSpeed > 0 ? " · " + PlayerTimeFormat.bitrate(state.cacheSpeed * 8) : ""
        lines.append(("Cache", String(format: "%.0f s", state.cacheDuration) + speed))
        if session.smartPicture != .off { lines.append(("Smart picture", session.smartPictureLevel == .off ? "Resting" : session.smartPictureLevel.label)) }
        if session.anime4K != .off { lines.append(("Anime4K", session.anime4KStrength == .none ? "Resting" : session.anime4K.label + (session.anime4KStrength == .light ? ", light" : ""))) }
        if !compact { lines.append(("Output", PlayerAudioSession.outputDescription)) }
        return lines
    }

    /// mpv reports "hevc (HEVC (High Efficiency Video Coding))"; the short name is enough.
    private static func shortCodec(_ codec: String) -> String {
        let short = codec.split(separator: " ").first.map(String.init) ?? codec
        return PlayerTrackSelection.codecLabel(short)
    }
}
