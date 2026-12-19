import Foundation

/// Everything the pipeline needs to know about what is being played.
struct StreamRequestContext: Sendable {
    var item: MediaItem
    var episode: Episode?
    /// Ids the title is known by, most specific first ("kitsu:1:5", "tt123:1:5").
    var streamIDs: [String]
    /// Stremio type sent to addons.
    var requestType: String
    var isAnime = false
    /// Episode numbers an anime release may carry for this episode (absolute and in-season).
    var animeEpisodeNumbers: Set<Int> = []
    var trust: StreamTrustOptions
    var score: StreamScoreOptions
    var preferences: StreamPreferences
    /// The user set an addon priority list, which outranks score.
    var priorityActive = false

    /// Builds the context upstream builds in `buildEpisodePipelineInput`.
    /// - Parameter preferredReleaseGroup: normalised group of the stream the previous episode played, if known.
    init(item: MediaItem, episode: Episode?, addons: [InstalledAddon] = [],
         preferences: StreamPreferences = .current(), preferredReleaseGroup: String? = nil, now: Date = Date()) {
        self.item = item
        self.episode = episode
        self.preferences = preferences
        streamIDs = StreamRequestContext.candidateIDs(item: item, episode: episode)
        requestType = episode != nil ? "series" : item.type.stremioType
        isAnime = streamIDs.contains { $0.hasPrefix("kitsu:") || $0.hasPrefix("mal:") }
        if isAnime, let episode {
            let absolute = streamIDs.compactMap(StreamRequestContext.animeAbsoluteEpisode).first
            animeEpisodeNumbers = Set([absolute, episode.number].compactMap { $0 }.filter { $0 >= 1 })
        }

        let series = episode != nil || item.type.isEpisodic
        let year = item.year ?? item.releaseInfo.flatMap { Int($0.prefix(4)) }
        let strict = preferences.filterLevel == .strict
        // Asked for by the video's own id, so every answer is that video, whatever its row is called.
        let byVideoID = streamIDs.contains { YouTubeStreams.videoID(addonID: $0) != nil }
        trust = StreamTrustOptions(
            kind: series ? .series : .movie, expectedTitle: item.title, expectedYear: year,
            expectedSeason: episode?.season, expectedEpisode: episode?.number, releaseDate: item.releaseDate,
            strict: strict, disabled: preferences.filterLevel == .off || byVideoID, isAnime: isAnime, now: now)

        let streamAddons = addons.filter { StreamAddonRules.declaresStream($0) }
        let anyRanked = streamAddons.contains { StreamAddonRules.family($0) == .aiostreams }
        let origin = item.sourceAddon.flatMap { base in addons.first { $0.baseURL == base }?.manifest.id }
        score = StreamScoreOptions(
            activeDebrids: preferences.activeDebrids, preferredLanguages: preferences.preferredLanguages,
            releaseDate: item.releaseDate, isSeries: series, runtimeMinutes: episode?.runtimeMinutes ?? item.runtimeMinutes,
            respectAddonOrder: preferences.sort == .addon || anyRanked, preferredReleaseGroup: preferredReleaseGroup,
            bandwidthMbps: preferences.bandwidthMbps, preferHDR: preferences.preferHDR, preferAddonID: origin, now: now)
        priorityActive = !preferences.priority.isEmpty && streamAddons.count >= 2
    }

    static func animeAbsoluteEpisode(_ id: String) -> Int? {
        let parts = id.split(separator: ":")
        guard parts.count == 3, parts[0] == "kitsu" || parts[0] == "mal", Int(parts[1]) != nil else { return nil }
        return Int(parts[2])
    }

    /// The ids to try with addons. The item's own id comes first; the others let an addon that only indexes
    /// IMDb (or only TMDB, or only Kitsu) answer for a title browsed under another id.
    static func candidateIDs(item: MediaItem, episode: Episode?) -> [String] {
        var ids: [String] = []
        func add(_ id: String?) { if let id, !id.isEmpty, !ids.contains(id) { ids.append(id) } }
        if let episode {
            add(episode.id)
            let suffix = ":\(episode.season):\(episode.number)"
            if !episode.id.hasPrefix("kitsu:") && !episode.id.hasPrefix("mal:") {
                add(item.imdbID.map { $0 + suffix })
                add(item.tmdbID.map { "tmdb:\($0)" + suffix })
            }
        } else {
            add(item.id)
            add(item.imdbID)
            add(item.tmdbID.map { "tmdb:\($0)" })
            add(item.kitsuID.map { "kitsu:\($0)" })
        }
        return ids
    }
}

/// Runs trust, score and rank over parsed candidates and applies the user's stream preferences.
enum StreamPipeline {
    private static let gib = 1_073_741_824.0
    private static let rescuable = StreamRx(#"^(fresh-cinema-fake|new-release-stub)"#)

    static func run(_ candidates: [StreamCandidate], context: StreamRequestContext) -> StreamCollection {
        var collection = StreamCollection()
        var rejected: [(StreamCandidate, String)] = []

        var pool = candidates
        if !context.trust.disabled && context.isAnime && !context.animeEpisodeNumbers.isEmpty {
            let expected = context.animeEpisodeNumbers.min() ?? 0
            pool = candidates.filter { candidate in
                guard !candidate.facts.seasonPack, let episode = candidate.facts.episode,
                      !context.animeEpisodeNumbers.contains(episode) else { return true }
                rejected.append((candidate, "anime-episode-mismatch:\(episode)-vs-\(expected)"))
                return false
            }
        }

        let trusted = StreamTrust.apply(pool, context.trust)
        var keep = trusted.keep
        var trustRejected = trusted.rejected
        let rescued = rescueCorroboratedLeaks(trustRejected, context.trust)
        if !rescued.isEmpty {
            keep += trustRejected.filter { rescued.contains($0.0.key) }.map(\.0)
            trustRejected.removeAll { rescued.contains($0.0.key) }
        }
        rejected = trustRejected + rejected

        let active = context.score.activeDebrids
        // Counted before cinema recordings are left out: when most uploads are recordings, a "web release" is a fake.
        let corpus = StreamScoring.corpusStats(keep, context.score)
        func leaveOut(_ reason: String, _ matches: (ParsedStreamFacts) -> Bool) {
            rejected += keep.filter { matches($0.facts) }.map { ($0, reason) }
            keep.removeAll { matches($0.facts) }
        }
        if context.preferences.hideCinemaRecordings {
            leaveOut("cam-hidden") { $0.source.isTheater || $0.source == .scr }
        }
        func rank(_ candidate: StreamCandidate) -> RankedStream {
            let scored = StreamScoring.score(candidate, context.score, corpus)
            return RankedStream(
                id: candidate.key, offer: candidate.offer, facts: candidate.facts, score: scored.score, reasons: scored.reasons,
                tier: StreamScoring.tier(candidate.facts),
                titleLine: candidate.offer.youtubeVideo == nil ? StreamDisplay.titleLine(candidate.facts)
                    : candidate.offer.name?.nilIfEmpty ?? "YouTube",
                detailLine: StreamDisplay.detailLine(candidate, activeDebrids: active),
                addon: candidate.addon, addonReturnIndex: candidate.returnIndex,
                isCached: StreamMarkers.isCached(candidate.offer, candidate.facts, activeDebrids: active),
                playability: playability(candidate.offer, seeders: candidate.facts.seeders, context.preferences))
        }
        var ranked = keep.map(rank)

        ranked = stableSorted(ranked) { a, b in
            if context.score.respectAddonOrder {
                if a.addon.priority != b.addon.priority { return a.addon.priority < b.addon.priority }
                if a.addonReturnIndex != b.addonReturnIndex { return a.addonReturnIndex < b.addonReturnIndex }
            }
            return a.score > b.score
        }
        ranked = stableSorted(ranked) { a, b in a.isCached && !b.isCached }

        let cachedWatchable = ranked.filter { $0.isCached && !$0.facts.source.isTheater }
        var primary = context.score.respectAddonOrder ? cachedWatchable.first : cachedWatchable.max { $0.score < $1.score }
        primary = primary ?? ranked.first { !$0.facts.source.isTheater } ?? ranked.first

        if context.priorityActive {
            let byPriority = stableSorted(ranked) { $0.addon.priority < $1.addon.priority }
            if byPriority.map(\.id) != ranked.map(\.id) {
                primary = promote(primary, byPriority)
                ranked = byPriority
            }
        }

        var streams = applyPreferences(ranked, context, hidden: &collection.hidden, fellBack: &collection.preferenceFellBack)

        // "Prefer single episodes": a season pack loses the pick to a single episode that is as ready to play.
        if context.preferences.seasonPacks == .preferEpisodes, context.episode != nil, let pick = primary, pick.facts.seasonPack {
            primary = streams.first {
                !$0.facts.seasonPack && $0.playability.isPlayable && !$0.facts.source.isTheater && ($0.isCached || !pick.isCached)
            } ?? primary
        }

        // Play must start something that can actually play on this device.
        var best = primary.flatMap { p in streams.first { $0.id == p.id && $0.playability.isPlayable } }
        best = best ?? streams.first { $0.playability.isPlayable && $0.isCached && !$0.facts.source.isTheater }
            ?? streams.first { $0.playability.isPlayable && !$0.facts.source.isTheater }
            ?? streams.first { $0.playability.isPlayable }
        if let best, let index = streams.firstIndex(where: { $0.id == best.id }) { streams[index].isBestPick = true }

        collection.streams = streams
        collection.best = streams.first { $0.isBestPick }
        for stream in streams where stream.isCached && collection.byTier[stream.tier] == nil { collection.byTier[stream.tier] = stream }
        for stream in streams where collection.byTier[stream.tier] == nil { collection.byTier[stream.tier] = stream }
        collection.rejected = rejected.map {
            StreamRejection(key: $0.0.key, offer: $0.0.offer, facts: $0.0.facts, addonName: $0.0.addon.name, reason: $0.1, stream: rank($0.0))
        }
        return collection
    }

    private static func stableSorted(_ streams: [RankedStream], by precedes: (RankedStream, RankedStream) -> Bool) -> [RankedStream] {
        streams.enumerated().sorted { a, b in
            if precedes(a.element, b.element) { return true }
            if precedes(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// A higher-priority addon's stream replaces the pick only when it is as ready to play as the pick was.
    private static func promote(_ current: RankedStream?, _ all: [RankedStream]) -> RankedStream? {
        guard let current else { return nil }
        for stream in all {
            if stream.addon.priority >= current.addon.priority { return current }
            if stream.facts.source.isTheater { continue }
            if current.isCached && !stream.isCached { continue }
            return stream
        }
        return current
    }

    /// Early web leaks of a film still in cinemas look exactly like fakes, so trust drops them. When several
    /// independent uploads agree on resolution and size, they are real: restore them.
    private static func rescueCorroboratedLeaks(_ rejected: [(StreamCandidate, String)], _ trust: StreamTrustOptions) -> Set<String> {
        guard StreamTrust.isInCinemaWindow(trust.releaseDate, now: trust.now) else { return [] }
        var clusters: [String: [StreamCandidate]] = [:]
        for (candidate, reason) in rejected where rescuable.test(reason) {
            let facts = candidate.facts
            guard facts.resolution == .p1080 || facts.resolution == .uhd, let size = facts.size,
                  Double(size) >= (facts.resolution == .uhd ? 2.5 * gib : gib) else { continue }
            let bucket = (Double(size) / gib * 4).rounded() / 4
            clusters["\(facts.resolution.rawValue)|\(bucket)", default: []].append(candidate)
        }
        var rescued: Set<String> = []
        for group in clusters.values {
            let releaseGroups = Set(group.compactMap { $0.facts.releaseGroupNormalized }.filter { !$0.isEmpty })
            if group.count >= 3 || releaseGroups.count >= 2 { rescued.formUnion(group.map(\.key)) }
        }
        return rescued
    }

    // MARK: Preferences

    private static let videoFile = StreamRx.i(#"\.(?:mkv|mp4|avi|mov|m4v|webm|ts|m3u8|mpd|flv|wmv|m2ts|mpg|mpeg|ogv|3gp)(?:[?#]|$)"#)
    private static let webURL = StreamRx.i(#"^(?:https?:)?//"#)

    /// A non-torrent result with enough evidence that it is a media file and not a watch page.
    static func hasDirectMediaEvidence(_ stream: RankedStream) -> Bool {
        let offer = stream.offer
        let hints = offer.behaviorHints
        let url = (offer.url ?? "").trimmingCharacters(in: .whitespaces)
        if videoFile.test(url) || videoFile.test((hints?.filename ?? "").trimmingCharacters(in: .whitespaces)) { return true }
        if (hints?.videoSize ?? 0) > 0 { return true }
        if hints?.notWebReady == true || !(hints?.proxyHeaders?.request ?? [:]).isEmpty
            || !(hints?.proxyHeaders?.response ?? [:]).isEmpty || !(hints?.headers ?? [:]).isEmpty { return true }
        if !url.isEmpty && url != "#" && !webURL.test(url) { return true }
        return offer.infoHash != nil && !StreamMarkers.isP2P(offer, stream.facts)
    }

    static func matchesLanguages(_ facts: ParsedStreamFacts, _ preferred: [String]) -> Bool {
        if facts.languages.isEmpty || facts.languages.contains("Multi") { return true }
        return facts.languages.contains { language in
            let l = language.lowercased()
            return preferred.contains { l == $0.lowercased() || l.hasPrefix($0.lowercased()) }
        }
    }

    /// Each preference narrows the list only when something survives it; the picker is never emptied by a setting.
    private static func applyPreferences(_ ranked: [RankedStream], _ context: StreamRequestContext, hidden: inout [StreamRejection],
                                         fellBack: inout Bool) -> [RankedStream] {
        let p = context.preferences
        var all = ranked
        var out: [StreamRejection] = []
        func narrow(_ reason: String, _ passes: (RankedStream) -> Bool) -> Bool {
            let matching = all.filter(passes)
            guard !matching.isEmpty else { return false }
            if matching.count != all.count {
                out += all.filter { !passes($0) }.map {
                    StreamRejection(key: $0.id, offer: $0.offer, facts: $0.facts, addonName: $0.addon.name, reason: reason, stream: $0)
                }
                all = matching
            }
            return true
        }
        switch p.mode {
        case .p2p:
            _ = narrow("kind-hidden") { StreamMarkers.isP2P($0.offer, $0.facts) }
        case .addons:
            if all.contains(where: { !StreamMarkers.isP2P($0.offer, $0.facts) && hasDirectMediaEvidence($0) }) {
                _ = narrow("kind-hidden") { !StreamMarkers.isP2P($0.offer, $0.facts) }
            }
        case .both:
            break
        }
        if p.requirePreferredLanguage && !p.preferredLanguages.isEmpty {
            _ = narrow("other-language") { matchesLanguages($0.facts, p.preferredLanguages) }
        }
        if let floor = p.minResolution { _ = narrow("under-quality-floor") { $0.facts.resolution.rank >= floor.rank } }
        if let ceiling = p.maxResolution { _ = narrow("over-quality-cap") { $0.facts.resolution.rank <= ceiling.rank } }
        // A season pack's size is the whole season's, which says nothing about the one episode that plays.
        if let largest = p.maxSize { _ = narrow("over-size-limit") { $0.facts.seasonPack || ($0.facts.size ?? 0) <= largest } }
        if p.cachedOnly { _ = narrow("not-cached", \.isCached) }
        if context.episode != nil {
            switch p.seasonPacks {
            case .allow: break
            case .preferEpisodes: all = singleEpisodesFirst(all, byAddon: context.priorityActive || context.score.respectAddonOrder)
            case .hide: _ = narrow("season-pack-hidden") { !$0.facts.seasonPack }
            }
        }
        if let filter = p.activeFilter, !narrow("custom-filter", { filter.matches($0.facts) }) { fellBack = true }
        hidden = out
        return all
    }

    /// Moves single episodes ahead of season packs without disturbing the rest of the order: only streams that
    /// are equally ready to play (and, when addons are kept apart, from the same addon rank) trade places.
    private static func singleEpisodesFirst(_ streams: [RankedStream], byAddon: Bool) -> [RankedStream] {
        var out: [RankedStream] = []
        out.reserveCapacity(streams.count)
        var run: [RankedStream] = []
        for stream in streams {
            if let last = run.last, last.isCached != stream.isCached || (byAddon && last.addon.priority != stream.addon.priority) {
                out.append(contentsOf: run.filter { !$0.facts.seasonPack })
                out.append(contentsOf: run.filter { $0.facts.seasonPack })
                run.removeAll()
            }
            run.append(stream)
        }
        out.append(contentsOf: run.filter { !$0.facts.seasonPack })
        out.append(contentsOf: run.filter { $0.facts.seasonPack })
        return out
    }

    // MARK: Playability on Apple TV

    /// Why a torrent has no way to play.
    static func torrentReason(_ p: StreamPreferences) -> String {
        p.torrentsDisabled ? "Torrents are turned off in settings"
            : "Torrents need a debrid service, or Play torrents on this Apple TV turned on"
    }

    static func playability(_ offer: StreamOffer, seeders: Int?, _ p: StreamPreferences) -> StreamPlayability {
        if let url = offer.url, !url.isEmpty {
            if url == "#" { return .unsupported(reason: "This addon needs to be configured first") }
            let lower = url.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return .playable }
            if offer.infoHash == nil { return .unsupported(reason: "This kind of link can't be opened on Apple TV") }
        }
        if offer.infoHash != nil {
            if !p.activeDebrids.isEmpty { return .playable }
            if p.torrentsDisabled { return .unsupported(reason: "Torrents are turned off in settings") }
            if p.remoteServerURL != nil {
                // Upstream's floor for handing a torrent to the streaming engine.
                if let seeders, seeders < 2 { return .unsupported(reason: "No seeders") }
                return .playable
            }
            if p.canRunTorrents { return seeders == 0 ? .unsupported(reason: "No seeders") : .playable }
            return .unsupported(reason: torrentReason(p))
        }
        if offer.youtubeVideo != nil { return .unsupported(reason: StreamDisplay.youTubeNote) }
        if offer.externalUrl != nil { return .unsupported(reason: "Opens in a web browser, which Apple TV doesn't have") }
        return .unsupported(reason: "No playable source")
    }
}

/// The two text lines a stream row shows.
enum StreamDisplay {
    static let youTubeNote = "Opens in YouTube"

    static func titleLine(_ facts: ParsedStreamFacts) -> String {
        var parts: [String] = []
        if facts.source.isTheater || facts.source == .scr {
            parts.append(facts.source == .cam ? "CAM" : facts.source == .tc ? "Telecine" : facts.source == .scr ? "Screener" : "Telesync")
            if facts.resolution != .sd { parts.append(facts.resolution.rawValue) }
        } else {
            parts.append(facts.resolution.rawValue)
            if let hdr = facts.hdr { parts.append(hdr.displayName) }
            if facts.remux { parts.append("REMUX") } else if facts.source != .other { parts.append(facts.source.rawValue) }
        }
        if let edition = facts.edition { parts.append(editionText(edition)) }
        let audio = [facts.audio.codec == .other ? nil : facts.audio.codec.rawValue, facts.audio.channelLayout].compactMap { $0 }
        if !audio.isEmpty { parts.append(audio.joined(separator: " ")) }
        return parts.joined(separator: " · ")
    }

    static func detailLine(_ candidate: StreamCandidate, activeDebrids: [DebridService]) -> String {
        let facts = candidate.facts
        var parts = [candidate.addon.name]
        if candidate.offer.youtubeVideo != nil { parts.append(youTubeNote) }
        if let size = facts.size { parts.append(StreamFormat.bytes(size)) }
        if facts.videoCodec != .other { parts.append(facts.videoCodec.rawValue) }
        let cachedOn = activeDebrids.filter { facts.cached[$0] == true }
        if !cachedOn.isEmpty {
            parts.append(cachedOn.map(\.cachedTag).joined(separator: " "))
        } else if candidate.offer.infoHash != nil && (candidate.offer.url ?? "").isEmpty {
            if let seeders = facts.seeders { parts.append("\(seeders) seeds") }
            if !activeDebrids.isEmpty { parts.append("Not cached") }
        } else if StreamMarkers.hasUncachedMarker(candidate.offer) {
            parts.append("Not cached")
        }
        let languages = facts.languages.filter { $0 != "Multi" }
        if languages.count > 3 { parts.append("Multi") }
        else if !languages.isEmpty { parts.append(languages.joined(separator: ", ")) }
        else if facts.languages.contains("Multi") { parts.append("Multi") }
        if let group = facts.releaseGroup, !group.isEmpty { parts.append(group) }
        return parts.joined(separator: " · ")
    }

    static func editionText(_ edition: String) -> String {
        let lower = edition.lowercased()
        if lower.contains("director") { return "Director's Cut" }
        if lower.contains("open") && lower.contains("matte") { return "Open Matte" }
        return edition == "IMAX" ? edition : edition.capitalized
    }
}
