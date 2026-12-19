import Foundation

/// How the reader lays pages out.
enum MangaReaderMode: String, Codable, CaseIterable, Identifiable {
    /// One page, fitted to the screen height.
    case paged
    /// Two facing pages.
    case double
    /// Fit-width vertical strip (webtoons).
    case strip

    var id: String { rawValue }
    var title: String {
        switch self {
        case .paged: return "Single page"
        case .double: return "Double page"
        case .strip: return "Long strip"
        }
    }
    var symbol: String {
        switch self {
        case .paged: return "rectangle.portrait"
        case .double: return "book"
        case .strip: return "scroll"
        }
    }
}

/// A finished or in-flight chapter in the viewer's history (one entry per title).
struct MangaProgressEntry: Codable, Hashable, Identifiable {
    /// Manga id.
    var id: String
    var title: String
    var cover: URL?
    var chapterID: String
    var chapterNumber: String?
    var chapterLabel: String
    /// Zero-based page index.
    var page: Int
    var totalPages: Int
    var updatedAt: Date
    var completed: Bool = false
    /// Only where it isn't told by the id or a match: a title that came from another device.
    var anilistID: Int?

    var summary: MangaSummary {
        var out = MangaSummary(id: id, title: title, cover: cover)
        out.anilistID = anilistID
        return out
    }
    var fraction: Double { totalPages > 0 ? min(1, Double(page + 1) / Double(totalPages)) : 0 }
    /// The total is unknown for a place that came from the iPhone without one.
    var pageText: String { totalPages > 0 ? "page \(page + 1) of \(totalPages)" : "page \(page + 1)" }
}

extension SettingKey where Value == [MangaServerConfig] {
    /// Suwayomi servers of the active profile.
    static let mangaServers = SettingKey("manga.servers", default: [])
}

extension SettingKey where Value == [String] {
    /// Languages of the extensions and chapters to show; `["*"]` shows everything (upstream's default for a new server).
    static let mangaLanguages = SettingKey("manga.languages", default: [MangaLanguage.all])
}

extension SettingKey where Value == MangaReaderMode {
    /// Upstream opens in long-strip; on a TV the remote turns pages, so single page is the default here.
    static let mangaReaderMode = SettingKey("manga.reader.mode", default: MangaReaderMode.paged)
}

extension SettingKey where Value == Bool {
    /// Right-to-left page order (manga). Off for left-to-right comics.
    static let mangaReaderRTL = SettingKey("manga.reader.rtl", default: true)
    /// Webtoons scroll and manga turns pages; the page layout setting is for the rest.
    static let mangaAutoLayout = SettingKey("manga.reader.autoLayout", default: true)
    static let mangaAutoNextChapter = SettingKey("manga.reader.autoNextChapter", default: true)
    /// In double-page mode, keep wide images (spreads) on their own instead of pairing them.
    static let mangaSmartSpreads = SettingKey("manga.reader.smartSpreads", default: true)
    /// In double-page mode, show the first page alone so later pages pair the way the book was printed.
    static let mangaSingleCover = SettingKey("manga.reader.singleCover", default: false)
    /// Write reading progress back to the Suwayomi server.
    static let mangaSyncProgress = SettingKey("manga.syncProgress", default: true)
}

extension SettingKey where Value == Bool {
    /// Cut the blank border off pages.
    static let mangaCropMargins = SettingKey("manga.reader.crop", default: false)
    /// Space between the pages of a long strip.
    static let mangaPageGap = SettingKey("manga.reader.gap", default: false)
}

extension SettingKey where Value == Double {
    /// 0…1.
    static let mangaDim = SettingKey("manga.reader.dim", default: 0)
    static let mangaWarmth = SettingKey("manga.reader.warmth", default: 0)
    /// Points per second.
    static let mangaScrollSpeed = SettingKey("manga.reader.scrollSpeed", default: 110)
}

extension SettingKey where Value == [MangaSummary] {
    /// Followed titles (kept small: id, title, cover and a few facts each).
    static let mangaFollows = SettingKey("manga.follows", default: [])
}

extension SettingKey where Value == [MangaProgressEntry] {
    /// Continue-reading history, newest first, capped by `MangaLibraryStore.historyLimit`.
    static let mangaProgress = SettingKey("manga.progress", default: [])
}

extension SettingKey where Value == String {
    /// Language chapters are listed in, on MangaDex and extensions that offer several. Suwayomi servers decide their own.
    static let mangaChapterLanguage = SettingKey("manga.chapterLanguage", default: "en")
    /// The source last picked by hand on a title page; it is tried first for the next title.
    static let mangaPreferredSource = SettingKey("manga.preferredSource", default: "")
}

/// How each title is laid out in the reader.
@MainActor
enum MangaLayout {
    private static let limit = 200
    private static let western = ["KR", "CN", "TW"]

    /// Picked for this title, else what suits it: webtoons scroll, manga turns pages.
    static func mode(for mangaID: String) -> MangaReaderMode {
        let settings = AppSettings.shared, series = MangaTracking.shared.series(mangaID), usual = settings[.mangaReaderMode]
        if let picked = settings[.mangaLayouts][series].flatMap(MangaReaderMode.init) { return picked }
        if Comics.isComic(mangaID) { return usual == .strip ? .paged : usual }
        guard settings[.mangaAutoLayout] else { return usual }
        if settings[.mangaWebtoons].contains(series) { return .strip }
        switch MangaTracking.shared.country(mangaID) {
        case let country? where western.contains(country): return .strip
        case "JP": return usual == .strip ? .paged : usual
        default: return usual
        }
    }

    static func pick(_ mode: MangaReaderMode, for mangaID: String) {
        var picks = AppSettings.shared[.mangaLayouts]
        // Settings have little room on tvOS.
        if picks.count >= limit { picks.keys.sorted().prefix(limit / 4).forEach { picks[$0] = nil } }
        picks[MangaTracking.shared.series(mangaID)] = mode.rawValue
        AppSettings.shared[.mangaLayouts] = picks
    }

    /// Back to what suits the title.
    static func unpick(_ mangaID: String) { AppSettings.shared[.mangaLayouts][MangaTracking.shared.series(mangaID)] = nil }
    static func isPicked(_ mangaID: String) -> Bool { AppSettings.shared[.mangaLayouts][MangaTracking.shared.series(mangaID)] != nil }

    /// Whether the pages themselves may still change the layout.
    static func isOpen(for mangaID: String) -> Bool {
        AppSettings.shared[.mangaAutoLayout] && !Comics.isComic(mangaID) && AppSettings.shared[.mangaLayouts][MangaTracking.shared.series(mangaID)] == nil
    }

    static func noteWebtoon(_ mangaID: String) {
        let series = MangaTracking.shared.series(mangaID)
        AppSettings.shared[.mangaWebtoons] = Array(([series] + AppSettings.shared[.mangaWebtoons].filter { $0 != series }).prefix(limit))
    }

    /// Korean and Chinese titles read left to right.
    static func readsLeftToRight(_ mangaID: String) -> Bool { western.contains(MangaTracking.shared.country(mangaID) ?? "") }
}

extension SettingKey where Value == [String] {
    /// Series whose pages turned out to be long strips.
    static let mangaWebtoons = SettingKey("manga.webtoons", default: [])
}

extension SettingKey where Value == [String: String] {
    /// Layouts picked by hand: series → layout.
    static let mangaLayouts = SettingKey("manga.layouts", default: [:])
    /// Titles read in another language than the usual one: manga id → language code.
    static let mangaTitleLanguages = SettingKey("manga.titleLanguages", default: [:])
}

extension SettingKey where Value == [String: [String: String]] {
    /// Headers an extension's covers need, by image host: covers outlive the search that found them.
    static let mangaCoverHeaders = SettingKey("manga.coverHeaders", default: [:], scope: .global)
}

extension SettingKey where Value == [MangaExtension] {
    /// Installed extensions of the active profile. Their code is in the Caches folder (tvOS gives apps no other room for
    /// files) and is downloaded again when tvOS clears it.
    static let mangaExtensions = SettingKey("manga.extensions", default: [])
}

extension SettingKey where Value == Bool {
    /// MangaDex, the source that needs no setup.
    static let mangaUsesMangaDex = SettingKey("manga.usesMangaDex", default: true)
    /// Smaller, recompressed pages from MangaDex.
    static let mangaDataSaver = SettingKey("manga.dataSaver", default: false)
    static let mangaRecommendedDismissed = SettingKey("manga.recommended.dismissed", default: false)
}
