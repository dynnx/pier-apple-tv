import Foundation

/// The way to the viewer's manga sources: routes ids to the source that owns them and keeps what they answered for a while.
/// `MangaDirectory` is the catalogue of everything, whichever source has it.
enum MangaCatalog {
    typealias BrowseKind = MangaSuwayomiClient.BrowseKind

    struct Page: Sendable {
        var items: [MangaSummary]
        var hasNext: Bool
    }

    // MARK: Sources

    /// Every source: MangaDex unless it was switched off, the installed extensions, the viewer's own servers, then the free
    /// comics. `Comics.sources` gives those of one side.
    static var sources: [MangaSource] {
        (AppSettings.shared[.mangaUsesMangaDex] ? [.mangaDex] : []) + MangaExtensions.usable.map(\.source) + ForeignAddons.usable(.manga).map(\.mangaSource)
            + servers.map { MangaSource(id: $0.id, name: $0.name, kind: .suwayomi, detail: $0.baseURL) } + OwnServers.withManga.map(\.mangaSource)
            + (AppSettings.shared[.mangaUsesFreeComics] ? [.freeComics] : [])
    }
    static func source(_ id: String) -> MangaSource? { sources.first { $0.id == id } }

    /// Suwayomi servers the viewer added.
    static var servers: [MangaServerConfig] { AppSettings.shared[.mangaServers] }
    static var hasSource: Bool { !sources.isEmpty }
    private static var languages: [String] { AppSettings.shared[.mangaLanguages] }
    private static var adult: Bool { ParentalGate.includeAdult }

    private static let lock = NSLock()
    private static var providers: [MangaServerConfig: MangaSuwayomiProvider] = [:]

    static func provider(_ server: MangaServerConfig) -> MangaSuwayomiProvider {
        lock.withLock {
            if let hit = providers[server] { return hit }
            let made = MangaSuwayomiProvider(server: server)
            providers[server] = made
            return made
        }
    }

    private static var extensionProviders: [String: (version: String, provider: MangaExtensionProvider)] = [:]

    private static func provider(_ e: MangaExtension) -> MangaExtensionProvider {
        let version = e.manifest.version + "|" + e.values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        return lock.withLock {
            if let hit = extensionProviders[e.id], hit.version == version { return hit.provider }
            let made = MangaExtensionProvider(e)
            extensionProviders[e.id] = (version, made)
            return made
        }
    }

    private static var foreignProviders: [String: ForeignMangaProvider] = [:]

    private static func provider(_ a: ForeignAddon) -> ForeignMangaProvider {
        let plugin = ForeignAddons.plugin(a)      // another one after an update or other settings
        return lock.withLock {
            if let hit = foreignProviders[a.id], hit.plugin === plugin { return hit }
            let made = ForeignMangaProvider(a, plugin)
            foreignProviders[a.id] = made
            return made
        }
    }

    /// The source with this id, when it is added and switched on.
    static func provider(id: String) -> (any MangaSourceProvider)? {
        if id == MangaDexProvider.sourceID { return AppSettings.shared[.mangaUsesMangaDex] ? MangaDexProvider.shared : nil }
        if id == FreeComicsProvider.sourceID { return AppSettings.shared[.mangaUsesFreeComics] ? FreeComicsProvider.shared : nil }
        if id.hasPrefix(MangaExtensions.prefix) { return MangaExtensions.usable.first { $0.sourceID == id }.map { provider($0) } }
        if id.hasPrefix(ForeignAddons.mangaPrefix) { return ForeignAddons.usable(.manga).first { $0.mangaSource.id == id }.map { provider($0) } }
        return servers.first { $0.id == id }.map { provider($0) } ?? OwnServers.manga(id)
    }

    /// A source was added, removed, updated or switched.
    static func sourcesChanged() {
        Task {
            await memo.clear()
            await MainActor.run { NotificationCenter.default.post(name: .harborSourcesChanged, object: nil) }
        }
    }

    // MARK: Language

    static func language(for mangaID: String) -> String {
        AppSettings.shared[.mangaTitleLanguages][mangaID] ?? AppSettings.shared[.mangaChapterLanguage]
    }

    /// Lists one title's chapters in another language than the usual one.
    static func setLanguage(_ code: String, for mangaID: String) {
        AppSettings.shared[.mangaTitleLanguages][mangaID] = code == AppSettings.shared[.mangaChapterLanguage] ? nil : code
    }

    /// Strips API suffixes and inline credentials from what the viewer typed. A bare host gets "http://" (LAN servers).
    static func normalize(_ raw: String) -> (base: String, user: String, password: String)? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        if text.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) == nil { text = "http://" + text }
        guard var parts = URLComponents(string: text), let host = parts.host, !host.isEmpty,
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let user = parts.user ?? "", password = parts.password ?? ""
        parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
        var path = parts.path
        var changed = true
        while changed {
            changed = false
            while path.hasSuffix("/") { path.removeLast() }
            for suffix in ["/api/v1", "/api/graphql", "/graphql", "/api"] where path.lowercased().hasSuffix(suffix) {
                path.removeLast(suffix.count)
                changed = true
                break
            }
        }
        parts.path = path
        guard let base = parts.string else { return nil }
        return (base, user.removingPercentEncoding ?? user, password.removingPercentEncoding ?? password)
    }

    /// Checks that `url` is a reachable Suwayomi server, then saves it for the active profile.
    @discardableResult
    static func addServer(url: String, name: String = "", username: String = "", password: String = "") async throws -> MangaServerConfig {
        guard let parsed = normalize(url) else { throw MangaError.server("That does not look like a server address.") }
        let slug = parsed.base.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
        var config = MangaServerConfig(id: String("custom-suwayomi-\(slug)".prefix(72)), name: name.trimmingCharacters(in: .whitespaces),
                                       baseURL: parsed.base, username: username.isEmpty ? parsed.user : username,
                                       password: password.isEmpty ? parsed.password : password)
        if config.name.isEmpty { config.name = config.host }
        let about = try await MangaSuwayomiProvider(server: config).probe()
        if name.trimmingCharacters(in: .whitespaces).isEmpty, servers.contains(where: { $0.name == config.name && $0.id != config.id }) {
            config.name = "\(config.host) (\(about))"
        }
        AppSettings.shared[.mangaServers] = servers.filter { $0.id != config.id } + [config]
        sourcesChanged()
        return config
    }

    static func removeServer(id: String) {
        AppSettings.shared[.mangaServers] = servers.filter { $0.id != id }
        lock.withLock { providers = providers.filter { $0.key.id != id } }
        sourcesChanged()
    }

    /// Servers suggested by Harbor's community catalogue (may be empty).
    static func communityServers() async -> [MangaCommunitySource] {
        let list = (try? await HTTP.json([MangaCommunitySource].self, "https://harborcommunity.site/api/manga-sources/list", ttl: 6 * 3600, timeout: 8)) ?? []
        return list.filter { $0.kind == "suwayomi" && !($0.baseUrl ?? "").isEmpty }.sorted { ($0.order ?? 99) < ($1.order ?? 99) }
    }

    // MARK: Listings

    /// One source's popular titles.
    static func popular(_ source: MangaSource) async throws -> [MangaSummary] {
        guard let provider = provider(id: source.id) else { throw MangaError.sourceGone }
        return try await provider.feed(.popular, languages: languages, adult: adult)
    }

    /// Browse filters of one source; ids are qualified with it so `browse(tag:)` can route them.
    static func tags(_ source: MangaSource) async -> [MangaTag] {
        guard let provider = provider(id: source.id), let tags = try? await provider.tags(languages: languages, adult: adult) else { return [] }
        return tags.map { MangaTag(id: MangaID.qualify(source.id, $0.id), name: $0.name, group: $0.group, supportsLatest: $0.supportsLatest) }
    }

    /// One page (1-based) of a source's popular/latest listing or of a category.
    static func browse(tag: String, kind: BrowseKind = .popular, page: Int, query: String = "") async throws -> Page {
        guard let routed = MangaID.route(tag), let provider = provider(id: routed.server) else { throw MangaError.sourceGone }
        return try await provider.browse(tag: routed.local, kind: kind, page: page, query: query)
    }

    /// Searches one source; `onChunk` receives its hits as they arrive.
    static func search(_ query: String, in source: MangaSource, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        guard let provider = provider(id: source.id) else { throw MangaError.sourceGone }
        try await provider.searchAll(query, languages: languages, adult: adult, onChunk: onChunk)
    }

    // MARK: Title

    private static let memo = MangaMemo()
    private static let memoTTL: TimeInterval = 20 * 60

    static func detail(_ id: String) async throws -> MangaSummary {
        if let hit: MangaSummary = await memo.get("detail|\(id)", ttl: memoTTL) { return hit }
        guard let routed = MangaID.route(id), let provider = provider(id: routed.server) else { throw MangaError.sourceGone }
        guard let detail = try await provider.detail(local: routed.local) else { throw MangaError.notFound }
        await memo.set("detail|\(id)", detail)
        return detail
    }

    /// Chapters oldest first, in the title's language (or limited to the viewer's languages on a Suwayomi server). A
    /// title that was only ever seen in a listing has no chapters on such a server yet, so an empty answer triggers one
    /// online fetch.
    static func chapters(_ id: String, refresh: Bool = false) async throws -> [MangaChapter] {
        let key = "chapters|\(language(for: id))|\(id)"
        if !refresh, let hit: [MangaChapter] = await memo.get(key, ttl: memoTTL) { return hit }
        guard let routed = MangaID.route(id), let provider = provider(id: routed.server) else { throw MangaError.sourceGone }
        guard provider is MangaSuwayomiProvider else {
            let list = try await provider.chapters(local: routed.local, refresh: refresh)
            if !list.isEmpty { await memo.set(key, list) }
            return list
        }
        var list = try await provider.chapters(local: routed.local, refresh: refresh)
        if list.isEmpty, !refresh { list = try await provider.chapters(local: routed.local, refresh: true) }
        let languages = languages
        let filtered = list.filter { MangaLanguage.matches(languages, $0.language) }
        // The filter is meant to hide other translations, never to leave a title the viewer opened without chapters.
        let result = filtered.isEmpty ? list : filtered
        if !result.isEmpty { await memo.set(key, result) }
        return result
    }

    static func pages(chapter id: String) async throws -> [MangaPageRef] {
        if let hit: [MangaPageRef] = await memo.get("pages|\(id)", ttl: 10 * 60) { return hit }
        guard let routed = MangaID.route(id), let provider = provider(id: routed.server) else { throw MangaError.sourceGone }
        let pages = try await provider.pages(localChapter: routed.local)
        if !pages.isEmpty { await memo.set("pages|\(id)", pages) }
        await MainActor.run { MangaOrder.note(pages.map(\.url), from: routed.server) }
        return pages
    }

    static func setInServerLibrary(_ id: String, _ inLibrary: Bool) async {
        guard let routed = MangaID.route(id), let provider = provider(id: routed.server) else { return }
        try? await provider.setInLibrary(local: routed.local, inLibrary)
    }

    static func pushProgress(chapter id: String, page: Int, totalPages: Int, completed: Bool) async {
        guard AppSettings.shared[.mangaSyncProgress], let routed = MangaID.route(id), let provider = provider(id: routed.server) else { return }
        await provider.pushProgress(localChapter: routed.local, page: page, totalPages: totalPages, completed: completed)
    }

    // MARK: Facts

    /// Catalogue metadata (genres, rating, year, authors) for a source title.
    static func catalogueInfo(for title: String) async -> MangaUpdatesClient.Info? {
        let key = "mu|\(MangaText.name(title))"
        if let hit: MangaUpdatesClient.Info = await memo.get(key, ttl: memoTTL) { return hit }
        guard let info = await MangaUpdatesClient.info(forTitle: title), !info.isNovel else { return nil }
        await memo.set(key, info)
        return info
    }
}

/// A small in-memory cache with a time-to-live.
actor MangaMemo {
    private var entries: [String: (at: Date, value: Any)] = [:]

    func get<T>(_ key: String, ttl: TimeInterval) -> T? {
        guard let hit = entries[key], Date().timeIntervalSince(hit.at) < ttl else { return nil }
        return hit.value as? T
    }

    func set(_ key: String, _ value: Any) {
        if entries.count > 400 { entries = entries.filter { Date().timeIntervalSince($0.value.at) < 600 } }
        entries[key] = (Date(), value)
    }

    func clear() { entries = [:] }
}

/// Gathers streamed search chunks, de-duplicated, in arrival order.
actor MangaChunkCollector {
    private(set) var items: [MangaSummary] = []
    private var seen = Set<String>()

    func add(_ chunk: [MangaSummary]) {
        items += chunk.filter { seen.insert($0.id).inserted }
    }
}
