import SwiftUI
import Observation

/// One rail as the room draws it. `items == nil` means it has not loaded yet (draw a skeleton).
struct HomeRailSection: Identifiable {
    let id: String
    var title: String
    var subtitle: String?
    var ranked: Bool
    var items: [MediaItem]?
    var seeAll: Route?
}

/// Home's rows: builds the spec list for the current sources, loads rails lazily and concurrently, de-duplicates
/// titles down the page the way upstream does, picks the hero, and keeps the last result on disk for the next launch.
@MainActor
@Observable
final class HomeModel {
    static let shared = HomeModel()

    /// Rows loaded as soon as Home opens; the rest load as they scroll near.
    static let eagerRows = 5
    static let heroSlides = 4
    /// The head of each row that takes part in de-duplication (upstream's FIRST_PAGE).
    private static let dedupHead = 20
    private static let snapshotMaxAge: TimeInterval = 48 * 60 * 60
    private static let snapshotRows = 24

    private(set) var specs: [HomeRowSpec] = []
    private(set) var isClassic = false
    private(set) var hero: [MediaItem] = []
    private(set) var newEpisodes: [HomeNewEpisode] = []
    private(set) var comingUp: [CalendarEntry] = []
    /// True once the first rows of this build have settled (or a snapshot is on screen).
    private(set) var hasContent = false
    /// Every row of this build came back empty and at least one source failed.
    private(set) var failed = false

    /// Finished rails by spec id. Kept across rebuilds so the page never blanks while refreshing.
    private var display: [String: [MediaItem]] = [:]
    private var rankedIDs: Set<String> = []
    private var emptyIDs: Set<String> = []
    private var top10Title = ""
    /// The service chosen in Studio's "Streaming" row, until Harbor is opened again.
    var streamingTab: String?
    /// Grows every time the rows are built anew.
    private(set) var build = 0
    /// Bumped when the saved arrangement changes so `sections` recomputes.
    private var layoutRevision = 0

    @ObservationIgnored private var raw: [String: [MediaItem]] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private var finalized: Set<String> = []
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var failures = 0
    private var heroReady = false
    /// The banner choice the hero on screen was picked for.
    @ObservationIgnored private var heroChoice = ""
    /// What the published lists answered; an empty answer means Home's own rows fill the banner.
    @ObservationIgnored private var feeds: [HomeBanner.Feed: [MediaItem]] = [:]
    @ObservationIgnored private var feedsLoading: Set<HomeBanner.Feed> = []
    @ObservationIgnored private var feedsLoadedAt = Date.distantPast
    @ObservationIgnored private var hydratedHero: [String: MediaItem] = [:]
    @ObservationIgnored private var episodesByShow: [String: [Episode]] = [:]
    /// Every unseen new episode, also the ones behind a show's card.
    @ObservationIgnored private var newEpisodeKeys: [String] = []
    @ObservationIgnored private var episodesLoadedAt = Date.distantPast
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var rebuildTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var episodesTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        let rebuild: [Notification.Name] = [.harborSourcesChanged, .harborTrackersChanged]
        for name in rebuild {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleRebuild() }
            })
        }
        observers.append(center.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.profileChanged() }
        })
        observers.append(center.addObserver(forName: .harborLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleNewEpisodes() }
        })
    }

    // MARK: Output

    /// Specs in the viewer's order, hidden ones included (the customizer lists these).
    var arrangedSpecs: [HomeRowSpec] {
        _ = layoutRevision
        let byID = Dictionary(specs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return HomeLayout.arranged(specs.map(\.id)).compactMap { byID[$0] }
    }

    /// Studio's whole Home in order, Harbor's own rows included and hidden rows too, for Customize Home.
    var pageSpecs: [HomeRowSpec] {
        let byID = Dictionary((Self.ownSpecs + Self.sourceSpecs + specs).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        _ = layoutRevision
        return HomeLayout.page(own: Self.ownRows, rows: specs.map(\.id)).compactMap { byID[$0] }
    }

    /// The own rows this profile may see.
    private static var ownRows: [String] { allowedOwnRows + HomeSources.all.map(\.rowID) }

    static var allowedOwnRows: [String] {
        HomeRowID.own.filter { id in
            switch id {
            case HomeRowID.continueReading, HomeRowID.newChapters: ParentalGate.allows(room: .manga)
            case HomeRowID.sports: ParentalGate.allows(room: .sports)
            default: true
            }
        }
    }

    /// What Pier calls one of its own rows.
    static func ownTitle(_ id: String) -> String { ownSpecs.first { $0.id == id }?.title ?? id }

    /// Whether one of those rows draws anything now.
    func ownRowHasContent(_ id: String) -> Bool {
        switch id {
        case HomeRowID.continueReading: !ReadingItem.current().isEmpty
        case HomeRowID.newEpisodes: !newEpisodes.isEmpty
        case HomeRowID.comingUp: !comingUp.isEmpty
        case HomeRowID.sports: HomeSportsRow.isWanted
        case HomeRowID.newChapters: !MangaUpdates.shared.unread.isEmpty
        default: false
        }
    }

    private static var sourceSpecs: [HomeRowSpec] {
        HomeSources.all.map { HomeRowSpec(id: $0.rowID, title: $0.title, subtitle: "Added by you", kind: .titles) { [] } }
    }

    private static let ownSpecs: [HomeRowSpec] = [
        HomeRowSpec(id: HomeRowID.continueReading, title: "Continue reading", kind: .titles) { [] },
        HomeRowSpec(id: HomeRowID.newEpisodes, title: "New releases", kind: .titles) { [] },
        HomeRowSpec(id: HomeRowID.comingUp, title: "Coming up", kind: .titles) { [] },
        HomeRowSpec(id: HomeRowID.sports, title: "Your games", kind: .titles) { [] },
        HomeRowSpec(id: HomeRowID.newChapters, title: "New chapters", kind: .titles) { [] },
    ]

    /// Studio's Home as drawn: the ids of the own rows and rails, in order.
    var page: [String] {
        _ = layoutRevision
        let rails = Set(sections.map(\.id)), own = Self.ownRows
        return HomeLayout.page(own: own, rows: specs.map(\.id)).filter { own.contains($0) ? !HomeLayout.isHidden($0) : rails.contains($0) }
    }

    private var shownSpecs: [HomeRowSpec] {
        var hidden = HomeLayout.hidden
        // "Top 10" is one switch: today's list, or the numbered first row where there is none.
        if hidden.contains(HomeRowID.top10) { hidden.insert(HomeRowID.top10Today) }
        return arrangedSpecs.filter { !hidden.contains($0.id) }
    }

    /// The rails to draw, in order. Rows known to be empty are left out.
    var sections: [HomeRailSection] {
        let shown = shownSpecs
        let hideTop10 = HomeLayout.isHidden(HomeRowID.top10)
        return shown.enumerated().compactMap { index, spec in
            if emptyIDs.contains(spec.id) { return nil }
            // The first row always feeds the Top 10 (upstream consumes it either way), so hiding "Top 10" hides that row.
            let feedsTop10 = feedsTop10(spec, isFirst: index == 0)
            if feedsTop10, hideTop10 { return nil }
            let isTop10 = feedsTop10 && rankedIDs.contains(spec.id)
            return HomeRailSection(id: spec.id, title: HomeLayout.name(spec.id) ?? (isTop10 ? top10Title : spec.title), subtitle: spec.subtitle,
                                   ranked: rankedIDs.contains(spec.id), items: display[spec.id], seeAll: spec.seeAll)
        }
    }

    private func feedsTop10(_ spec: HomeRowSpec, isFirst: Bool) -> Bool {
        // Among Studio's streaming tabs a list of ten would be out of place.
        isFirst && !isClassic && spec.kind != .ranked && HomeLayout.numbered(spec.id) == nil && !(spec.kind == .service && Studio.on)
    }

    /// Whether the row is drawn as a numbered Top 10 right now.
    func isNumbered(_ spec: HomeRowSpec) -> Bool { HomeLayout.numbered(spec.id) ?? (spec.kind == .ranked || rankedIDs.contains(spec.id)) }

    func episodes(forShow id: String) -> [Episode] { episodesByShow[id] ?? [] }

    // MARK: Lifecycle

    /// The answers for the hero are not in yet, and nothing being watched stands in for it.
    var heroIsComing: Bool {
        if HomeTileStore.isShown {
            // Only a banner that opens the page is waited for, and a mix has its first titles while something is being watched.
            guard isFindingHero, let lead = HomeTiles.leadBanner(HomeTileStore.tiles) else { return false }
            return lead.source == HomeTiles.picks || (lead.source == HomeTiles.mix && WatchingItem.current(LibraryStore.shared.continueWatching).isEmpty)
        }
        guard isFindingHero, !(hasContent && specs.isEmpty) else { return false }
        return HomeLayout.isHidden(HomeRowID.continueWatching) || WatchingItem.current(LibraryStore.shared.continueWatching).isEmpty
    }

    /// The featured titles are not in yet.
    var isFindingHero: Bool { !heroReady && hero.isEmpty }

    /// Called when the room appears. The first call restores the snapshot and starts loading.
    func start() {
        guard !started else { return }
        started = true
        rebuild(restoringSnapshot: true)
    }

    /// Rebuild the spec list and reload. Rails on screen stay until their replacement arrives.
    func rebuild() { rebuild(restoringSnapshot: false) }

    /// The arrangement (order / hidden rows / banner) changed: re-run de-duplication over what is loaded.
    func layoutChanged() {
        layoutRevision &+= 1
        finalized = []
        if heroChoice != HomeBanner.choice { heroReady = false }
        seen = heroReady ? Set(hero.map(\.id)) : []
        settle()
        requestEager()
    }

    /// A rail (or its skeleton) scrolled near: load it and every row above it.
    func request(_ id: String) {
        let shown = shownSpecs
        guard let index = shown.firstIndex(where: { $0.id == id }) else { return }
        for spec in shown[...index] { load(spec) }
    }

    /// The same, with `others` loaded along, so going through the streaming tabs doesn't wait.
    func request(_ id: String, with others: [String]) {
        request(id)
        for spec in specs where others.contains(spec.id) { load(spec) }
    }

    func retry() { rebuild() }

    private func scheduleRebuild() {
        guard started else { return }
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.rebuild() }
        }
    }

    private func profileChanged() {
        display = [:]; rankedIDs = []; emptyIDs = []; hero = []; hydratedHero = [:]; newEpisodes = []; comingUp = []; hasContent = false
        guard started else { return }
        rebuild(restoringSnapshot: true)
    }

    private func rebuild(restoringSnapshot: Bool) {
        HomeLayout.adoptOldChoices()
        generation &+= 1
        build &+= 1
        isClassic = AppSettings.shared[.homeClassicMode]
        specs = HomeRowCatalog.specs(classic: isClassic)
        raw = [:]; loading = []; finalized = []; seen = []; failures = 0
        emptyIDs = []
        failed = false
        heroReady = isClassic || !HomeBanner.isWanted
        heroChoice = HomeBanner.choice
        feeds = [:]
        if heroReady { hero = [] }
        let live = Set(specs.map(\.id))
        display = display.filter { live.contains($0.key) }
        if restoringSnapshot { restoreSnapshot() }
        requestEager()
        scheduleNewEpisodes()
    }

    private func requestEager() {
        if !heroReady { _ = heroTitles() }
        // The tiles load their own rows.
        guard !HomeTileStore.isShown else { hasContent = true; return }
        for spec in shownSpecs.prefix(Self.eagerRows) { load(spec) }
        if specs.isEmpty { hasContent = true }
    }

    // MARK: Loading

    private func load(_ spec: HomeRowSpec) {
        guard raw[spec.id] == nil, !loading.contains(spec.id) else { return }
        loading.insert(spec.id)
        let token = generation
        Task { [weak self] in
            var items: [MediaItem]?
            do { items = try await spec.load() } catch { items = nil }
            guard let self, token == self.generation else { return }
            self.loading.remove(spec.id)
            if items == nil { self.failures += 1 }
            self.raw[spec.id] = items ?? []
            self.settle()
        }
    }

    /// Finalizes rows strictly top to bottom, so what a row drops as "already shown above" never changes afterwards.
    private func settle() {
        if !heroReady {
            guard let titles = heroTitles() else { return }
            show(titles)
            heroReady = true
            heroChoice = HomeBanner.choice
        }
        let shown = shownSpecs
        for (index, spec) in shown.enumerated() where !finalized.contains(spec.id) {
            guard let items = raw[spec.id] else { break }
            finalize(spec, items, isFirst: index == 0)
        }
        let settled = shown.prefix(Self.eagerRows).allSatisfy { finalized.contains($0.id) }
        if settled || !display.isEmpty { hasContent = true }
        failed = failures > 0 && display.isEmpty && loading.isEmpty && shown.prefix(Self.eagerRows).allSatisfy { raw[$0.id] != nil }
        scheduleSave()
    }

    private func finalize(_ spec: HomeRowSpec, _ items: [MediaItem], isFirst: Bool) {
        finalized.insert(spec.id)
        var list: [MediaItem]
        let numbered = HomeLayout.numbered(spec.id)
        var ranked = numbered ?? (spec.kind == .ranked)
        let head = Array(items.prefix(Self.dedupHead))
        if feedsTop10(spec, isFirst: isFirst) {
            // The first row feeds the Top 10: ten titles the hero is not already showing.
            let top = Array(head.filter { !seen.contains($0.id) }.prefix(10))
            if top.count >= 10 {
                list = top
                ranked = true
                top10Title = spec.title.lowercased().contains("top") ? spec.title : "Top 10 \(spec.title)"
            } else {
                list = Array(items.prefix(HomeRowCatalog.maximumPerRow))
            }
            seen.formUnion(list.map(\.id))
        } else if isClassic || spec.noDedup {
            list = Array(items.prefix(HomeRowCatalog.maximumPerRow))
            if !isClassic { seen.formUnion(head.map(\.id)) }
        } else {
            let fresh = head.filter { !seen.contains($0.id) }
            if fresh.count < 4 {
                list = []
            } else {
                seen.formUnion(fresh.map(\.id))
                list = fresh + items.dropFirst(Self.dedupHead).prefix(HomeRowCatalog.maximumPerRow - Self.dedupHead)
            }
        }
        list = ParentalGate.visible(list)
        if list.count < spec.minimumCount { list = [] }
        if list.isEmpty {
            emptyIDs.insert(spec.id)
            display[spec.id] = nil
            rankedIDs.remove(spec.id)
            return
        }
        if ranked {
            list = list.prefix(10).enumerated().map { index, item in var item = item; item.rank = index + 1; return item }
            rankedIDs.insert(spec.id)
        } else {
            rankedIDs.remove(spec.id)
        }
        emptyIDs.remove(spec.id)
        display[spec.id] = list
    }

    // MARK: Hero

    /// The banner's titles, or nil while what it shows is still loading (which this starts): the row picked for it, else the
    /// published list, else Home's own rows.
    private func heroTitles() -> [MediaItem]? {
        guard !isClassic, HomeBanner.isWanted else { return [] }
        if let source = HomeBanner.source, let spec = spec(shared: source) {
            guard let items = raw[spec.id] else { load(spec); return nil }
            let picked = HomeBanner.slides(ParentalGate.visible(items), limit: Self.heroSlides)
            if !picked.isEmpty { return picked }
        }
        // The published lists are not made for children.
        let feed = HomeBanner.feed
        if feed != .classic, !ParentalGate.isActive {
            guard let items = feeds[feed] else { load(feed); return nil }
            let picked = HomeBanner.slides(items, limit: Self.heroSlides)
            if !picked.isEmpty { return picked }
        }
        let sources = specs.filter { $0.heroRank != nil }.sorted { ($0.heroRank ?? 0) < ($1.heroRank ?? 0) }
        for spec in sources { load(spec) }
        return sources.allSatisfy { raw[$0.id] != nil } ? mixed(sources) : nil
    }

    private func load(_ feed: HomeBanner.Feed) {
        guard feedsLoading.insert(feed).inserted else { return }
        Task { [weak self] in
            let items = await HomeBanner.load(feed)
            guard let self else { return }
            self.feedsLoading.remove(feed)
            self.feeds[feed] = items
            self.feedsLoadedAt = Date()
            self.settle()
        }
    }

    /// A Home that stays open asks the published list again after a few hours.
    func refreshStaleBanner() {
        guard started, heroReady, !feeds.isEmpty, Date().timeIntervalSince(feedsLoadedAt) > HomeBanner.freshFor else { return }
        feeds = [:]
        heroReady = false
        _ = heroTitles()
    }

    /// The row a shared name means here, also an addon's that Home leaves out because Harbor has the same one.
    func spec(shared name: String) -> HomeRowSpec? {
        guard let id = HomeNames.current.own(name) else { return nil }
        return specs.first { $0.id == id } ?? HomeRowCatalog.addonSpecs(dedupAgainst: nil).first { $0.id == id }
    }

    /// One title from each source row first, backdrops preferred, then topped up from the rows in order.
    private func mixed(_ sources: [HomeRowSpec]) -> [MediaItem] {
        var picked: [MediaItem] = []
        var ids = Set<String>()
        func take(_ item: MediaItem) {
            guard picked.count < Self.heroSlides, item.backdrop != nil || item.poster != nil, ids.insert(item.id).inserted else { return }
            picked.append(item)
        }
        for spec in sources {
            let items = raw[spec.id] ?? []
            if let first = items.first(where: { $0.backdrop != nil && !ids.contains($0.id) }) ?? items.first(where: { !ids.contains($0.id) }) {
                take(first)
            }
        }
        for spec in sources where picked.count < Self.heroSlides {
            for item in raw[spec.id] ?? [] { take(item) }
        }
        return picked
    }

    private func show(_ picked: [MediaItem]) {
        seen.formUnion(picked.map(\.id))
        guard !picked.isEmpty || !HomeBanner.isWanted else { return }
        hero = picked.map { hydratedHero[$0.id] ?? $0 }
        hydrateHero(picked)
    }

    /// Hero slides come from list endpoints (w1280 backdrops, no logo, clipped facts): fetch each title's detail so the
    /// billboard always has original-size textless art, a logo, runtime and certification.
    private func hydrateHero(_ picked: [MediaItem]) {
        let token = generation
        for item in picked where hydratedHero[item.id] == nil {
            Task { [weak self] in
                guard let detail = try? await MetadataService.detail(for: item) else { return }
                guard let self, token == self.generation else { return }
                var full = detail.item
                full.id = item.id
                full.poster = full.poster ?? item.poster
                full.backdrop = full.backdrop ?? item.backdrop
                full.overview = full.overview?.nilIfEmpty ?? item.overview
                self.hydratedHero[item.id] = full
                if let index = self.hero.firstIndex(where: { $0.id == item.id }) {
                    self.hero[index] = full
                    self.scheduleSave()
                }
            }
        }
    }

    // MARK: New episodes

    private func scheduleNewEpisodes() {
        guard started else { return }
        episodesTask?.cancel()
        let tiled = HomeTileStore.isShown ? HomeTiles.rows(HomeTileStore.tiles) : []
        let wantsNew = tiled.contains(HomeRowID.newEpisodes) || !HomeLayout.isHidden(HomeRowID.newEpisodes)
        let wantsComing = tiled.contains(HomeRowID.comingUp) || (Studio.on && !HomeLayout.isHidden(HomeRowID.comingUp))
        if !wantsNew { newEpisodes = [] }
        if !wantsComing { comingUp = [] }
        guard wantsNew || wantsComing else { return }
        episodesTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            async let coming = wantsComing ? HomeNewEpisodes.coming() : []
            let result = wantsNew ? await HomeNewEpisodes.load() : .init()
            guard let self, !Task.isCancelled else { return }
            self.episodesByShow = result.episodesByShow
            self.newEpisodeKeys = result.keys
            if result.cards != self.newEpisodes { self.newEpisodes = result.cards }
            let next = await coming
            guard !Task.isCancelled else { return }
            if next != self.comingUp { self.comingUp = next }
            self.episodesLoadedAt = Date()
        }
    }

    /// Looks again after half an hour on the same Home.
    func refreshStaleEpisodes() {
        if episodesLoadedAt != .distantPast, Date().timeIntervalSince(episodesLoadedAt) > 30 * 60 { scheduleNewEpisodes() }
    }

    func refreshNewEpisodes() { scheduleNewEpisodes() }

    func dismissNewEpisodes(_ keys: [String]) {
        HomeNewEpisodes.dismiss(keys)
        let gone = Set(keys)
        newEpisodes.removeAll { gone.contains($0.key) }
    }

    func dismissAllNewEpisodes() { dismissNewEpisodes(newEpisodeKeys) }

    // MARK: Snapshot

    private struct Snapshot: Codable {
        var signature: String
        var hero: [MediaItem]
        var rows: [String: [MediaItem]]
        var ranked: [String]
        var top10Title: String
    }

    private var snapshotKey: String { AppSettings.shared.profileFile("home-rows.json") }

    /// What the rows depend on. A snapshot taken under other sources is not shown.
    private var signature: String {
        let settings = AppSettings.shared
        return [
            isClassic ? "classic" : "harbor", HomeBanner.choice,
            MetadataService.hasTMDB ? "tmdb" : "cinemeta",
            settings[.region], settings[.metadataLanguage],
            specs.map(\.id).joined(separator: ","),
        ].joined(separator: "|")
    }

    private func restoreSnapshot() {
        guard let snapshot = DiskCache.data.load(Snapshot.self, snapshotKey, maxAge: Self.snapshotMaxAge),
              snapshot.signature == signature, !snapshot.rows.isEmpty else { return }
        display = snapshot.rows
        rankedIDs = Set(snapshot.ranked)
        top10Title = snapshot.top10Title
        if !isClassic {
            hero = snapshot.hero
            for item in snapshot.hero where item.logo != nil { hydratedHero[item.id] = item }
        }
        hasContent = true
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            let keep = self.shownSpecs.map(\.id).filter { self.display[$0] != nil }.prefix(Self.snapshotRows)
            guard !keep.isEmpty else { return }
            let rows = Dictionary(uniqueKeysWithValues: keep.map { ($0, self.display[$0] ?? []) })
            let snapshot = Snapshot(signature: self.signature, hero: self.hero, rows: rows,
                                    ranked: keep.filter { self.rankedIDs.contains($0) }, top10Title: self.top10Title)
            let key = self.snapshotKey
            Task.detached(priority: .utility) { DiskCache.data.save(key, snapshot) }
        }
    }
}
