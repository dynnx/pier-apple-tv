import Foundation

/// What upstream knows about addon families and which (type, id) pairs an addon answers for.
enum StreamAddonRules {
    enum Family { case aiostreams, aiostatus, mediafusion, torrentio, comet, other }

    private static let aioStatus = StreamRx(#"aiostatus|aio[\s\-]?status|--status--|stremio[\s\-]?status"#)
    private static let aioStreams = StreamRx(#"aiostreams|aio[\s\-]?streams"#)
    private static let slow = StreamRx.i(#"mediafusion|comet|torrentio|knightcrawler|aiostreams|jackettio|torbox"#)
    private static let idOrder = ["kitsu", "mal", "anidb", "anilist", "tt", "tmdb"]
    private static let animeSchemes = ["kitsu", "mal", "anidb", "anilist"]
    private static let standardSchemes = ["tt", "tmdb:", "kitsu:", "mal:", "anidb:", "anilist:", "tvdb:", "simkl:"]

    static func family(_ addon: InstalledAddon) -> Family {
        let haystack = "\(addon.manifest.id) \(addon.manifest.name) \(addon.transportUrl)".lowercased()
        if aioStatus.test(haystack) { return .aiostatus }
        if aioStreams.test(haystack) { return .aiostreams }
        if haystack.contains("mediafusion") { return .mediafusion }
        if haystack.contains("comet") { return .comet }
        if haystack.contains("torrentio") { return .torrentio }
        return .other
    }

    static func declaresStream(_ addon: InstalledAddon) -> Bool {
        addon.manifest.resources?.contains { $0.name == "stream" } ?? false
    }

    /// Addons that can never answer here: status cards, Stremio's loopback Local Files addon, and TorBox's
    /// retired hosted addon (its host no longer resolves).
    static func isSkipped(_ addon: InstalledAddon) -> Bool {
        let id = addon.manifest.id.lowercased()
        let url = addon.transportUrl.lowercased()
        if family(addon) == .aiostatus { return true }
        if id == "org.stremio.local" || url.contains("/local-addon/") { return true }
        return id == "app.torbox.stremio" || url.contains("stremio.torbox.app")
    }

    /// Seconds to wait for one answer: slow aggregators get longer, and the user's ceiling can only extend it.
    static func timeout(_ addon: InstalledAddon, ceiling: TimeInterval) -> TimeInterval {
        let base: TimeInterval
        if family(addon) == .aiostreams { base = 60 }
        else if slow.test(addon.manifest.name) || slow.test(addon.manifest.id) || slow.test(addon.transportUrl) { base = 22 }
        else { base = 8 }
        return max(base, ceiling)
    }

    private static func streamResources(_ addon: InstalledAddon) -> [AddonResource] {
        (addon.manifest.resources ?? []).filter { $0.name == "stream" }
    }

    static func accepts(_ addon: InstalledAddon, type: String, id: String) -> Bool {
        let manifest = addon.manifest
        let resources = streamResources(addon)
        guard !resources.isEmpty else { return false }
        let detailed = resources.filter { $0.types != nil || $0.idPrefixes != nil }
        if !detailed.isEmpty {
            return detailed.contains { r in
                (r.types ?? []).contains(type) && ((r.idPrefixes ?? []).isEmpty || r.idPrefixes!.contains { id.hasPrefix($0) })
            }
        }
        guard (manifest.types ?? []).contains(type) else { return false }
        if let prefixes = manifest.idPrefixes, !prefixes.isEmpty { return prefixes.contains { id.hasPrefix($0) } }
        return true
    }

    /// Types under which the addon serves streams for an id, whatever type was asked.
    static func typesAccepting(_ addon: InstalledAddon, id: String) -> [String] {
        let manifest = addon.manifest
        let detailed = streamResources(addon).filter { $0.types != nil || $0.idPrefixes != nil }
        if !detailed.isEmpty {
            var out: [String] = []
            for r in detailed where (r.idPrefixes ?? []).isEmpty || r.idPrefixes!.contains(where: { id.hasPrefix($0) }) {
                for type in r.types ?? [] where !out.contains(type) { out.append(type) }
            }
            return out
        }
        guard declaresStream(addon) else { return [] }
        if let prefixes = manifest.idPrefixes, !prefixes.isEmpty, !prefixes.contains(where: { id.hasPrefix($0) }) { return [] }
        return manifest.types ?? []
    }

    private static func idRank(_ id: String) -> Int { idOrder.firstIndex { id.hasPrefix($0) } ?? 999 }
    static func isAnimeID(_ id: String) -> Bool { animeSchemes.contains { id.hasPrefix($0) } }
    static func hasStandardScheme(_ id: String) -> Bool { standardSchemes.contains { id.hasPrefix($0) } }

    struct Plan {
        var type: String
        var id: String
        /// Other declared types to try when the first comes back empty (non-standard id schemes).
        var alternateTypes: [String]
        /// Other ids to try when the first comes back empty (an addon that indexes only IMDb or only TMDB).
        var fallbackIDs: [String]
    }

    /// Which request to send an addon for this title, or nil when it serves none of the ids.
    static func plan(_ addon: InstalledAddon, type: String, ids: [String]) -> Plan? {
        let sorted = ids.enumerated().sorted { a, b in
            let ra = idRank(a.element), rb = idRank(b.element)
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
        let accepted = sorted.filter { accepts(addon, type: type, id: $0) }
        if let id = accepted.first {
            let alternates = hasStandardScheme(id) ? [] : typesAccepting(addon, id: id).filter { $0 != type }
            let fallbacks = ids.contains(where: isAnimeID) ? [] : accepted.dropFirst().map { $0 }
            return Plan(type: type, id: id, alternateTypes: alternates, fallbackIDs: fallbacks)
        }
        for id in sorted {
            let types = typesAccepting(addon, id: id)
            if let first = types.first { return Plan(type: first, id: id, alternateTypes: Array(types.dropFirst()), fallbackIDs: []) }
        }
        return nil
    }
}

/// Collects stream offers from every installed stream addon in parallel and ranks them as they arrive.
struct StreamCollector: Sendable {
    static let shared = StreamCollector()

    // Upstream sends a desktop browser agent: several addon hosts sit behind bot filters that reject app agents.
    private static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
    private static let hashInURL = StreamRx(#"(?:^|[/=])([a-fA-F0-9]{40})(?:/(\d+))?(?=[/?#]|$)"#)
    private static let dhtSource = StreamRx.i(#"^dht:([a-fA-F0-9]{40})$"#)

    private enum Event: Sendable {
        case addon(index: Int, offers: [StreamOffer], failure: StreamAddonFailure?)
        case cache(service: DebridService, checked: [String], cached: Set<String>)
        case names([String])
    }

    /// Every name Kitsu knows an anime film by. Releases use the romaji name as often as the English one, and
    /// the strict filter would hide whichever the page is not titled with.
    private static func filmNames(_ context: StreamRequestContext) async -> [String] {
        guard let id = context.item.kitsuID else { return [] }
        return await withTaskGroup(of: [String].self) { group in
            group.addTask {
                guard let anime = await KitsuClient.anime(id) else { return [] }
                return StreamTrust.comparableTitles([anime.title] + anime.altTitles)
            }
            group.addTask { try? await Task.sleep(nanoseconds: 6_000_000_000); return [] }
            let first = await group.next() ?? []
            group.cancelAll()
            return first
        }
    }

    /// Queries every addon that provides "stream" for the title and yields the re-ranked collection each time
    /// one answers. The last value has `isComplete == true`. Cancelling the consuming task cancels the requests.
    func streams(for item: MediaItem, episode: Episode?, addons: [InstalledAddon]) -> AsyncStream<StreamCollection> {
        streams(context: StreamRequestContext(item: item, episode: episode, addons: addons), addons: addons)
    }

    /// The same with a prepared context, for callers that need to override preferences or pass a previous episode's release group.
    func streams(context: StreamRequestContext, addons: [InstalledAddon]) -> AsyncStream<StreamCollection> {
        AsyncStream(bufferingPolicy: .bufferingNewest(4)) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                await Self.run(context: context, addons: addons) { _ = continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Waits for every addon and returns the final collection.
    func collect(for item: MediaItem, episode: Episode?, addons: [InstalledAddon]) async -> StreamCollection {
        var last = StreamCollection(isComplete: true)
        for await collection in streams(for: item, episode: episode, addons: addons) { last = collection }
        return last
    }

    private static func run(context: StreamRequestContext, addons: [InstalledAddon], emit: @Sendable (StreamCollection) -> Void) async {
        let preferences = context.preferences
        let positions = Dictionary(preferences.priority.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let streamAddons = addons.filter { StreamAddonRules.declaresStream($0) && !StreamAddonRules.isSkipped($0) }

        var jobs: [(addon: InstalledAddon, ref: StreamAddonRef, plan: StreamAddonRules.Plan)] = []
        for (index, addon) in streamAddons.enumerated() {
            guard let plan = StreamAddonRules.plan(addon, type: context.requestType, ids: context.streamIDs) else { continue }
            let priority = context.priorityActive ? positions[StreamPriorityEntry.key(for: addon)] ?? positions.count + index : index
            let ref = StreamAddonRef(id: addon.manifest.id, name: addon.manifest.name, transportUrl: addon.transportUrl,
                                     logo: addon.manifest.logo, priority: priority,
                                     ranksOwnResults: StreamAddonRules.family(addon) == .aiostreams)
            jobs.append((addon, ref, plan))
        }

        // Extensions made for other apps answer beside the add-ons, after them in the order.
        let foreign = ForeignStreams.jobs(context, after: streamAddons.count + positions.count)
        let refs = jobs.map(\.ref) + foreign.map(\.ref)

        var statuses = refs.map { StreamAddonStatus(id: $0.transportUrl, name: $0.name, logo: $0.logo, state: .loading) }
        var candidates: [StreamCandidate] = []
        var seenKeys: [String: Int] = [:]
        let debrids = preferences.debridClients
        var requestedHashes: [DebridService: Set<String>] = [:]
        var cachedHashes: [DebridService: Set<String>] = [:]
        var pending = refs.count
        var context = context

        func snapshot(complete: Bool) -> StreamCollection {
            var ready = candidates
            for index in ready.indices {
                guard let hash = ready[index].offer.infoHash?.lowercased() else { continue }
                for (service, hashes) in cachedHashes where hashes.contains(hash) {
                    ready[index].facts.cached[service] = true
                    ready[index].facts.cacheVerified.insert(service)
                }
            }
            var collection = StreamPipeline.run(ready, context: context)
            collection.addons = statuses
            collection.isComplete = complete
            return collection
        }

        emit(snapshot(complete: refs.isEmpty))
        guard !refs.isEmpty else { return }

        await withTaskGroup(of: Event.self) { group in
            for (index, job) in jobs.enumerated() {
                let limit = StreamAddonRules.timeout(job.addon, ceiling: preferences.addonTimeout)
                group.addTask {
                    let result = await fetch(job.addon, plan: job.plan, timeout: limit)
                    return .addon(index: index, offers: result.offers, failure: result.failure)
                }
            }
            if !foreign.isEmpty {
                let asked = context, first = jobs.count
                let about = Task { await ForeignStreams.request(asked) }
                for (index, job) in foreign.enumerated() {
                    let limit = max(ForeignPlugin.streamLimit, preferences.addonTimeout)
                    group.addTask {
                        let result = await ForeignStreams.ask(job, about, context: asked, limit: limit)
                        return .addon(index: first + index, offers: result.offers, failure: result.failure)
                    }
                }
            }

            if context.isAnime, context.trust.kind == .movie, context.trust.strict, !context.trust.disabled, context.item.kitsuID != nil {
                pending += 1
                let request = context
                group.addTask { .names(await filmNames(request)) }
            } else if !context.isAnime, context.trust.strict, !context.trust.disabled {
                pending += 1
                let item = context.item
                group.addTask { .names(await StreamOtherNames.names(for: item)) }
            }

            for await event in group {
                if Task.isCancelled { group.cancelAll(); return }
                switch event {
                case .addon(let index, let answered, let failure):
                    pending -= 1
                    let offers = StreamOffer.withoutSoundOnly(answered, ids: context.streamIDs)
                    let ref = refs[index]
                    var added = 0
                    for (position, offer) in offers.enumerated() {
                        let key = identity(offer, addon: ref, position: position)
                        if let existing = seenKeys[key] {
                            // The same playback endpoint twice: keep the first row, merge its trackers.
                            if let extra = offer.sources, !extra.isEmpty {
                                var merged = candidates[existing].offer.sources ?? []
                                for source in extra where !merged.contains(source) { merged.append(source) }
                                candidates[existing].offer.sources = merged
                            }
                            continue
                        }
                        seenKeys[key] = candidates.count
                        // The text of a YouTube row says how to open it, not what it holds.
                        let facts = offer.youtubeVideo == nil ? StreamParser.parse(offer, addonName: ref.name, anime: context.isAnime)
                            : ParsedStreamFacts()
                        candidates.append(StreamCandidate(offer: offer, facts: facts, addon: ref, returnIndex: position, key: key))
                        added += 1
                    }
                    statuses[index].state = failure.map { .failed($0) } ?? (offers.isEmpty ? .empty : .ok(count: added))

                    // Ask each debrid service about hashes it has not been asked about yet.
                    let hashes = Set(offers.compactMap(\.infoHash))
                    for client in debrids where client.service.supportsCacheCheck {
                        let fresh = hashes.subtracting(requestedHashes[client.service] ?? [])
                        guard !fresh.isEmpty else { continue }
                        requestedHashes[client.service, default: []].formUnion(fresh)
                        pending += 1
                        group.addTask {
                            let list = Array(fresh)
                            let cached = (try? await client.cacheCheck(list)) ?? []
                            return .cache(service: client.service, checked: list, cached: cached)
                        }
                    }
                case .cache(let service, _, let cached):
                    pending -= 1
                    cachedHashes[service, default: []].formUnion(cached)
                    // Nothing new to show unless something turned out cached or this was the last answer.
                    if cached.isEmpty && pending > 0 { continue }
                case .names(let names):
                    pending -= 1
                    // Nothing new to check against: the list stays as it is.
                    if names.isEmpty && pending > 0 { continue }
                    context.trust.expectedTitles = names
                }
                emit(snapshot(complete: pending == 0))
            }
        }
    }

    /// Two rows are the same stream only when the same addon installation offers the same playback endpoint.
    private static func identity(_ offer: StreamOffer, addon: StreamAddonRef, position: Int) -> String {
        let owner = "\(addon.transportUrl)|\(addon.id)|"
        if let url = offer.url {
            let headers = offer.requestHeaders.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
            return owner + "url|\(url)|\(headers)"
        }
        if let hash = offer.infoHash { return owner + "hash|\(hash.lowercased())|\(offer.fileIdx.map(String.init) ?? "")" }
        if let yt = offer.ytId { return owner + "youtube:\(yt)" }
        if let external = offer.externalUrl { return owner + "external:\(external)" }
        return owner + "row|\(position)"
    }

    // MARK: One addon

    private struct AddonAnswer: Sendable {
        var offers: [StreamOffer] = []
        var failure: StreamAddonFailure?
        /// False when the addon answered with nothing to pick: no rows, or only statistics.
        var hasSource = false
    }

    private static func fetch(_ addon: InstalledAddon, plan: StreamAddonRules.Plan, timeout: TimeInterval) async -> AddonAnswer {
        let primary = await query(addon, type: plan.type, id: plan.id, timeout: timeout)
        // An addon that answers one id with an error may still know another. One that never answered would only time out again.
        if primary.hasSource || (primary.failure != nil && primary.failure != .http) { return primary }
        for type in plan.alternateTypes {
            if Task.isCancelled { break }
            let answer = await query(addon, type: type, id: plan.id, timeout: timeout)
            if answer.hasSource { return answer }
        }
        for id in plan.fallbackIDs {
            if Task.isCancelled { break }
            let answer = await query(addon, type: plan.type, id: id, timeout: timeout)
            if answer.hasSource { return answer }
        }
        return primary
    }

    /// GET {base}/stream/{type}/{id}.json, with the id percent-encoded as one path segment.
    static func streamURL(base: String, type: String, id: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.!~*'()")
        guard let encodedType = type.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedID = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var trimmed = base
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return URL(string: "\(trimmed)/stream/\(encodedType)/\(encodedID).json")
    }

    private static func query(_ addon: InstalledAddon, type: String, id: String, timeout: TimeInterval) async -> AddonAnswer {
        guard let url = streamURL(base: addon.baseURL, type: type, id: id) else { return AddonAnswer(failure: .unreachable) }
        let request = Task { () -> AddonAnswer in
            do {
                let data = try await HTTP.data(url, headers: ["Accept": "application/json, text/plain, */*", "User-Agent": userAgent],
                                               timeout: timeout)
                guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return AddonAnswer(failure: .http) }
                let rows = json["streams"]?.array ?? []
                let kept = rows.filter { !AddonErrorCard.isStream($0) }
                let hasSource = kept.contains(where: AddonErrorCard.isSource)
                if kept.count < rows.count, !hasSource { return AddonAnswer(failure: .http) }
                return AddonAnswer(offers: kept.compactMap { StreamOffer(json: $0) }.map(recoverInfoHash), hasSource: hasSource)
            } catch let failure as HTTP.Failure {
                if case .status = failure { return AddonAnswer(failure: .http) }
                return AddonAnswer(failure: .unreachable)
            } catch let error as URLError where error.code == .timedOut {
                return AddonAnswer(failure: .timeout)
            } catch {
                return AddonAnswer(failure: .unreachable)
            }
        }
        // The request timeout only covers idle time; a slow trickle must not outlive the addon's budget.
        let deadline = Task {
            guard (try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))) != nil else { return }
            request.cancel()
        }
        let answer = await withTaskCancellationHandler {
            await request.value
        } onCancel: {
            request.cancel()
        }
        let timedOut = !deadline.isCancelled && request.isCancelled && !Task.isCancelled
        deadline.cancel()
        if timedOut, answer.failure != nil { return AddonAnswer(failure: .timeout) }
        return answer
    }

    /// Debrid addons hand out "download" links for uncached torrents; the hash inside them lets a debrid
    /// service (or the cache check) take over.
    private static func recoverInfoHash(_ offer: StreamOffer) -> StreamOffer {
        guard offer.infoHash == nil, StreamMarkers.hasUncachedMarker(offer) else { return offer }
        var out = offer
        if let url = offer.url, let m = hashInURL.first(url), let hash = m[1] {
            out.infoHash = hash.lowercased()
            if out.fileIdx == nil { out.fileIdx = m[2].flatMap { Int($0) } }
        } else if let hash = offer.sources?.compactMap({ dhtSource.first($0)?[1] }).first {
            out.infoHash = hash.lowercased()
        }
        return out
    }
}
