import Foundation

/// AniList's list statuses, in the order its own app shows them.
enum AniListStatus: String, Codable, CaseIterable, Identifiable {
    case current = "CURRENT", repeating = "REPEATING", planning = "PLANNING", completed = "COMPLETED", paused = "PAUSED", dropped = "DROPPED"
    var id: String { rawValue }

    func title(_ kind: AniListEntry.Kind) -> String {
        switch self {
        case .current: return kind == .anime ? "Watching" : "Reading"
        case .repeating: return kind == .anime ? "Rewatching" : "Rereading"
        case .planning: return kind == .anime ? "Plan to watch" : "Plan to read"
        case .completed: return "Completed"
        case .paused: return "Paused"
        case .dropped: return "Dropped"
        }
    }
    var symbol: String {
        switch self {
        case .current: return "play.circle"
        case .repeating: return "arrow.triangle.2.circlepath"
        case .planning: return "bookmark"
        case .completed: return "checkmark.circle"
        case .paused: return "pause.circle"
        case .dropped: return "xmark.circle"
        }
    }
}

/// One AniList title. `status` is nil for titles that are only being looked at (catalogue, search), not listed.
struct AniListEntry: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case anime = "ANIME", manga = "MANGA" }

    /// AniList media id.
    var id: Int
    var entryID: Int?
    var kind: Kind
    var status: AniListStatus?
    var progress: Int = 0
    /// Out of 10; 0 means not scored.
    var score: Double = 0
    var updatedAt: Date?
    var title: String
    var altTitles: [String] = []
    var cover: URL?
    var banner: URL?
    var synopsis: String?
    var format: String?
    var mediaStatus: String?
    /// Episodes or chapters, once AniList knows the final count.
    var total: Int?
    var year: Int?
    var averageScore: Int?
    var genres: [String] = []
    var malID: Int?
    var kitsuID: Int?
    /// Next episode to air and when.
    var nextEpisode: Int?
    var nextAirsAt: Date?
    /// Where the publisher offers it to read, in English.
    var officialLinks: [Link] = []
    /// Where it is from: "JP", "KR" (manhwa), "CN" or "TW" (manhua).
    var country: String?

    struct Link: Codable, Hashable, Identifiable {
        var site: String
        var url: String
        var id: String { url }
    }

    var nextNumber: Int { progress + 1 }

    /// Episodes out so far, when AniList knows.
    var released: Int? {
        guard kind == .anime else { return nil }
        if let nextEpisode { return nextEpisode - 1 }
        return mediaStatus == "FINISHED" ? total : nil
    }
    /// There is something to play or read next.
    var isReady: Bool {
        if mediaStatus == "NOT_YET_RELEASED" { return false }
        if let total, total > 0, progress >= total { return false }
        if let released { return progress < released }
        return true
    }
    /// Episodes out but not watched.
    var behind: Int? { released.map { max(0, $0 - progress) } }
    var fraction: Double? { total.flatMap { $0 > 0 ? min(1, Double(progress) / Double($0)) : nil } }
    var unit: String { kind == .anime ? "episode" : "chapter" }

    var progressText: String {
        let short = kind == .anime ? "Ep" : "Ch"
        return total.map { "\(short) \(progress) of \($0)" } ?? "\(short) \(progress)"
    }
    var nextLabel: String {
        if kind == .anime, format == "MOVIE" { return "Film" }
        var text = "\(kind == .anime ? "Episode" : "Chapter") \(nextNumber)"
        if let behind, behind > 1 { text += " · \(behind) to watch" }
        return text
    }
    /// "in 3 days", "in 5 hr."
    var airsText: String? { nextAirsAt.map { $0.formatted(.relative(presentation: .numeric, unitsStyle: .wide)) } }

    var siteURL: String { "https://anilist.co/\(kind.rawValue.lowercased())/\(id)" }

    /// The anime under every id Harbor's catalogs use.
    var catalogIDs: [String] {
        [kitsuID.map { "kitsu:\($0)" }, malID.map { "mal:\($0)" }, "anilist:\(id)"].compactMap { $0 }
    }

    /// The anime as a card; `AnimeLibraryBridge.resolve` turns it into something to play.
    var mediaItem: MediaItem {
        let itemID = catalogIDs[0]
        AnimeFormatRegistry.mark(itemID, isMovie: format == "MOVIE")
        return MediaItem(id: itemID, type: .anime, title: title, poster: cover, backdrop: banner, overview: synopsis, year: year,
                         rating: averageScore.map { Double($0) / 10 }, genres: genres, malID: malID)
    }

    /// Same name under any of the titles, ignoring case and punctuation.
    func matches(title other: String) -> Bool {
        let key = Self.key(other)
        return !key.isEmpty && ([title] + altTitles).contains { Self.key($0) == key }
    }
    static func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
}

/// One page of AniList's manga.
struct AniListMangaPage {
    var entries: [AniListEntry]
    var hasMore: Bool
    /// Names (as `AniListEntry.key`) of adult titles left out.
    var hidden: Set<String> = []
}

extension AniListAPI {
    static let mediaFields = """
        id idMal title { romaji english native } synonyms coverImage { extraLarge large } bannerImage format status episodes chapters \
        averageScore genres isAdult countryOfOrigin startDate { year } description(asHtml: false) nextAiringEpisode { episode airingAt } \
        externalLinks { site url type language }
        """

    /// A read that works signed out too. With an account the answer carries the viewer's own entry.
    static func read(_ query: String, _ variables: [String: JSONValue] = [:]) async throws -> JSONValue {
        guard session != nil else { return try await AnimeAniList.request(query, variables) }
        do {
            return try await graphql(query, variables.mapValues(\.plain))
        } catch let error as AnimeListFailure where error.status == 401 {
            return try await AnimeAniList.request(query, variables)     // the session just ended; the titles are public
        }
    }

    /// Nil for a title without a name, and for an adult one when those are hidden.
    static func entry(_ media: JSONValue?, _ kind: AniListEntry.Kind) -> AniListEntry? {
        guard let media, let id = media["id"]?.int else { return nil }
        if media["isAdult"]?.bool == true, !ParentalGate.includeAdult { return nil }
        let romaji = media["title"]?["romaji"]?.string, native = media["title"]?["native"]?.string
        guard let title = media["title"]?["english"]?.string?.nilIfEmpty ?? romaji ?? native else { return nil }
        var entry = AniListEntry(id: id, kind: kind, title: title)
        entry.altTitles = ([romaji, native].compactMap { $0 } + (media["synonyms"]?.array ?? []).compactMap(\.string)).filter { $0 != title }
        entry.cover = media["coverImage"]?["extraLarge"]?.url ?? media["coverImage"]?["large"]?.url
        entry.banner = media["bannerImage"]?.url
        entry.synopsis = media["description"]?.string.map(AnimeText.stripHTML)?.nilIfEmpty
        entry.format = media["format"]?.string
        entry.mediaStatus = media["status"]?.string
        entry.total = media[kind == .anime ? "episodes" : "chapters"]?.int
        entry.year = media["startDate"]?["year"]?.int
        entry.averageScore = media["averageScore"]?.int
        entry.genres = (media["genres"]?.array ?? []).compactMap(\.string)
        entry.malID = media["idMal"]?.int
        entry.country = media["countryOfOrigin"]?.string
        entry.nextEpisode = media["nextAiringEpisode"]?["episode"]?.int
        entry.nextAirsAt = media["nextAiringEpisode"]?["airingAt"]?.double.map { Date(timeIntervalSince1970: $0) }
        if kind == .manga {
            var sites = Set<String>()
            entry.officialLinks = (media["externalLinks"]?.array ?? []).compactMap { link in
                guard link["type"]?.string == "STREAMING", (link["language"]?.string ?? "English") == "English",
                      let site = link["site"]?.string, let url = link["url"]?.string, sites.insert(site).inserted else { return nil }
                return AniListEntry.Link(site: site, url: url)
            }
        }
        return entry
    }

    /// Adds the viewer's own standing from a list row.
    static func apply(_ row: JSONValue?, to entry: inout AniListEntry) {
        guard let row, row != .null else { return }
        entry.entryID = row["id"]?.int ?? entry.entryID
        entry.status = row["status"]?.string.flatMap(AniListStatus.init) ?? entry.status
        entry.progress = row["progress"]?.int ?? entry.progress
        entry.score = row["score"]?.double ?? entry.score
    }

    /// One title, with the viewer's own entry on it when signed in.
    static func media(_ id: Int, _ kind: AniListEntry.Kind) async throws -> AniListEntry? {
        let mine = session == nil ? "" : "mediaListEntry { id status progress score(format: POINT_10_DECIMAL) }"
        let data = try await read("query ($id: Int) { Media(id: $id, type: \(kind.rawValue)) { \(mediaFields) \(mine) } }", ["id": .number(Double(id))])
        guard var entry = entry(data["Media"], kind) else { return nil }
        apply(data["Media"]?["mediaListEntry"], to: &entry)
        return entry
    }

    /// Where manga come from: AniList id → "JP", "KR", "CN" …
    static func countries(of ids: [Int]) async throws -> [Int: String] {
        let data = try await read("query ($ids: [Int]) { Page(perPage: 50) { media(id_in: $ids, type: MANGA) { id countryOfOrigin } } }",
                                  ["ids": .array(ids.map { .number(Double($0)) })])
        return (data["Page"]?["media"]?.array ?? []).reduce(into: [:]) { out, media in
            if let id = media["id"]?.int, let country = media["countryOfOrigin"]?.string { out[id] = country }
        }
    }

    static func search(_ text: String, _ kind: AniListEntry.Kind) async throws -> [AniListEntry] {
        let data = try await read("query ($q: String) { Page(perPage: 25) { media(type: \(kind.rawValue), search: $q, sort: SEARCH_MATCH) { \(mediaFields) } } }",
                                  ["q": .string(text)])
        return (data["Page"]?["media"]?.array ?? []).compactMap { entry($0, kind) }.filter { $0.format != "NOVEL" }
    }

    /// One page of every manga AniList has, through a filter or matching a search.
    static func mangaPage(_ filter: MangaFilter? = nil, search: String? = nil, page: Int) async throws -> AniListMangaPage {
        var arguments = ["type: MANGA", "format_not: NOVEL"], types = ["$page: Int"]
        var values: [String: JSONValue] = ["page": .number(Double(page))]
        func add(_ argument: String, _ type: String, _ name: String, _ value: JSONValue) {
            arguments.append("\(argument): $\(name)"); types.append("$\(name): \(type)"); values[name] = value
        }
        if let search { add("search", "String", "q", .string(search)); arguments.append("sort: SEARCH_MATCH") }
        if let filter {
            arguments.append("isAdult: false")
            add("sort", "[MediaSort]", "sort", .array([.string(filter.sort)]))
            if !filter.genres.isEmpty { add("genre_in", "[String]", "genres", .array(filter.genres.map(JSONValue.string))) }
            if let status = filter.status { add("status", "MediaStatus", "status", .string(status)) }
            if filter.minScore > 0 { add("averageScore_greater", "Int", "score", .number(Double(filter.minScore - 1))) }
            if filter.sort == "START_DATE_DESC" {
                // The newest that is out, not what was announced for years from now.
                let today = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
                add("startDate_lesser", "FuzzyDateInt", "now", .number(Double((today.year ?? 2026) * 10_000 + (today.month ?? 1) * 100 + (today.day ?? 1) + 1)))
            }
            if let country = filter.country { add("countryOfOrigin", "CountryCode", "country", .string(country)) }
            if filter.recent {
                let year = Calendar(identifier: .gregorian).component(.year, from: Date()) - 1
                add("startDate_greater", "FuzzyDateInt", "since", .number(Double(year * 10_000 + 600)))
            }
        }
        let data = try await read("""
            query (\(types.joined(separator: ", "))) { Page(page: $page, perPage: 48) { pageInfo { hasNextPage } \
            media(\(arguments.joined(separator: ", "))) { \(mediaFields) } } }
            """, values)
        let media = data["Page"]?["media"]?.array ?? []
        var hidden = Set<String>()
        if !ParentalGate.includeAdult {
            for item in media where item["isAdult"]?.bool == true {
                let names = (item["title"]?.object ?? [:]).values.compactMap(\.string) + (item["synonyms"]?.array ?? []).compactMap(\.string)
                hidden.formUnion(names.map(AniListEntry.key))
            }
        }
        return AniListMangaPage(entries: media.compactMap { entry($0, .manga) }, hasMore: data["Page"]?["pageInfo"]?["hasNextPage"]?.bool ?? false, hidden: hidden)
    }

    // MARK: The viewer's lists

    /// Both lists of the signed-in viewer, newest change first.
    static func lists(userID: Int) async throws -> (anime: [AniListEntry], manga: [AniListEntry]) {
        let rows = "lists { isCustomList entries { id status progress score(format: POINT_10_DECIMAL) updatedAt media { \(mediaFields) } } }"
        let data = try await graphql("""
            query ($user: Int) {
              anime: MediaListCollection(userId: $user, type: ANIME) { \(rows) }
              manga: MediaListCollection(userId: $user, type: MANGA) { \(rows) }
            }
            """, ["user": userID])
        return (entries(data["anime"], .anime), entries(data["manga"], .manga).filter { $0.format != "NOVEL" })
    }

    private static func entries(_ collection: JSONValue?, _ kind: AniListEntry.Kind) -> [AniListEntry] {
        let lists = collection?["lists"]?.array ?? []
        func isCustom(_ list: JSONValue) -> Bool { list["isCustomList"]?.bool == true }
        var seen = Set<Int>()
        // A title on a custom list is usually on its status list too.
        return (lists.filter { !isCustom($0) } + lists.filter(isCustom))
            .flatMap { $0["entries"]?.array ?? [] }
            .compactMap { row -> AniListEntry? in
                guard var item = entry(row["media"], kind), seen.insert(item.id).inserted else { return nil }
                apply(row, to: &item)
                item.updatedAt = row["updatedAt"]?.double.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
                return item
            }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
    }

    /// Writes the given fields of one entry (adding the title to the list when needed) and returns the saved row.
    static func saveEntry(mediaID: Int, status: AniListStatus?, progress: Int?, score: Double?) async throws -> JSONValue {
        var values: [String: Any] = ["mediaId": mediaID]
        if let status { values["status"] = status.rawValue }
        if let progress { values["progress"] = progress }
        if let score { values["scoreRaw"] = Int((score * 10).rounded()) }
        let data = try await graphql("""
            mutation ($mediaId: Int, $status: MediaListStatus, $progress: Int, $scoreRaw: Int) {
              SaveMediaListEntry(mediaId: $mediaId, status: $status, progress: $progress, scoreRaw: $scoreRaw) {
                id status progress score(format: POINT_10_DECIMAL)
              }
            }
            """, values)
        guard let row = data["SaveMediaListEntry"], row != .null else { throw AnimeListFailure(status: 0, message: "AniList didn't save that.") }
        return row
    }

    static func deleteEntry(_ id: Int) async throws -> Bool {
        let data = try await graphql("mutation ($id: Int) { DeleteMediaListEntry(id: $id) { deleted } }", ["id": id])
        return data["DeleteMediaListEntry"]?["deleted"]?.bool ?? false
    }
}

private extension JSONValue {
    /// As `JSONSerialization` takes it; whole numbers stay whole, which GraphQL's Int insists on.
    var plain: Any {
        switch self {
        case .string(let text): return text
        case .number(let number): return number == number.rounded() && abs(number) < 1e15 ? Int(number) as Any : number
        case .bool(let flag): return flag
        case .array(let items): return items.map(\.plain)
        case .object(let fields): return fields.mapValues(\.plain)
        case .null: return NSNull()
        }
    }
}
