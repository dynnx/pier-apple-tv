import Foundation
import Observation

/// One manga in Harbor's catalogue, whichever sources carry it.
enum MangaItem: Hashable, Identifiable {
    /// AniList knows it; its page finds it in the sources.
    case listed(AniListEntry)
    /// Only a source knows it.
    case title(MangaSummary)

    var id: String {
        switch self {
        case .listed(let entry): return "a:\(entry.id)"
        case .title(let manga): return "s:" + manga.id
        }
    }
    /// What a card or the hero shows.
    var summary: MangaSummary {
        switch self {
        case .listed(let entry): return entry.summary
        case .title(let manga): return manga
        }
    }
}

extension AniListEntry {
    /// The manga as a card. The id belongs to no source: the title page finds it in them.
    var summary: MangaSummary {
        var manga = MangaSummary(id: "anilist-\(id)", title: title, altTitle: altTitles.first, cover: cover)
        manga.year = year
        manga.status = mediaStatus?.lowercased()
        manga.overview = synopsis
        manga.genres = genres
        manga.rating = averageScore.map { Double($0) / 10 }
        manga.altTitles = altTitles
        manga.anilistID = id
        manga.malID = malID
        return manga
    }
}

/// Ways to look through the catalogue.
struct MangaFilter: Hashable, Identifiable {
    var title: String
    var symbol: String?
    var sort = "POPULARITY_DESC"
    /// A title has to have all of them.
    var genres: [String] = []
    var country: String?
    var recent = false
    /// "FINISHED" or "RELEASING".
    var status: String?
    /// Average score out of 100.
    var minScore = 0
    var id: String { title }
    var cacheKey: String { ([title, sort, country ?? "", status ?? "", "\(minScore)"] + genres).joined(separator: "-").replacingOccurrences(of: "/", with: "_") }

    static let genreNames = ["Action", "Adventure", "Comedy", "Drama", "Fantasy", "Horror", "Mahou Shoujo", "Mecha", "Music", "Mystery", "Psychological",
                             "Romance", "Sci-Fi", "Slice of Life", "Sports", "Supernatural", "Thriller"]
    static let sorts: [(title: String, value: String)] = [("Most popular", "POPULARITY_DESC"), ("Trending now", "TRENDING_DESC"), ("Best rated", "SCORE_DESC"),
                                                          ("Most loved", "FAVOURITES_DESC"), ("Newest", "START_DATE_DESC")]
    /// Put together on the filter screen.
    static let custom = MangaFilter(title: "Filters")
    var isCustom: Bool { title == Self.custom.title }
    var customCount: Int { genres.count + (country == nil ? 0 : 1) + (status == nil ? 0 : 1) + (minScore == 0 ? 0 : 1) }

    static let popular = MangaFilter(title: "Popular", symbol: "flame")
    static let all: [MangaFilter] = [
        popular,
        .init(title: "Trending", symbol: "chart.line.uptrend.xyaxis", sort: "TRENDING_DESC"),
        .init(title: "Top rated", symbol: "star", sort: "SCORE_DESC"),
        .init(title: "New", symbol: "sparkles", recent: true),
        .init(title: "Manhwa", country: "KR"),
        .init(title: "Manhua", country: "CN"),
    ] + ["Action", "Adventure", "Comedy", "Drama", "Fantasy", "Horror", "Mystery", "Psychological", "Romance", "Sci-Fi", "Slice of Life",
         "Sports", "Supernatural", "Thriller"].map { .init(title: $0, genres: [$0]) }
}

/// Every manga there is: AniList's catalogue together with what only the viewer's sources have.
@MainActor
enum MangaDirectory {
    /// Searches AniList and every source at once and answers with one list: AniList's titles, then what only a source has.
    static func search(_ text: String, update: @escaping @MainActor ([MangaItem]) -> Void) async throws {
        let found = Found(text)
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                do { found.page = try await AniListAPI.mangaPage(search: text, page: 1) } catch { found.failure = error }
                if !Task.isCancelled { update(found.items) }
            }
            for source in found.sources {
                group.addTask { @MainActor in
                    let hits = MangaChunkCollector()
                    try? await MangaCatalog.search(text, in: source) { await hits.add($0) }
                    found.hits[source.id] = await hits.items
                    // AniList's titles lead the list, so wait for them instead of shuffling it.
                    if !Task.isCancelled, found.page != nil || found.failure != nil { update(found.items) }
                }
            }
        }
        try Task.checkCancellation()
        if let failure = found.failure, found.items.isEmpty { throw failure }
    }

    @MainActor
    private final class Found {
        let words: [String]
        let sources = Comics.sources(.manga)
        var page: AniListMangaPage?
        var failure: Error?
        var hits: [String: [MangaSummary]] = [:]

        init(_ text: String) { words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }

        var items: [MangaItem] {
            let listed = page?.entries ?? []
            // `hidden` holds the names of adult titles AniList left out, so a source can't bring them back.
            var taken = page?.hidden ?? []
            for entry in listed { taken.formUnion(([entry.title] + entry.altTitles).map(AniListEntry.key)) }
            taken.remove("")
            let ids = Set(listed.map(\.id))
            var extra: [MangaItem] = []
            for source in sources {
                for manga in hits[source.id] ?? [] {
                    let names = manga.names
                    let keys = names.map(AniListEntry.key).filter { !$0.isEmpty }
                    guard manga.anilistID.map({ !ids.contains($0) }) ?? true, !keys.contains(where: taken.contains),
                          names.contains(where: { name in let name = name.lowercased(); return words.allSatisfy(name.contains) }) else { continue }
                    taken.formUnion(keys)
                    extra.append(.title(manga))
                }
            }
            return listed.map(MangaItem.listed) + extra
        }
    }
}

/// The Manga room's list: every manga AniList has, a page at a time.
@MainActor
@Observable
final class MangaDirectoryModel {
    private(set) var filter = MangaFilter.popular
    private(set) var items: [MangaItem] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var error: String?

    @ObservationIgnored private var nextPage: Int?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    func select(_ filter: MangaFilter) {
        guard filter != self.filter else { return }
        self.filter = filter
        items = []
        reload()
    }

    func loadIfNeeded() { if items.isEmpty, !isLoading { reload() } }

    func reload() {
        task?.cancel()
        generation += 1
        let run = generation, filter = filter
        isLoading = true
        isLoadingMore = false
        error = nil
        nextPage = nil
        task = Task {
            await browse(filter, run)
            if run == generation { isLoading = false }
        }
    }

    private func browse(_ filter: MangaFilter, _ run: Int) async {
        let key = "manga-directory-" + filter.cacheKey
        // What was here last time, while the current list loads.
        items = (DiskCache.data.load([AniListEntry].self, key, maxAge: 30 * 86_400) ?? []).map(MangaItem.listed)
        do {
            let page = try await AniListAPI.mangaPage(filter, page: 1)
            guard run == generation else { return }
            items = page.entries.map(MangaItem.listed)
            nextPage = page.hasMore ? 2 : nil
            DiskCache.data.save(key, page.entries)
        } catch {
            guard run == generation, !Task.isCancelled, items.isEmpty else { return }
            // AniList is out of reach: MangaDex has a list of its own.
            if let dex = MangaCatalog.source(MangaDexProvider.sourceID), let popular = try? await MangaCatalog.popular(dex), !popular.isEmpty {
                if run == generation { items = popular.map(MangaItem.title) }
            } else if run == generation {
                self.error = "The catalogue could not be reached. Check the internet connection and try again."
            }
        }
    }

    func loadMoreIfNeeded(after item: MangaItem) {
        guard let page = nextPage, !isLoadingMore, items.suffix(14).contains(where: { $0.id == item.id }) else { return }
        let run = generation, filter = filter
        isLoadingMore = true
        Task {
            for wait in [0, 4, 15] {
                // AniList limits how often it can be asked; a later try usually goes through.
                try? await Task.sleep(for: .seconds(wait))
                guard run == generation else { return }
                guard let more = try? await AniListAPI.mangaPage(filter, page: page) else { continue }
                guard run == generation else { return }
                let seen = Set(items.map(\.id))
                items += more.entries.map(MangaItem.listed).filter { !seen.contains($0.id) }
                nextPage = more.hasMore ? page + 1 : nil
                break
            }
            if run == generation { isLoadingMore = false }
        }
    }
}

/// Which sources have one title, and how much of it.
@MainActor
@Observable
final class MangaSourcesModel {
    enum State: Equatable {
        case looking, missing
        case failed(String)
        /// `language` is a code, "en" when the source doesn't say.
        case found(MangaSummary, chapters: Int, latest: Double, language: String)
    }
    struct Row: Identifiable {
        let source: MangaSource
        var state: State = .looking
        var id: String { source.id }
        var hit: MangaSummary? { if case .found(let manga, _, _, _) = state { return manga } else { return nil } }
        var status: String {
            switch state {
            case .looking: return "Looking…"
            case .missing: return "Doesn't have it"
            case .failed: return "Not answering"
            case .found where MangaOrder.isShuffled(id): return "Pages out of order"
            case .found(_, let count, let latest, let code):
                let language = AppSettings.shared[.mangaChapterLanguage] == "en" ? "" : MangaLanguage.name(code) + " · "
                return language + (count == 1 ? "1 chapter" : "\(count) chapters") + (latest > 0 ? " · up to \(latest.formatted(.number.grouping(.never)))" : "")
            }
        }
    }

    private(set) var rows: [Row] = []
    private(set) var firstHit: Date?
    @ObservationIgnored private var generation = 0

    /// A source in the viewer's language has answered.
    var hasOwnLanguage: Bool {
        rows.contains { row in
            guard case .found(_, _, _, let code) = row.state, !MangaOrder.isShuffled(row.id) else { return false }
            return Self.matches(code, AppSettings.shared[.mangaChapterLanguage])
        }
    }
    var isSettled: Bool { !rows.contains { $0.state == .looking } }

    /// Asks every source at once. `known` titles are already matched to their source.
    func load(_ listing: AniListEntry, known: [MangaSummary], side: ReadingSide = .manga, refresh: Bool = false) async {
        generation += 1
        let run = generation
        firstHit = nil
        rows = Comics.sources(side).map { Row(source: $0) }
        await withTaskGroup(of: Void.self) { group in
            for source in rows.map(\.source) {
                group.addTask { @MainActor [weak self] in
                    let state = await Self.check(source, listing, known.first { $0.sourceID == source.id }, refresh)
                    guard !Task.isCancelled, let self, run == self.generation, let i = self.rows.firstIndex(where: { $0.id == source.id }) else { return }
                    self.rows[i].state = state
                    if self.rows[i].hit != nil, self.firstHit == nil { self.firstHit = Date() }
                }
            }
        }
    }

    private static func check(_ source: MangaSource, _ listing: AniListEntry, _ known: MangaSummary?, _ refresh: Bool) async -> State {
        do {
            var hit = known
            if hit == nil { hit = try await find(listing, on: source) }
            guard let hit else { return .missing }
            let readable = try await MangaCatalog.chapters(hit.id, refresh: refresh).filter { $0.externalURL == nil }
            guard !readable.isEmpty else { return .missing }
            let numbers = readable.compactMap(\.sortNumber)
            let code = readable.last?.language.lowercased() ?? ""
            // Some sources split chapters into 12.1, 12.2…: whole chapters make them comparable.
            return .found(hit, chapters: numbers.isEmpty ? readable.count : Set(numbers.map { $0.rounded(.down) }).count, latest: numbers.max() ?? 0,
                          language: code.isEmpty || code == "localsourcelang" ? "en" : code)
        } catch { return .failed(error.localizedDescription) }
    }

    /// Exact names only: a near miss would show, and track, somebody else's series.
    private static func find(_ entry: AniListEntry, on source: MangaSource) async throws -> MangaSummary? {
        let names = [entry.title] + entry.altTitles
        if source.kind == .mangaDex, entry.id > 0 { return try await MangaDexProvider.shared.find(anilistID: entry.id, titles: names) }
        // Sources file titles under their English or their romaji name.
        for name in names.filter({ $0.allSatisfy { $0.isASCII || $0.isPunctuation } }).prefix(2) {
            let hits = MangaChunkCollector()
            try await MangaCatalog.search(name, in: source) { await hits.add($0) }
            if let hit = await hits.items.first(where: { $0.names.contains(where: entry.matches(title:)) }) { return hit }
        }
        return nil
    }

    private static func matches(_ code: String, _ wanted: String) -> Bool { code.prefix(2) == wanted.lowercased().prefix(2) }

    /// The source to open on: one in the viewer's language, up to date and with (nearly) every chapter; the one last picked by hand first.
    var best: MangaSummary? {
        let wanted = AppSettings.shared[.mangaChapterLanguage]
        let all = rows.compactMap { row -> (id: String, hit: MangaSummary, chapters: Int, latest: Double, mine: Bool)? in
            guard case .found(let manga, let count, let latest, let code) = row.state else { return nil }
            return (row.id, manga, count, latest.rounded(.down), Self.matches(code, wanted))
        }
        let ordered = all.filter { !MangaOrder.isShuffled($0.id) }
        let sound = ordered.isEmpty ? all : ordered
        let mine = sound.filter(\.mine)
        let found = mine.isEmpty ? sound : mine
        let latest = found.map(\.latest).max() ?? 0
        let current = found.filter { $0.latest >= latest }
        let most = current.map(\.chapters).max() ?? 0
        let good = current.filter { Double($0.chapters) >= Double(most) * 0.85 }
        return (good.first { $0.id == AppSettings.shared[.mangaPreferredSource] } ?? good.first)?.hit
    }
}
