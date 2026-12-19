import Foundation

// The big picture at the top of Home: whether it is there, and what it shows. The choices, their names and what they mean
// are the desktop's (`hero` among the hidden rows, `heroFeed`, `homeRows.heroSource`).

extension SettingKey where Value == String {
    /// What fills the top banner while no row was picked for it: a `HomeBanner.Feed`.
    static let homeHeroFeed = SettingKey("home.heroFeed", default: HomeBanner.Feed.trending.rawValue)
    /// The row that feeds the top banner, by its shared name ("" for none).
    static let homeHeroSource = SettingKey("home.heroSource", default: "")
}

enum HomeBanner {
    /// Its name among the hidden rows, on every device.
    static let rowID = "hero"

    enum Feed: String, CaseIterable {
        case trending, trakt, simkl, classic

        var title: String {
            switch self {
            case .trending: "Trending"
            case .trakt: "Trakt"
            case .simkl: "Simkl"
            case .classic: "Classic"
            }
        }
        /// Its name in the published list.
        fileprivate var key: String { self == .trending ? "now" : rawValue }
    }

    static var isOn: Bool { !HomeLayout.isHidden(rowID) }

    /// Something on Home shows the featured titles: the banner of the normal one, or one of the viewer's tiles.
    static var isWanted: Bool { HomeTileStore.isShown ? HomeTileStore.needsPicks : isOn }

    static var feed: Feed {
        get { Feed(rawValue: AppSettings.shared[.homeHeroFeed]) ?? .trending }
        set { AppSettings.shared[.homeHeroFeed] = newValue.rawValue }
    }

    static var source: String? {
        get { AppSettings.shared[.homeHeroSource].nilIfEmpty }
        set { AppSettings.shared[.homeHeroSource] = newValue ?? "" }
    }

    /// Changes with every choice, so Home knows when to pick again.
    static var choice: String { isWanted ? "\(source ?? "")|\(feed.rawValue)" : "off" }

    /// Titles with a wide picture first, then those with only a poster.
    static func slides(_ items: [MediaItem], limit: Int) -> [MediaItem] {
        var ids = Set<String>()
        let own = items.filter { ids.insert($0.id).inserted }
        return Array((own.filter { $0.backdrop != nil } + own.filter { $0.backdrop == nil && $0.poster != nil }).prefix(limit))
    }

    // MARK: The fresh list

    private static let address = "https://harborcommunity.site/feed/hero-pool.json"
    static let freshFor: TimeInterval = 3 * 60 * 60
    /// With fewer usable titles the banner falls back on Home's own rows.
    private static let least = 4

    static func load(_ feed: Feed) async -> [MediaItem] {
        guard feed != .classic, let data = try? await HTTP.data(address, ttl: freshFor, timeout: 5) else { return [] }
        return titles(data, feed)
    }

    /// A feed the list doesn't have shows the trending titles.
    static func titles(_ data: Data, _ feed: Feed) -> [MediaItem] {
        guard let sources = (try? JSONDecoder().decode(JSONValue.self, from: data))?["sources"] else { return [] }
        func read(_ key: String) -> [MediaItem] {
            (sources[key]?.array ?? []).compactMap { StremioMetaMapping.item($0, fallbackType: "movie", sourceAddon: nil) }.filter { $0.backdrop != nil }
        }
        let chosen = read(feed.key)
        let found = chosen.isEmpty ? read(Feed.trending.key) : chosen
        return found.count >= least ? found : []
    }
}

/// The shared names of Home's rows, the same on every device, and this app's own ids for them.
@MainActor
enum HomeNames {
    static var current: CloudLayout.Names {
        CloudLayout.tv(AddonStore.shared.addons.map { addon in
            CloudLayout.Addon(url: addon.transportUrl, manifest: addon.manifest.id, catalogs: (addon.manifest.catalogs ?? []).map { ($0.type, $0.id) })
        })
    }
}
