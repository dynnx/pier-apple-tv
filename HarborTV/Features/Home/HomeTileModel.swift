import SwiftUI
import Observation

/// What a tile's row is on this device.
@MainActor
enum HomeTileRow {
    case catalog(HomeRowSpec)
    /// One of Pier's own rows, by its `HomeRowID`.
    case own(String)
    case source(HomeSource)

    /// The name on the normal Home.
    var title: String {
        switch self {
        case .catalog(let spec): HomeLayout.name(spec.id) ?? spec.title
        case .own(let id): HomeLayout.name(id) ?? HomeModel.ownTitle(id)
        case .source(let source): HomeLayout.name(source.rowID) ?? source.title
        }
    }
    var detail: String? {
        switch self {
        case .catalog(let spec): spec.subtitle
        case .own: nil
        case .source: "Added by you"
        }
    }
    var spec: HomeRowSpec? { if case .catalog(let spec) = self { spec } else { nil } }
}

/// The titles of a Home made of tiles. Every row stands for itself here: it keeps titles another row also has, since two tiles
/// may well show the same row.
@MainActor
@Observable
final class HomeTileModel {
    static let shared = HomeTileModel()
    /// Loaded before anything scrolls into view.
    private static let eagerTiles = 6
    private static let snapshotMaxAge: TimeInterval = 48 * 60 * 60
    private static let snapshotRows = 24

    /// Titles by row id; an empty list is a row that answered with nothing.
    private(set) var items: [String: [MediaItem]] = [:]

    @ObservationIgnored private var asked: [String: Int] = [:]
    @ObservationIgnored private var restored: String?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private init() {}

    // MARK: Rows

    /// Everything a tile can name, worked out once for a whole page of them.
    @MainActor
    struct Rows {
        let names = HomeNames.current
        private let specs: [String: HomeRowSpec]
        private let sources: [String: HomeSource]
        private let own: Set<String>

        init() {
            let model = HomeModel.shared
            // An addon's row that Home leaves out because Pier has the same one can still be a tile.
            specs = Dictionary((model.specs + HomeRowCatalog.addonSpecs(dedupAgainst: nil)).map { ($0.id, $0) }) { a, _ in a }
            sources = Dictionary(HomeSources.all.map { ($0.rowID, $0) }) { a, _ in a }
            own = Set(HomeModel.allowedOwnRows)
        }

        /// The row a shared name means here, or nil when this device has none.
        func row(_ name: String?) -> HomeTileRow? {
            guard let id = name.flatMap(names.own) else { return nil }
            if let spec = specs[id] { return .catalog(spec) }
            if let source = sources[id] { return .source(source) }
            return own.contains(id) ? .own(id) : nil
        }
        var services: [HomeRowSpec] { HomeModel.shared.arrangedSpecs.filter { HomeRowID.isService($0.id) && !HomeLayout.isHidden($0.id) } }
    }

    // MARK: Loading

    /// Called when Home shows tiles, and again when its sources changed.
    func start(_ tiles: [HomeTile]) {
        restore()
        let rows = Rows()
        for tile in tiles.prefix(Self.eagerTiles) { request(tile, rows) }
    }

    func request(_ tile: HomeTile, _ rows: Rows) {
        switch tile.kind {
        case .row, .banner: if let spec = rows.row(tile.source)?.spec { request(spec) }
        case .streaming: if let first = rows.services.first(where: { $0.id == HomeModel.shared.streamingTab }) ?? rows.services.first { request(first) }
        default: break
        }
    }

    func request(_ spec: HomeRowSpec) {
        let build = HomeModel.shared.build
        guard asked[spec.id] != build else { return }
        asked[spec.id] = build
        Task {
            let found = try? await spec.load()
            guard asked[spec.id] == build else { return }
            if let found {
                let list = Array(ParentalGate.visible(found).prefix(HomeRowCatalog.maximumPerRow))
                items[spec.id] = list.count < spec.minimumCount ? [] : list
            } else {
                // What was on screen stays; the next look asks again.
                asked[spec.id] = nil
                if items[spec.id] == nil { items[spec.id] = [] }
            }
            scheduleSave()
        }
    }

    // MARK: What a tile shows

    /// Whether a tile has something to show, or may still get it. The others are left out of the page.
    func shows(_ tile: HomeTile, _ rows: Rows, watching: Bool) -> Bool {
        switch tile.kind {
        case .continue: watching
        case .collections: BrowseTMDB.hasKey
        case .streaming: !rows.services.isEmpty
        case .page: HomeTilePages.room(tile.source) != nil
        case .banner where tile.source == HomeTiles.picks: HomeModel.shared.isFindingHero || !HomeModel.shared.hero.isEmpty
        case .banner where tile.source == HomeTiles.mix: watching || HomeModel.shared.isFindingHero || !HomeModel.shared.hero.isEmpty
        case .banner: rows.row(tile.source)?.spec.map { items[$0.id]?.isEmpty != true } ?? false
        case .row:
            switch rows.row(tile.source) {
            case .catalog(let spec): items[spec.id]?.isEmpty != true
            case .own(let id): HomeModel.shared.ownRowHasContent(id)
            case .source(let source): !source.folders.isEmpty
            case nil: false
            }
        }
    }

    /// A tile's look says whether it has numbers; without one it is as on the normal Home.
    static func isNumbered(_ tile: HomeTile, _ spec: HomeRowSpec) -> Bool {
        tile.look.map { $0 == .top10 } ?? HomeLayout.numbered(spec.id) ?? (spec.kind == .ranked)
    }

    /// nil items: not loaded yet.
    func section(_ spec: HomeRowSpec, title: String? = nil, ranked: Bool = false) -> HomeRailSection {
        var list = items[spec.id]
        if ranked { list = list?.prefix(10).enumerated().map { index, item in var item = item; item.rank = index + 1; return item } }
        return HomeRailSection(id: spec.id, title: title ?? HomeLayout.name(spec.id) ?? spec.title, subtitle: title == nil ? spec.subtitle : nil,
                               ranked: ranked, items: list, seeAll: spec.seeAll)
    }

    // MARK: The last result, for the next launch

    private var snapshotKey: String { AppSettings.shared.profileFile("home-tiles.json") }

    private func restore() {
        let key = snapshotKey
        guard restored != key else { return }
        if restored != nil { items = [:]; asked = [:] }
        restored = key
        guard let saved = DiskCache.data.load([String: [MediaItem]].self, key, maxAge: Self.snapshotMaxAge) else { return }
        items.merge(saved) { now, _ in now }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            let rows = Rows()
            let wanted = HomeTileStore.tiles.compactMap { $0.kind.needsSource ? rows.row($0.source)?.spec?.id : nil } + rows.services.map(\.id)
            let keep = Dictionary(wanted.prefix(Self.snapshotRows).compactMap { id in self.items[id].map { (id, $0) } }) { a, _ in a }.filter { !$0.value.isEmpty }
            let key = self.snapshotKey
            guard !keep.isEmpty, key == self.restored else { return }
            Task.detached(priority: .utility) { DiskCache.data.save(key, keep) }
        }
    }

    // MARK: From the normal Home

    /// The normal Home as tiles, to start from.
    static func seed() -> [HomeTile] {
        let model = HomeModel.shared, names = HomeNames.current
        let specs = Dictionary(model.pageSpecs.map { ($0.id, $0) }) { a, _ in a }
        let page = model.page
        let streaming = page.firstIndex(where: HomeRowID.isService)
        func rows(_ ids: some Sequence<String>) -> [HomeTiles.SeedRow] {
            ids.filter { !HomeRowID.isService($0) }.compactMap { id in
                guard let key = names.shared(id), let spec = specs[id] else { return nil }
                return .init(key: key, rank: spec.kind == .ranked, ranked: !HomeRowID.isOwn(id) && model.isNumbered(spec))
            }
        }
        var parts = HomeTiles.Parts()
        parts.banner = HomeBanner.isOn ? HomeBanner.source ?? HomeTiles.mix : nil
        parts.continueWatching = !HomeLayout.isHidden(HomeRowID.continueWatching)
        parts.top = rows(page[..<(streaming ?? page.endIndex)])
        parts.streaming = streaming != nil
        parts.rest = rows(page[(streaming ?? page.endIndex)...])
        return HomeTiles.fromHome(parts)
    }
}

/// The pages a tile can open. Their names in the tiles are those of the desktop's menu.
@MainActor
enum HomeTilePages {
    private static let desktop: [RoomID: String] = [.videos: "video-sites", .books: "ebook"]

    static func id(_ room: RoomID) -> String { desktop[room] ?? room.rawValue }

    /// Nil for a page this app doesn't have or this profile may not open.
    static func room(_ id: String?) -> RoomID? { all.first { self.id($0) == id } }

    static var all: [RoomID] {
        RoomID.allCases.filter { ![.home, .search, .kids].contains($0) && RoomRegistry.views[$0] != nil && ParentalGate.allows(room: $0) }
    }
}
