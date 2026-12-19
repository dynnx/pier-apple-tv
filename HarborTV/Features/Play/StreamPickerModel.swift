import Foundation
import Observation

/// What auto-play is about to start.
struct PlayAutoTarget: Hashable {
    enum Source: Hashable {
        case stream(RankedStream)
        case server(MediaServerCopy)
    }
    var source: Source
    var title: String
    var detail: String
}

/// An inline error in the picker, with the stream to try instead.
struct PlayPickerFailure: Hashable {
    var message: String
    /// The setting section that fixes it ("debrid", "addons"), when there is one.
    var settingsSection: String?
    var settingsLabel: String?
    var suggestion: RankedStream?
}

/// One titled group of rows in the picker.
struct PlayPickerGroup: Identifiable {
    var id: String
    var title: String
    var streams: [RankedStream]
}

@MainActor
@Observable
final class StreamPickerModel {
    enum AutoState: Equatable {
        case off
        /// Waiting for the results to settle.
        case searching
        /// A pick is being resolved; playback starts at `startsAt` or when the link is ready, whichever is later.
        case starting(PlayAutoTarget, startsAt: Date)
        /// Every candidate that was tried failed.
        case exhausted(tried: Int)
    }

    let item: MediaItem
    let episode: Episode?
    let episodes: [Episode]
    private let autoPlayOverride: Bool?

    private(set) var feed: PlayStreamFeed?
    private(set) var copies: [MediaServerCopy] = []
    private(set) var copiesLoaded = false

    var cachedOnly = false
    var resolution: StreamResolution?
    var addonURL: String?
    /// Start from the beginning instead of the saved position.
    var startOver = false

    private(set) var resolvingID: String?
    private var caption: String?
    /// People and speed while a torrent opens here, else who is being asked.
    var resolvingCaption: String? { TorrentEngine.shared.openingLine ?? caption }
    /// A torrent that waits for a yes to the address notice.
    var askingAbout: RankedStream?
    private(set) var failure: PlayPickerFailure?
    private(set) var failedIDs: Set<String> = []
    private(set) var auto: AutoState = .off
    /// Ticks while auto-play is active so the countdown redraws.
    private(set) var clock = Date()
    /// Set after auto-play started the player: the picker steps out of the way.
    private(set) var shouldDismiss = false
    /// The trust level the list was widened to from an empty state, if any.
    private(set) var widenedTo: StreamFilterLevel?
    /// Cinema recordings were let in from an empty state.
    private(set) var showsRecordings = false

    @ObservationIgnored private var resolveTask: Task<Void, Never>?
    @ObservationIgnored private var autoTask: Task<Void, Never>?
    @ObservationIgnored private var autoResolve: Task<PlaybackRequest, Error>?
    @ObservationIgnored private var autoAttempts = 0
    @ObservationIgnored private var autoStartedAt = Date()
    @ObservationIgnored private var hasStarted = false

    private static let maxAutoAttempts = 4
    /// How long auto-play waits for the media servers to say whether they hold the title.
    private static let serverLookupBudget: TimeInterval = 3

    init(item: MediaItem, episode: Episode?, episodes: [Episode], autoPlay: Bool? = nil) {
        self.item = item
        self.episode = episode
        self.episodes = episodes
        self.autoPlayOverride = autoPlay
    }

    // MARK: Lifecycle

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        feed = PlayStreamCache.shared.feed(for: item, episode: episode)
        if !episodes.isEmpty { LibraryStore.shared.registerEpisodes(for: item, episodes: episodes) }
        Task {
            copies = await MediaServerStore.shared.versions(for: item, episode: episode)
            copiesLoaded = true
        }
        let intent = PlayIntent.takeAutoPlay(item, episode)
        if autoPlayOverride ?? intent { beginAuto() }
    }

    func stop() {
        resolveTask?.cancel()
        cancelAuto()
        TorrentEngine.shared.releaseSoon()
    }

    /// Asks the addons again, optionally with a looser trust filter (upstream's "Search wider" / "Show everything").
    /// "Show everything" lets cinema recordings in as well.
    func refresh(filterLevel: StreamFilterLevel? = nil, recordings: Bool = false) {
        var preferences: StreamPreferences?
        let recordings = recordings || filterLevel == .off
        if filterLevel != nil || recordings {
            var widened = StreamPreferences.current()
            if let filterLevel { widened.filterLevel = filterLevel }
            if recordings { widened.hideCinemaRecordings = false }
            preferences = widened
        }
        widenedTo = filterLevel
        showsRecordings = recordings
        failure = nil
        failedIDs = []
        feed = PlayStreamCache.shared.feed(for: item, episode: episode, fresh: true, preferences: preferences)
    }

    func toggleSort() {
        AppSettings.shared[.streamSort] = sortMode == .harbor ? .addon : .harbor
        refresh(filterLevel: widenedTo, recordings: showsRecordings)
    }

    // MARK: Derived state

    var collection: StreamCollection { feed?.collection ?? StreamCollection() }
    var isLoading: Bool { !(feed?.isComplete ?? false) }
    var hasNoStreamAddons: Bool { feed?.hasNoStreamAddons ?? false }
    var sortMode: StreamSortMode { feed?.preferences.sort ?? AppSettings.shared[.streamSort] }
    var filterLevel: StreamFilterLevel { feed?.preferences.filterLevel ?? .strict }
    var isAutoActive: Bool { auto != .off }
    var hasFilters: Bool { cachedOnly || resolution != nil || addonURL != nil }

    /// Saved position worth resuming from, in seconds.
    var resumeSeconds: Double? { LibraryStore.shared.resumePosition(for: item, episodeID: episode?.id, minutes: episode?.runtimeMinutes) }

    var episodeLine: String? { episode.map { "\($0.code) — \($0.title)" } }

    private var lastSource: PlaySourceMemory? { PlaySourceMemory.entry(for: item) }

    func wasPlayedLast(_ stream: RankedStream) -> Bool { lastSource?.matches(stream) ?? false }

    func passesFilters(_ stream: RankedStream) -> Bool {
        if cachedOnly && !stream.isCached { return false }
        if let resolution, stream.facts.resolution != resolution { return false }
        if let addonURL, stream.addon.transportUrl != addonURL { return false }
        return true
    }

    var visibleStreams: [RankedStream] { collection.streams.filter(passesFilters) }

    /// The best pick on top, then upstream's quality tiers, best first.
    var groups: [PlayPickerGroup] {
        let visible = visibleStreams
        var out: [PlayPickerGroup] = []
        let best = collection.best.flatMap { best in visible.first { $0.id == best.id } }
        if let best { out.append(PlayPickerGroup(id: "best", title: "Best pick", streams: [best])) }
        for tier in StreamTier.allCases {
            let rows = visible.filter { $0.tier == tier && $0.id != best?.id }
            if !rows.isEmpty { out.append(PlayPickerGroup(id: tier.rawValue, title: tier.label, streams: rows)) }
        }
        return out
    }

    /// The row focus should land on when the list first appears.
    var firstFocusID: String? {
        if let copy = copies.first { return Self.rowID(copy) }
        return groups.first?.streams.first?.id
    }

    var cachedCount: Int { collection.streams.filter(\.isCached).count }

    var resolutionOptions: [(resolution: StreamResolution, count: Int)] {
        let pool = collection.streams.filter { (!cachedOnly || $0.isCached) && (addonURL == nil || $0.addon.transportUrl == addonURL) }
        return StreamResolution.allCases.compactMap { value in
            let count = pool.filter { $0.facts.resolution == value }.count
            return count > 0 ? (value, count) : nil
        }
    }

    var addonOptions: [(status: StreamAddonStatus, count: Int)] {
        collection.addons.compactMap { status in
            let count = collection.streams.filter { $0.addon.transportUrl == status.id }.count
            return count > 0 ? (status, count) : nil
        }
    }

    /// "12 of 40 sources · 2 addons loading"
    var summaryLine: String {
        let total = collection.streams.count
        let shown = visibleStreams.count
        let pending = collection.addons.filter { !$0.isSettled }.count
        var parts: [String] = []
        if total == 0 { parts.append(isLoading ? "Searching" : "No sources") }
        else if shown != total { parts.append("\(shown) of \(total) sources") }
        else { parts.append(total == 1 ? "1 source" : "\(total) sources") }
        if pending > 0 { parts.append(pending == 1 ? "1 addon loading" : "\(pending) addons loading") }
        let hidden = collection.rejected.count + collection.hiddenByPreferences
        if hidden > 0 { parts.append("\(hidden) hidden") }
        return parts.joined(separator: " · ")
    }

    /// Streams came back but none can play on this device.
    var onlyUnsupported: Bool {
        !collection.streams.isEmpty && collection.best == nil && !collection.streams.contains { $0.playability.isPlayable || $0.offer.youtubeVideo != nil } && copies.isEmpty
    }

    /// The fix for an unplayable stream, when a setting solves it.
    static func remedy(for reason: String) -> (section: String, label: String)? {
        let text = reason.lowercased()
        if text.contains("debrid") { return ("debrid", "Set up a debrid service") }
        if text.contains("turned off in settings") { return ("streams", "Open stream settings") }
        if text.contains("configured") { return ("addons", "Open addons") }
        return nil
    }

    static func rowID(_ copy: MediaServerCopy) -> String { "server:\(copy.id)" }

    func clearFilters() {
        cachedOnly = false
        resolution = nil
        addonURL = nil
    }

    func dismissFailure() { failure = nil }

    // MARK: Manual pick

    private var startAt: Double? { startOver ? 0 : nil }

    func select(_ stream: RankedStream) {
        cancelAuto()
        guard stream.playability.isPlayable else {
            let reason = stream.playability.reason ?? "This source can't play on Apple TV"
            let remedy = Self.remedy(for: reason)
            failure = PlayPickerFailure(message: reason, settingsSection: remedy?.section, settingsLabel: remedy?.label,
                                        suggestion: nextBest(after: stream.id))
            return
        }
        resolveTask?.cancel()
        failure = nil
        resolvingID = stream.id
        caption = PlayEngine.resolvingCaption(for: stream, preferences: feed?.preferences ?? .current())
        resolveTask = Task {
            do {
                let request = try await PlayEngine.resolve(stream, item: item, episode: episode, episodes: episodes, startAt: startAt, byHand: true)
                guard !Task.isCancelled else { return }
                resolvingID = nil
                PlayerPresenter.shared.play(request)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                resolvingID = nil
                fail(stream, error)
            }
        }
    }

    func select(_ copy: MediaServerCopy) {
        cancelAuto()
        resolveTask?.cancel()
        failure = nil
        resolvingID = Self.rowID(copy)
        caption = "Asking \(copy.connection.name)…"
        resolveTask = Task {
            do {
                let request = try await PlayEngine.resolve(copy, item: item, episode: episode, episodes: episodes, startAt: startAt)
                guard !Task.isCancelled else { return }
                resolvingID = nil
                PlayerPresenter.shared.play(request)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                resolvingID = nil
                failedIDs.insert(Self.rowID(copy))
                failure = PlayPickerFailure(message: "\(copy.connection.name): \(error.localizedDescription)", suggestion: nextBest(after: nil))
            }
        }
    }

    func cancelResolve() {
        resolveTask?.cancel()
        resolvingID = nil
    }

    /// The viewer read the notice and wants to play.
    func agreeToTorrents(_ stream: RankedStream) {
        AppSettings.shared[.torrentNoticeShown] = true
        select(stream)
    }

    private func fail(_ stream: RankedStream, _ error: Error) {
        if case StreamResolveError.torrentNotice = error { askingAbout = stream; return }
        failedIDs.insert(stream.id)
        var failure = PlayPickerFailure(message: error.localizedDescription, suggestion: nextBest(after: stream.id))
        if case StreamResolveError.unsupported(let reason) = error, let remedy = Self.remedy(for: reason) {
            failure.settingsSection = remedy.section
            failure.settingsLabel = remedy.label
        }
        if case StreamResolveError.addonNotConfigured = error {
            failure.settingsSection = "addons"
            failure.settingsLabel = "Open addons"
        }
        self.failure = failure
    }

    /// The next stream worth trying after a failure: instant ones first, never one that already failed.
    private func nextBest(after id: String?) -> RankedStream? {
        var excluded = failedIDs
        if let id { excluded.insert(id) }
        guard let feed else { return nil }
        return candidates(excluding: excluded).first(where: feed.isInstant) ?? candidates(excluding: excluded).first
    }

    private func candidates(excluding failed: Set<String>) -> [RankedStream] {
        PlayEngine.autoCandidates(in: collection, memory: PlaySourceMemory.continuing(item), excluding: failed)
    }

    // MARK: Auto-play

    private func beginAuto() {
        auto = .searching
        autoAttempts = 0
        autoStartedAt = Date()
        clock = Date()
        autoTask?.cancel()
        autoTask = Task {
            while !Task.isCancelled, isAutoActive {
                await autoStep()
                if case .exhausted = auto { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// Stops auto-play and shows the list.
    func cancelAuto() {
        autoResolve?.cancel()
        autoResolve = nil
        autoTask?.cancel()
        autoTask = nil
        if auto != .off { auto = .off }
    }

    /// Skips the rest of the countdown.
    func playNow() {
        if case .starting(let target, _) = auto { auto = .starting(target, startsAt: Date()) }
    }

    var countdownRemaining: Int {
        guard case .starting(_, let startsAt) = auto else { return 0 }
        return max(0, Int(startsAt.timeIntervalSince(clock).rounded(.up)))
    }

    private func autoStep() async {
        clock = Date()
        switch auto {
        case .off, .exhausted:
            return
        case .searching:
            guard let feed else { return }
            let serversPending = MediaServerStore.shared.hasServers && !copiesLoaded
                && clock.timeIntervalSince(autoStartedAt) < Self.serverLookupBudget
            if serversPending { return }
            if let copy = copies.first(where: { !failedIDs.contains(Self.rowID($0)) }) {
                launch(PlayAutoTarget(source: .server(copy), title: copy.title, detail: copy.detail))
                return
            }
            let pool = candidates(excluding: failedIDs)
            if feed.isSettled(candidates: pool), let pick = pool.first, feed.mayStart(pick) {
                launch(PlayAutoTarget(source: .stream(pick), title: pick.titleLine, detail: pick.detailLine))
            } else if feed.isComplete || clock.timeIntervalSince(autoStartedAt) >= PlayAutoRule.giveUp {
                // Nothing that can start by itself: the viewer chooses.
                cancelAuto()
            }
        case .starting(let target, let startsAt):
            guard clock >= startsAt, let pending = autoResolve else { return }
            switch await pending.result {
            case .success(let request):
                guard case .starting = auto, !Task.isCancelled else { return }
                autoResolve = nil
                auto = .off
                PlayerPresenter.shared.play(request)
                shouldDismiss = true
            case .failure(let error):
                guard case .starting = auto, !Task.isCancelled, !(error is CancellationError) else { return }
                autoResolve = nil
                if case StreamResolveError.torrentNotice = error, case .stream(let stream) = target.source {
                    askingAbout = stream
                    cancelAuto()
                    return
                }
                switch target.source {
                case .stream(let stream): failedIDs.insert(stream.id)
                case .server(let copy): failedIDs.insert(Self.rowID(copy))
                }
                auto = autoAttempts >= Self.maxAutoAttempts ? .exhausted(tried: autoAttempts) : .searching
            }
        }
    }

    /// Starts resolving right away; the countdown only delays the hand-over to the player.
    private func launch(_ target: PlayAutoTarget) {
        autoAttempts += 1
        let wait = autoAttempts == 1 ? Double(max(0, min(10, AppSettings.shared[.playAutoCountdownSec]))) : 0
        let item = item, episode = episode, episodes = episodes, startAt = startAt
        autoResolve = Task {
            switch target.source {
            case .stream(let stream):
                return try await PlayEngine.resolve(stream, item: item, episode: episode, episodes: episodes, startAt: startAt)
            case .server(let copy):
                return try await PlayEngine.resolve(copy, item: item, episode: episode, episodes: episodes, startAt: startAt)
            }
        }
        auto = .starting(target, startsAt: Date().addingTimeInterval(wait))
    }

    /// From the "nothing worked" card back to the list.
    func browseManually() { cancelAuto() }
}
