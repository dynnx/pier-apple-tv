import Foundation

/// What a source holds. It decides on which side of the Manga room its titles are.
enum MangaHolds: String, Codable, CaseIterable {
    case manga, comics, both

    var title: String {
        switch self {
        case .manga: "Manga"
        case .comics: "Comics"
        case .both: "Both"
        }
    }
    func fits(_ side: ReadingSide) -> Bool { self == .both || self == (side == .comics ? .comics : .manga) }
}

/// The two sides of the Manga room.
enum ReadingSide: String, Codable, CaseIterable {
    case manga, comics

    var title: String { self == .comics ? "Comics" : "Manga" }
}

extension SettingKey where Value == ReadingSide {
    static let readingSide = SettingKey("manga.side", default: .manga)
}

extension SettingKey where Value == [String: String] {
    /// What the viewer said a source holds: source id → manga, comics or both. Only on this device.
    static let mangaSourceHolds = SettingKey("manga.sourceholds.v1", default: [:], scope: .global)
    /// Which way the pages of a comic turn, for the titles where that was changed or had to be remembered: manga id → "ltr" or "rtl".
    static let comicDirections = SettingKey("manga.reader.comicDirections", default: [:])
}

extension SettingKey where Value == Bool {
    /// The free library, which needs no setup.
    static let mangaUsesFreeComics = SettingKey("manga.usesFreeComics", default: true)
}

/// Which sources and titles are comics.
enum Comics {
    /// What a source holds unless the viewer says otherwise.
    static func guess(_ id: String) -> MangaHolds {
        if id == FreeComicsProvider.sourceID { return .comics }
        func told(_ name: String, _ site: String?, _ about: String?) -> MangaHolds {
            ComicSource.isComic(name: name, site: site, about: about) ? .comics : .manga
        }
        if id.hasPrefix(MangaExtensions.prefix) {
            guard let item = MangaExtensions.installed.first(where: { $0.sourceID == id }) else { return told(String(id.dropFirst(MangaExtensions.prefix.count)), nil, nil) }
            return told(item.manifest.name, item.manifest.website, item.manifest.description)
        }
        if id.hasPrefix(ForeignAddons.mangaPrefix) {
            return ForeignAddons.installed.first { $0.mangaSource.id == id }.map { told($0.entry.name, nil, $0.entry.description) } ?? .manga
        }
        // Komga, Kavita and feeds hold whatever was put on them.
        return OwnServers.server(id) == nil ? .manga : .both
    }

    static func holds(_ id: String) -> MangaHolds { AppSettings.shared[.mangaSourceHolds][id].flatMap(MangaHolds.init) ?? guess(id) }

    static func set(_ holds: MangaHolds, for id: String) {
        guard holds != self.holds(id) else { return }
        AppSettings.shared[.mangaSourceHolds][id] = holds == guess(id) ? nil : holds.rawValue
        MangaCatalog.sourcesChanged()
    }

    static func sources(_ side: ReadingSide) -> [MangaSource] { MangaCatalog.sources.filter { holds($0.id).fits(side) } }

    /// Answers for many titles: each source is looked up once.
    static func sorter(_ side: ReadingSide) -> (String) -> Bool {
        var known: [String: Bool] = [:]
        return { mangaID in
            // A title from the catalogue belongs to no source, and the catalogue only has manga.
            guard let source = MangaID.route(mangaID)?.server else { return side == .manga }
            if let hit = known[source] { return hit }
            let fits = holds(source).fits(side)
            known[source] = fits
            return fits
        }
    }

    /// Whether a title is read as a comic: left to right, page by page, and without AniList or MyAnimeList. A title on a
    /// server that holds both is one when it was opened among the comics and isn't known as a manga.
    @MainActor
    static func isComic(_ mangaID: String) -> Bool {
        guard let source = MangaID.route(mangaID)?.server else { return false }
        switch holds(source) {
        case .comics: return true
        case .manga: return false
        case .both:
            if AppSettings.shared[.comicDirections][mangaID] != nil { return true }
            return AppSettings.shared[.readingSide] == .comics && MangaTracking.shared.anilistID(mangaID) == nil
        }
    }

    /// A comic has issues where a manga has chapters: the app's own words for a title.
    static func words(_ text: String, _ comic: Bool) -> String {
        guard comic else { return text }
        return [("Chapter", "Issue"), ("chapter", "issue"), ("Ch. ", "Issue ")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    // MARK: Direction

    static func readsRightToLeft(_ mangaID: String) -> Bool { AppSettings.shared[.comicDirections][mangaID] == "rtl" }

    static func setDirection(rightToLeft: Bool, for mangaID: String) {
        var all = AppSettings.shared[.comicDirections]
        // Settings have little room on tvOS.
        if all.count >= 200 { all.keys.sorted().prefix(50).forEach { all[$0] = nil } }
        all[mangaID] = rightToLeft ? "rtl" : "ltr"
        AppSettings.shared[.comicDirections] = all
    }

    // MARK: Search

    /// Asks every comics source at once. Answers join the end of the list as they come, so nothing moves under the viewer.
    /// `failed` names the sources that did not answer.
    @MainActor
    static func search(_ text: String, update: @escaping @MainActor (_ items: [MangaItem], _ failed: [String]) -> Void) async {
        let all = Found()
        await withTaskGroup(of: Void.self) { group in
            for source in sources(.comics) {
                group.addTask { @MainActor in
                    do {
                        try await MangaCatalog.search(text, in: source) { chunk in
                            await MainActor.run {
                                guard !Task.isCancelled, all.add(chunk, from: source) else { return }
                                update(all.items, all.failed)
                            }
                        }
                    } catch {
                        guard !Task.isCancelled, !(error is CancellationError) else { return }
                        all.failed.append(source.name)
                        update(all.items, all.failed)
                    }
                }
            }
        }
    }

    @MainActor
    private final class Found {
        var items: [MangaItem] = []
        var failed: [String] = []
        private var seen = Set<String>()
        private var counts: [String: Int] = [:]

        /// False when nothing of it is new.
        func add(_ chunk: [MangaSummary], from source: MangaSource) -> Bool {
            let before = items.count
            for var manga in chunk where counts[source.id, default: 0] < 40 && seen.insert(manga.id).inserted {
                manga.sourceName = manga.sourceName ?? source.name
                counts[source.id, default: 0] += 1
                items.append(.title(manga))
            }
            return items.count > before
        }
    }
}

extension MangaSource {
    static let freeComics = MangaSource(id: FreeComicsProvider.sourceID, name: "Free comics", kind: .freeComics, detail: "Public domain comics from the Internet Archive.")
}

/// The free library as a source. Ids are the archive's own, written the same way in every app; addresses of pages change,
/// so they are asked for each time.
struct FreeComicsProvider: MangaSourceProvider {
    static let sourceID = "free-comics"
    static let shared = FreeComicsProvider()
    private let client = FreeComicsClient()

    private static func id(_ identifier: String) -> String { MangaID.qualify(sourceID, MangaID.manga(source: sourceID, manga: identifier)) }

    private func summary(_ title: FreeComicsClient.Title) -> MangaSummary {
        var manga = MangaSummary(id: Self.id(title.id), title: title.name, cover: title.cover)
        manga.year = title.year
        manga.sourceName = MangaSource.freeComics.name
        return manga
    }

    func tags(languages: [String], adult: Bool) async throws -> [MangaTag] { [] }

    func browse(tag: String, kind: MangaCatalog.BrowseKind, page: Int, query: String) async throws -> MangaCatalog.Page {
        let found = try await client.search(query, page: page)
        return .init(items: found.map(summary), hasNext: !found.isEmpty)
    }
    func feed(_ kind: MangaCatalog.BrowseKind, languages: [String], adult: Bool) async throws -> [MangaSummary] {
        kind == .popular ? try await client.search("", page: 1).map(summary) : []
    }
    func searchAll(_ query: String, languages: [String], adult: Bool, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        await onChunk(try await client.search(query, page: 1).map(summary))
    }
    /// The archive says no more than the card already does.
    func detail(local id: String) async throws -> MangaSummary? { nil }

    func chapters(local id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let parts = MangaID.decodeManga(id) else { throw MangaError.notFound }
        return try await client.issues(of: parts.manga).map { issue in
            MangaChapter(id: MangaID.qualify(Self.sourceID, MangaID.chapter(source: Self.sourceID, manga: parts.manga, key: issue.id)), number: nil,
                         title: issue.name, pages: 0, language: "en")
        }
    }
    func pages(localChapter id: String) async throws -> [MangaPageRef] {
        guard let parts = MangaID.decodeChapter(id) else { throw MangaError.notFound }
        return try await client.pages(identifier: parts.manga, issue: parts.key).map { MangaPageRef(url: $0) }
    }
}
