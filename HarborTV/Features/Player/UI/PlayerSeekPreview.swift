import CoreGraphics
import Observation
import SwiftUI

extension SettingKey where Value == Bool {
    /// Show a thumbnail of the target position while scrubbing.
    static let playerSeekPreviews = SettingKey("player.seekPreviews", default: true)
}

/// The thumbnail shown while scrubbing, and the generator behind it. One per session
/// (`PlayerSession.seekPreviews`); the generator's mpv handle is created on the first scrub, let go after
/// a quiet spell and destroyed when the session stops.
@Observable
@MainActor
final class PlayerSeekPreviewModel {
    /// The picture for the current scrub target; nil when not scrubbing or none is ready yet.
    private(set) var image: CGImage?

    @ObservationIgnored private var generator: PlayerSeekPreviewGenerator?
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var target: Double?
    @ObservationIgnored private var discarded = false

    /// Thumbnails need a finite, seekable stream with a picture, and the viewer's permission. A live channel
    /// never gets a second connection, and a torrent would have to fetch other pieces than the ones that play.
    private static func allowed(_ session: PlayerSession) -> Bool {
        AppSettings.shared[.playerSeekPreviews] && !session.isLive && !TorrentEngine.shared.serves(session.request) && session.isSeekable && session.state.duration > 30
            && session.state.hasVideo && session.phase == .playing
    }

    /// Call whenever the scrub target changes; nil ends the scrub.
    func update(target: Double?, session: PlayerSession) {
        guard !discarded, let target, Self.allowed(session) else {
            end()
            return
        }
        self.target = target
        let url = session.request.url
        if generator?.url != url {
            generator?.invalidate()
            let made = PlayerSeekPreviewGenerator(url: url, headers: session.request.headers, duration: session.state.duration)
            made.onImage = { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            generator = made
        }
        generator?.request(target)
        refresh()
        idleTask?.cancel()
        idleTask = nil
    }

    private func refresh() {
        guard let target, let generator else { return }
        let next = generator.image(at: target)
        if next !== image { image = next }
    }

    /// The scrub ended: hide the thumbnail and let go of the connection after a quiet spell (the cache stays).
    private func end() {
        guard target != nil || image != nil else { return }
        target = nil
        image = nil
        idleTask?.cancel()
        guard generator != nil else { return }
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            guard !Task.isCancelled, let self, self.target == nil else { return }
            self.generator?.suspend()
        }
    }

    /// The session is stopping: destroy the second mpv handle and drop the cache.
    func discard() {
        discarded = true
        idleTask?.cancel()
        idleTask = nil
        generator?.invalidate()
        generator = nil
        target = nil
        image = nil
    }
}

/// Lay this over `PlayerScrubBar` (top-aligned, same width): it draws the thumbnail above the time bubble
/// and keeps the generator fed with the scrub target.
struct PlayerSeekPreviewOverlay: View {
    let session: PlayerSession
    let scrubTarget: Double?

    private static let width: CGFloat = 400
    /// Clears the time bubble that sits right above the bar.
    private static let lift: CGFloat = 84

    var body: some View {
        let model = session.seekPreviews
        GeometryReader { geometry in
            if let scrubTarget, let image = model.image {
                let aspect = CGFloat(image.width) / CGFloat(max(image.height, 1))
                let height = (Self.width / max(aspect, 0.1)).rounded()
                let fraction = min(1, max(0, scrubTarget / max(1, session.state.duration)))
                let x = min(max(0, geometry.size.width - Self.width), max(0, geometry.size.width * fraction - Self.width / 2))
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: Self.width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay { if !Studio.on { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 2) } }
                    .shadow(color: .black.opacity(0.55), radius: 14, y: 6)
                    .offset(x: x, y: -(height + Self.lift))
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        .allowsHitTesting(false)
        .animation(.player(0.15), value: model.image != nil)
        .onChange(of: scrubTarget, initial: true) { _, target in
            model.update(target: target, session: session)
        }
        .onDisappear { model.update(target: nil, session: session) }
    }
}
