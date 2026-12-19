import Foundation
import Observation

/// Opens and closes the full-screen player. Feature code calls `PlayerPresenter.shared.play(request)`;
/// the app root watches `current` and presents the player over everything.
@Observable
final class PlayerPresenter {
    static let shared = PlayerPresenter()
    private(set) var current: PlaybackRequest?

    func play(_ request: PlaybackRequest) { current = request }
    /// Swap what is playing without closing the player (next episode, another stream, another channel).
    func replace(with request: PlaybackRequest) { current = request }
    func dismiss() { current = nil }
}

/// A stream the player can switch to without leaving playback.
struct StreamChoice: Hashable, Identifiable {
    var id: String
    /// "4K DV · Atmos"
    var title: String
    /// "Torrentio · 58.2 GB · RD+"
    var detail: String
    var isCurrent: Bool = false
    /// Produces the request to play; resolving a debrid link can take a moment.
    var resolve: () async throws -> PlaybackRequest
    /// The same when the viewer picked it, where that may go further than the app does by itself.
    var resolveByHand: (() async throws -> PlaybackRequest)? = nil

    static func == (a: StreamChoice, b: StreamChoice) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A span the player can offer to skip.
struct SkipSegment: Hashable, Codable {
    enum Kind: String, Codable { case intro, outro, recap, preview, sponsor }
    var kind: Kind
    var start: Double
    var end: Double
}

/// The player's seams to the rest of the app. The player calls these and never imports the library, stream or
/// subtitle services directly; the app installs the real implementations at launch (`AppWiring.install()`).
enum PlayerHooks {
    /// Saved position in seconds for this request, or nil to start from the beginning.
    static var resumePosition: (PlaybackRequest) async -> Double? = { _ in nil }
    /// Called every few seconds during playback, on pause, on seek and on exit. `finished` is true once the watched threshold is passed.
    static var reportProgress: (PlaybackRequest, _ position: Double, _ duration: Double, _ finished: Bool) -> Void = { _, _, _, _ in }
    /// Called once when playback of a request actually starts (first frame), for scrobblers.
    static var playbackStarted: (PlaybackRequest) -> Void = { _ in }
    /// Called when the player closes or moves to another request.
    static var playbackStopped: (PlaybackRequest, _ position: Double, _ duration: Double) -> Void = { _, _, _ in }
    /// The ready-to-play request for the episode after this one, or nil when there is none or no stream was found.
    static var nextEpisode: (PlaybackRequest) async -> PlaybackRequest? = { _ in nil }
    /// The ready-to-play request for a specific episode of the same show (episode list inside the player).
    static var requestForEpisode: (PlaybackRequest, Episode) async -> PlaybackRequest? = { _, _ in nil }
    /// Other streams for the same title or episode, ranked best first.
    static var alternativeStreams: (PlaybackRequest) async -> [StreamChoice] = { _ in [] }
    /// Subtitles from subtitle addons and built-in providers for this request (beyond the tracks embedded in the file).
    static var externalSubtitles: (PlaybackRequest) async -> [SubtitleOffer] = { _ in [] }
    /// Intro, outro and recap spans for this request.
    static var skipSegments: (PlaybackRequest, _ duration: Double) async -> [SkipSegment] = { _, _ in [] }
}
