import Foundation
import Observation

/// Upstream's timings for starting playback without asking (`use-auto-fire.ts`, `use-bp-stream-play.ts`).
enum PlayAutoRule {
    /// Wait after the first result before trusting an instantly playable top stream.
    static let settle: TimeInterval = 1.5
    /// The same wait for an episode while no cached stream names that exact episode (season packs trickle in later).
    static let settlePack: TimeInterval = 4
    /// A cached, clearly matching top stream only has to hold its place this long.
    static let highConfidenceGrace: TimeInterval = 0.35
    /// Share of addons that must have answered for the quorum rule.
    static let quorumRatio = 0.8
    /// Stop waiting for slow addons this long after the request started.
    static let quorumCap: TimeInterval = 10
    /// Auto-play hands over to the picker when nothing could be started in this time.
    static let giveUp: TimeInterval = 45
    /// A resolve that takes longer than this is abandoned.
    static let resolveTimeout: TimeInterval = 150
}

/// One live stream request: the collection as it grows, plus the clock upstream's settle rule needs.
/// Shared by the picker, auto-play and the player hooks through `PlayStreamCache`.
@MainActor
@Observable
final class PlayStreamFeed {
    let item: MediaItem
    let episode: Episode?
    let preferences: StreamPreferences
    let startedAt = Date()

    private(set) var collection = StreamCollection()
    /// False until the collector's first snapshot arrived (which lists the addons being asked).
    private(set) var isPrimed = false
    private(set) var firstResultAt: Date?
    private(set) var isCancelled = false

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var confident: (id: String, since: Date)?
    @ObservationIgnored private var settled = false

    var key: String { PlayStreamCache.key(item, episode) }
    var isComplete: Bool { isPrimed && collection.isComplete }
    /// No installed addon serves streams for this title.
    var hasNoStreamAddons: Bool { isPrimed && collection.addons.isEmpty }

    init(item: MediaItem, episode: Episode?, preferences: StreamPreferences = .current(), memory: PlaySourceMemory? = nil) {
        self.item = item
        self.episode = episode
        self.preferences = preferences
        let addons = AddonStore.shared.enabledAddons
        let context = StreamRequestContext(item: item, episode: episode, addons: addons, preferences: preferences,
                                           preferredReleaseGroup: memory?.releaseGroup)
        task = Task { [weak self] in
            for await snapshot in StreamCollector.shared.streams(context: context, addons: addons) {
                guard let self, !Task.isCancelled else { return }
                self.receive(snapshot)
            }
        }
    }

    private func receive(_ snapshot: StreamCollection) {
        collection = snapshot
        isPrimed = true
        if firstResultAt == nil, !snapshot.streams.isEmpty { firstResultAt = Date() }
    }

    /// Stops the addon requests. A cancelled feed is never reused.
    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        task?.cancel()
    }

    // MARK: Settle rule

    func episodeMatches(_ stream: RankedStream, exactly: Bool) -> Bool {
        guard let episode else { return true }
        let facts = stream.facts
        guard let first = facts.episode else { return !exactly }
        if let season = facts.season, season != episode.season, !item.isAnimeID { return false }
        return (first...max(first, facts.episodeEnd ?? first)).contains(episode.number)
    }

    func languageMatches(_ stream: RankedStream) -> Bool {
        let wanted = preferences.preferredLanguages
        let offered = stream.facts.languages
        if wanted.isEmpty || offered.isEmpty || offered.contains("Multi") { return true }
        return offered.contains { language in wanted.contains { language.lowercased().hasPrefix($0.lowercased()) } }
    }

    /// Starts without a wait: a direct link, a torrent a debrid service holds, or any torrent when
    /// there is no debrid service and the viewer plays them another way.
    func isInstant(_ stream: RankedStream) -> Bool {
        guard stream.playability.isPlayable else { return false }
        if stream.isCached || !stream.isTorrent { return true }
        return preferences.activeDebrids.isEmpty && preferences.canStreamTorrents
    }

    /// Whether auto-play may try it. Real-Debrid and AllDebrid no longer tell beforehand which torrents they hold, so
    /// there it finds out by asking for the file, and goes on to the next one when it isn't there.
    func mayStart(_ stream: RankedStream) -> Bool {
        isInstant(stream) || (stream.playability.isPlayable
            && preferences.activeDebrids.contains { !$0.supportsCacheCheck && stream.facts.cached[$0] != false })
    }

    /// Whether auto-play may act on `candidates` (best first) now. Call it again as time passes: several of
    /// upstream's conditions are deadlines, not events.
    func isSettled(candidates: [RankedStream], now: Date = Date()) -> Bool {
        if settled || isComplete { return true }
        guard isPrimed else { return false }
        let top = candidates.first
        let languageOK = top.map(languageMatches) ?? preferences.preferredLanguages.isEmpty

        if let top, top.isCached, hasCachedMarker(top), languageOK, episodeMatches(top, exactly: episode != nil) {
            if confident?.id != top.id { confident = (top.id, now) }
            if let since = confident?.since, now.timeIntervalSince(since) >= PlayAutoRule.highConfidenceGrace { settled = true }
        } else {
            confident = nil
        }

        if !settled, let firstResultAt {
            let sinceFirst = now.timeIntervalSince(firstResultAt)
            let floorEligible = top.map { isInstant($0) && episodeMatches($0, exactly: false) } ?? false
            let hasCachedExact = candidates.contains { $0.isCached && episodeMatches($0, exactly: true) }
            let baseline = episode != nil && !hasCachedExact ? PlayAutoRule.settlePack : PlayAutoRule.settle
            let addons = collection.addons
            let quorum = !addons.isEmpty && Double(addons.filter(\.isSettled).count) / Double(addons.count) >= PlayAutoRule.quorumRatio
            if floorEligible && languageOK && sinceFirst >= baseline { settled = true }
            if quorum && languageOK && sinceFirst >= PlayAutoRule.settle { settled = true }
        }
        if now.timeIntervalSince(startedAt) >= PlayAutoRule.quorumCap { settled = true }
        return settled
    }

    private func hasCachedMarker(_ stream: RankedStream) -> Bool {
        !stream.isTorrent || stream.facts.cached.values.contains(true) || !stream.facts.cacheVerified.isEmpty
    }

    /// Waits until the settle rule passes for whatever `candidates` returns, or the request completes.
    func waitUntilSettled(timeout: TimeInterval = PlayAutoRule.giveUp,
                          candidates: (StreamCollection) -> [RankedStream]) async -> StreamCollection {
        let deadline = Date().addingTimeInterval(timeout)
        while !isCancelled, !Task.isCancelled, Date() < deadline {
            if isSettled(candidates: candidates(collection)) { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return collection
    }

    func waitUntilComplete(timeout: TimeInterval = 130) async -> StreamCollection {
        let deadline = Date().addingTimeInterval(timeout)
        while !isComplete, !isCancelled, !Task.isCancelled, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return collection
    }
}

/// Recent stream requests and which stream each playing request came from, in memory only.
/// Lets the player's stream switcher and failover reuse what the picker already gathered.
@MainActor
final class PlayStreamCache {
    static let shared = PlayStreamCache()

    private static let feedLimit = 6
    private static let feedLifetime: TimeInterval = 15 * 60
    private static let playingLimit = 24

    private var feeds: [String: PlayStreamFeed] = [:]
    private var feedOrder: [String] = []
    private var playing: [UUID: RankedStream] = [:]
    private var playingOrder: [UUID] = []

    private init() {
        for name in [Notification.Name.harborProfileChanged, .harborSourcesChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.reset() }
            }
        }
    }

    /// The stream id sent to addons: the episode id, or the title id for a movie.
    static func key(_ item: MediaItem, _ episode: Episode?) -> String { episode?.id ?? item.id }

    /// The running or recent request for this title, or a new one.
    /// - Parameter fresh: discard what is cached and ask the addons again.
    func feed(for item: MediaItem, episode: Episode?, fresh: Bool = false, preferences: StreamPreferences? = nil) -> PlayStreamFeed {
        let key = Self.key(item, episode)
        if !fresh, preferences == nil, let hit = feeds[key], !hit.isCancelled,
           Date().timeIntervalSince(hit.startedAt) < Self.feedLifetime {
            return hit
        }
        feeds[key]?.cancel()
        let feed = PlayStreamFeed(item: item, episode: episode, preferences: preferences ?? .current(),
                                  memory: PlaySourceMemory.continuing(item))
        feeds[key] = feed
        feedOrder.removeAll { $0 == key }
        feedOrder.append(key)
        while feedOrder.count > Self.feedLimit {
            let dropped = feedOrder.removeFirst()
            feeds.removeValue(forKey: dropped)?.cancel()
        }
        return feed
    }

    func existingFeed(for item: MediaItem, episode: Episode?) -> PlayStreamFeed? {
        guard let hit = feeds[Self.key(item, episode)], !hit.isCancelled,
              Date().timeIntervalSince(hit.startedAt) < Self.feedLifetime else { return nil }
        return hit
    }

    func notePlaying(_ request: PlaybackRequest, stream: RankedStream) {
        playing[request.id] = stream
        playingOrder.append(request.id)
        while playingOrder.count > Self.playingLimit { playing[playingOrder.removeFirst()] = nil }
    }

    /// The ranked stream a request was resolved from, when it came through `PlayEngine`.
    func stream(for request: PlaybackRequest) -> RankedStream? { playing[request.id] }

    /// Forgets the cached requests without stopping them: a picker on screen keeps receiving its own.
    private func reset() {
        feeds.removeAll()
        feedOrder.removeAll()
    }
}
