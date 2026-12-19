import Foundation

enum PlayFailure: LocalizedError {
    case timeout
    var errorDescription: String? { "The source took too long to answer" }
}

/// The steps shared by the picker, auto-play and the player hooks: choosing candidates, resolving a stream into
/// a request, finding episodes.
@MainActor
enum PlayEngine {
    // MARK: Candidates

    /// Streams auto-play may try, in order: the stream that continues what was playing (`bingeGroup`), the
    /// remembered source of this title, the best pick, then every other playable stream with instant ones first.
    static func autoCandidates(in collection: StreamCollection, continuing bingeGroup: String? = nil,
                               memory: PlaySourceMemory? = nil, excluding failed: Set<String> = []) -> [RankedStream] {
        var out: [RankedStream] = []
        var seen = failed
        func push(_ stream: RankedStream?) {
            guard let stream, stream.playability.isPlayable, seen.insert(stream.id).inserted else { return }
            out.append(stream)
        }
        push(matching(bingeGroup: bingeGroup, in: collection))
        push(memory?.pick(in: collection))
        push(collection.autoPick(continuing: bingeGroup))
        let rest = collection.streams.filter { $0.playability.isPlayable && $0.tier != .rough }
        rest.filter(\.isCached).forEach(push)
        rest.filter { !$0.isCached }.forEach(push)
        collection.streams.forEach(push)
        return out
    }

    // MARK: Resolve

    /// Turns a ranked stream into a request and records which stream it came from.
    /// - Parameters:
    ///   - startAt: nil lets the player resume from saved progress; 0 starts over.
    ///   - byHand: the viewer chose this source.
    static func resolve(_ stream: RankedStream, item: MediaItem, episode: Episode?, episodes: [Episode],
                        startAt: Double? = nil, byHand: Bool = false) async throws -> PlaybackRequest {
        var request = try await withThrowingTaskGroup(of: PlaybackRequest.self) { group in
            group.addTask {
                try await StreamResolver.resolveDetailed(stream, item: item, episode: episode, episodes: episodes, byHand: byHand).request
            }
            group.addTask {
                try await Task.sleep(for: .seconds(PlayAutoRule.resolveTimeout))
                throw PlayFailure.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw PlayFailure.timeout }
            return first
        }
        request.startAt = startAt
        PlayStreamCache.shared.notePlaying(request, stream: stream)
        return request
    }

    /// What the picker shows while `resolve` runs.
    static func resolvingCaption(for stream: RankedStream, preferences: StreamPreferences = .current()) -> String {
        guard stream.isTorrent else { return "Opening \(stream.addon.name)…" }
        let services = preferences.activeDebrids
        if let service = services.first(where: { stream.facts.cached[$0] == true }) ?? services.first {
            return "Checking \(service.name)…"
        }
        return preferences.remoteServerURL == nil ? "Looking for people who share it…" : "Asking the streaming server…"
    }

    /// The request for a copy on one of the user's media servers.
    static func resolve(_ copy: MediaServerCopy, item: MediaItem, episode: Episode?, episodes: [Episode],
                        startAt: Double? = nil) async throws -> PlaybackRequest {
        try await MediaServerStore.shared.playbackRequest(for: copy, item: item, episode: episode, episodes: episodes, startAt: startAt)
    }

    /// Collects streams in the background, picks one the way auto-play does and resolves it, moving on to the
    /// next candidate when one fails. Nil when nothing instant could be started.
    /// - Parameters:
    ///   - bingeGroup: the stream that was playing, to stay on the same release line.
    ///   - preferServer: try the user's media servers before addons.
    static func autoRequest(item: MediaItem, episode: Episode?, episodes: [Episode], continuing bingeGroup: String? = nil,
                            preferServer: Bool, startAt: Double? = nil, attempts: Int = 3) async -> PlaybackRequest? {
        if preferServer, MediaServerStore.shared.hasServers,
           let copy = await MediaServerStore.shared.versions(for: item, episode: episode).first,
           let request = try? await resolve(copy, item: item, episode: episode, episodes: episodes, startAt: startAt) {
            return request
        }
        let memory = PlaySourceMemory.continuing(item)
        let feed = PlayStreamCache.shared.feed(for: item, episode: episode)
        var failed: Set<String> = []
        func candidates(_ collection: StreamCollection) -> [RankedStream] {
            autoCandidates(in: collection, continuing: bingeGroup, memory: memory, excluding: failed)
        }
        _ = await feed.waitUntilSettled(candidates: candidates)
        for _ in 0..<max(1, attempts) {
            if Task.isCancelled { return nil }
            var pick = candidates(feed.collection).first
            if pick.map(feed.isInstant) != true, !feed.isComplete {
                pick = candidates(await feed.waitUntilComplete()).first
            }
            guard let pick, feed.mayStart(pick) else { return nil }
            failed.insert(pick.id)
            if let request = try? await resolve(pick, item: item, episode: episode, episodes: episodes, startAt: startAt) {
                return request
            }
        }
        return nil
    }

    // MARK: Episodes

    private static var episodeLists: [String: [Episode]] = [:]
    private static var episodeListOrder: [String] = []

    /// Every episode of a show in play order, from the metadata layer or the installed meta addons.
    static func episodes(for item: MediaItem) async -> [Episode] {
        if let hit = episodeLists[item.id] { return hit }
        var list: [Episode] = []
        if let detail = try? await MetadataService.detail(for: item) {
            list = await MetadataService.allEpisodes(for: detail)
        }
        if list.isEmpty, let meta = await AddonClient.meta(type: item.type.stremioType, id: item.id, requireEpisodes: true) {
            list = meta.episodes
        }
        guard !list.isEmpty else { return [] }
        episodeLists[item.id] = list
        episodeListOrder.append(item.id)
        while episodeListOrder.count > 8 { episodeLists[episodeListOrder.removeFirst()] = nil }
        return list
    }

    /// Upstream `nextEpisodeAfter`: the first regular episode strictly after `current`, crossing seasons.
    /// Nil at the finale and when the next one has not aired yet.
    static func nextEpisode(after current: Episode, in episodes: [Episode]) -> Episode? {
        var best: Episode?
        for candidate in episodes where candidate.season >= 1 {
            let isAfter = candidate.season > current.season || (candidate.season == current.season && candidate.number > current.number)
            guard isAfter else { continue }
            if let chosen = best, (chosen.season, chosen.number) <= (candidate.season, candidate.number) { continue }
            best = candidate
        }
        guard let best, best.isReleased else { return nil }
        return best
    }

    /// The episode Play starts for a show when none was named: the one in Continue Watching, else the first
    /// regular episode that has aired.
    static func startEpisode(for item: MediaItem, in episodes: [Episode]) -> Episode? {
        if let entry = LibraryStore.shared.continueWatching.first(where: { $0.item.id == item.id }),
           let match = episode(for: entry, in: episodes) {
            return match
        }
        let regular = episodes.filter { $0.season >= 1 }
        return regular.first { $0.isReleased } ?? regular.first ?? episodes.first
    }

    static func episode(for entry: ContinueWatchingEntry, in episodes: [Episode]) -> Episode? {
        if let id = entry.episodeID, let match = episodes.first(where: { $0.id == id }) { return match }
        if let season = entry.season, let number = entry.episode {
            return episodes.first { $0.season == season && $0.number == number }
        }
        return nil
    }
}
