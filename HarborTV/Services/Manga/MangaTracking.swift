import Foundation
import Observation

/// Connects a source's manga to its AniList (and MyAnimeList) entry: finished chapters move the list forward,
/// and catalogue titles open the right title in a source.
@MainActor
@Observable
final class MangaTracking {
    static let shared = MangaTracking()

    struct Link: Codable, Hashable {
        /// nil when the viewer said this title is not on AniList.
        var anilistID: Int?
        var malID: Int?
        var title: String?
        /// Picked by hand, so a source's own id never replaces it.
        var chosen = false
        /// The entry's country of origin, which says how it is laid out.
        var country: String?
        var at = Date()
    }

    private(set) var links: [String: Link] = [:] { didSet { version += 1 } }
    /// Changes with the matches, for whoever keeps something worked out from them.
    @ObservationIgnored private(set) var version = 0
    /// Chapters finished but not yet accepted by the lists: manga id → chapter number.
    private var pending: [String: Int] = [:]
    @ObservationIgnored private var isRetrying = false
    @ObservationIgnored private var isFilling = false
    @ObservationIgnored private var pushes: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var observer: NSObjectProtocol?

    private static let linkLimit = 400

    private init() {
        reload()
        observer = NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    private func reload() {
        pushes.values.forEach { $0.cancel() }
        pushes = [:]
        links = AppSettings.shared[.mangaLinks]
        pending = AppSettings.shared[.mangaPending]
    }

    private func setLink(_ link: Link, for mangaID: String) {
        links[mangaID] = link
        if links.count > Self.linkLimit {
            // Settings have little room on tvOS. A match that wasn't made by hand is found again when it is needed.
            let spare = links.filter { !$0.value.chosen }.sorted { $0.value.at < $1.value.at }.prefix(links.count - Self.linkLimit * 3 / 4)
            for (id, _) in spare { links[id] = nil }
        }
        AppSettings.shared[.mangaLinks] = links
    }

    // MARK: Matching

    static let unsourced = "anilist-"
    /// The AniList entry a title without a source is named after.
    static func unsourced(_ mangaID: String) -> Int? { mangaID.hasPrefix(unsourced) ? Int(mangaID.dropFirst(unsourced.count)) : nil }

    /// The AniList entry of a title: matched here, or known by the device it came from.
    func anilistID(_ mangaID: String) -> Int? {
        if let link = links[mangaID], link.chosen || link.anilistID != nil { return link.anilistID }
        return Self.unsourced(mangaID) ?? MangaLibraryStore.shared.anilistID(mangaID)
    }

    func entry(for mangaID: String) -> AniListEntry? {
        anilistID(mangaID).flatMap { AniListLibrary.shared.entry($0, .manga) }
    }

    /// Chapters read according to the list, or to the same series read from another source.
    func listProgress(_ mangaID: String) -> Int? {
        guard let id = anilistID(mangaID) else { return nil }
        let entry = entry(for: mangaID)
        guard entry?.status != .repeating else { return nil }
        var done = max(entry?.progress ?? 0, (carried ?? AppSettings.shared[.mangaCarried])["a:\(id)"] ?? 0)
        for other in MangaLibraryStore.shared.history(ofSeries: "a:\(id)") where other.id != mangaID {
            let number = Int(other.chapterNumber.flatMap(Double.init) ?? 0)
            done = max(done, other.completed ? number : number - 1)
        }
        return done > 0 ? done : nil
    }

    /// How far a series was read in a source it has since been moved from, or on the paired iPhone.
    func noteRead(_ number: Int, series: String) {
        together {
            guard number > carried?[series] ?? 0 else { return }
            carried?[series] = number
        }
    }
    /// A library from elsewhere changes thousands of titles at once, and they are written once for all of them.
    func together(_ work: () -> Void) {
        if carried != nil { return work() }
        let before = AppSettings.shared[.mangaCarried]
        carried = before
        work()
        var after = carried ?? [:]
        carried = nil
        // Settings have little room on tvOS.
        if after.count > 600 { after.keys.sorted().prefix(after.count - 500).forEach { after[$0] = nil } }
        if after != before { AppSettings.shared[.mangaCarried] = after }
    }
    /// Only while `together` is at work.
    @ObservationIgnored private var carried: [String: Int]?
    /// Reading starts over: what another source had read no longer counts.
    func forgetCarried(_ series: String) {
        together { carried?[series] = nil }
    }

    func choose(_ entry: AniListEntry?, for mangaID: String) {
        setLink(Link(anilistID: entry?.id, malID: entry?.malID, title: entry?.title, chosen: true, country: entry?.country), for: mangaID)
    }

    /// MangaDex names the AniList entry itself. Other sources are matched by exact name only: a near miss would
    /// write progress to somebody else's series.
    @discardableResult
    func link(_ manga: MangaSummary) async -> Link? { try? await match(manga) }

    /// nil when AniList has nothing by that name; throws when it couldn't be asked.
    private func match(_ manga: MangaSummary) async throws -> Link? {
        // The lists have no comics, and a manga of the same name is another story.
        if Comics.isComic(manga.id) { return nil }
        if let held = links[manga.id], held.chosen || held.anilistID != nil { return held }
        let profile = AppSettings.shared.activeProfileID
        var manga = manga
        // Titles reopened from the reading history carry only a name.
        if manga.sourceID == MangaDexProvider.sourceID, manga.anilistID == nil, manga.malID == nil {
            manga = try await MangaCatalog.detail(manga.id)
        }
        var found: Link?
        if let id = manga.anilistID {
            found = Link(anilistID: id, malID: manga.malID, title: manga.title)
        } else {
            let hits = try await AniListAPI.search(manga.title, .manga)
            if let hit = hits.first(where: { manga.malID != nil ? $0.malID == manga.malID : $0.matches(title: manga.title) }) {
                found = Link(anilistID: hit.id, malID: hit.malID, title: hit.title, country: hit.country)
            } else if let mal = manga.malID {
                found = Link(anilistID: nil, malID: mal, title: manga.title)
            }
        }
        guard let found else { return nil }
        guard AppSettings.shared.activeProfileID == profile else { throw CancellationError() }
        setLink(found, for: manga.id)
        return found
    }

    /// The same series in the sources it was already read or followed in; the latest read first.
    func known(_ anilistID: Int) -> [MangaSummary] {
        let library = MangaLibraryStore.shared
        let sources = Set(Comics.sources(.manga).map(\.id))
        return (library.history.map(\.summary) + library.follows).filter { self.anilistID($0.id) == anilistID && sources.contains($0.sourceID) }
    }

    /// Ties a source's title to the AniList entry it was found for.
    func attach(_ entry: AniListEntry, to mangaID: String) {
        if var held = links[mangaID], held.chosen || held.anilistID != nil {
            guard held.anilistID == entry.id, held.country == nil, entry.country != nil else { return }
            held.country = entry.country
            return setLink(held, for: mangaID)
        }
        guard entry.id > 0 else { return }
        setLink(Link(anilistID: entry.id, malID: entry.malID, title: entry.title, country: entry.country), for: mangaID)
    }

    /// The paired iPhone's match for a title, unless there is one here.
    func adopt(_ anilistID: Int, malID: Int?, title: String, for mangaID: String) {
        if let held = links[mangaID], held.chosen || held.anilistID != nil { return }
        setLink(Link(anilistID: anilistID, malID: malID, title: title), for: mangaID)
    }

    /// One name for a series whichever source it is read from.
    func series(_ mangaID: String) -> String {
        anilistID(mangaID).map { "a:\($0)" } ?? mangaID
    }
    func country(_ mangaID: String) -> String? { links[mangaID]?.country }

    /// Titles matched by id alone don't have a country yet, and that decides which way they are read.
    func fillCountries() async {
        let ids = Array(Set(links.values.filter { $0.country == nil }.compactMap(\.anilistID)).prefix(50))
        guard !ids.isEmpty, !isFilling else { return }
        isFilling = true
        defer { isFilling = false }
        let profile = AppSettings.shared.activeProfileID
        guard let found = try? await AniListAPI.countries(of: ids), !found.isEmpty, AppSettings.shared.activeProfileID == profile else { return }
        for (id, link) in links where link.country == nil { links[id]?.country = link.anilistID.flatMap { found[$0] } }
        AppSettings.shared[.mangaLinks] = links
    }

    /// AniList's page for a source's title, when it has one.
    func listing(for manga: MangaSummary) async -> AniListEntry? {
        guard let id = await link(manga)?.anilistID else { return nil }
        return await Self.full(id)
    }

    /// Everything AniList says about a title, from the viewer's list when it is there.
    static func full(_ id: Int) async -> AniListEntry? {
        if let mine = AniListLibrary.shared.entry(id, .manga) { return mine }
        return try? await AniListAPI.media(id, .manga)
    }

    // MARK: Progress

    private var writesAniList: Bool { AniListAPI.session != nil && AppSettings.shared[.aniListMangaSyncEnabled] }
    private var writesMAL: Bool { MALAPI.session != nil && AppSettings.shared[.malMangaSyncEnabled] }

    /// A chapter was finished or marked read. Several in a row become one write, for the furthest.
    func finished(_ chapter: MangaChapter, of manga: MangaSummary) {
        guard writesAniList || writesMAL, !Comics.isComic(manga.id), let number = chapter.trackedNumber else { return }
        pending[manga.id] = max(pending[manga.id] ?? 0, number)
        AppSettings.shared[.mangaPending] = pending
        pushes[manga.id]?.cancel()
        pushes[manga.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            // From here on the write finishes even if the next chapter is marked meanwhile.
            self?.pushes[manga.id] = nil
            await self?.push(manga)
        }
    }

    private func push(_ manga: MangaSummary) async {
        guard let number = pending[manga.id] else { return }
        let profile = AppSettings.shared.activeProfileID
        let link: Link?
        do { link = try await match(manga) } catch { return }   // offline: stays queued
        func isCurrent() -> Bool { AppSettings.shared.activeProfileID == profile }
        var accepted = true
        if let id = link?.anilistID, isCurrent(), writesAniList {
            accepted = await AniListService.shared.markRead(mediaID: id, chapter: number, title: manga.title)
        }
        if let id = link?.malID, isCurrent(), writesMAL {
            accepted = await MALService.shared.markRead(malID: id, chapter: number, title: manga.title) && accepted
        }
        if accepted, isCurrent(), pending[manga.id] == number {
            pending[manga.id] = nil
            AppSettings.shared[.mangaPending] = pending
        }
    }

    /// Sends what couldn't be sent before (offline, or the service was down).
    func retryPending() async {
        guard !pending.isEmpty, writesAniList || writesMAL, !isRetrying else { return }
        isRetrying = true
        defer { isRetrying = false }
        let known = Dictionary(MangaLibraryStore.shared.history.map { ($0.id, $0.summary) }, uniquingKeysWith: { a, _ in a })
        for id in Array(pending.keys) {
            if let manga = known[id] ?? links[id].map({ MangaSummary(id: id, title: $0.title ?? "") }) { await push(manga) }
        }
    }

    func forgetPending() {
        pending = [:]
        AppSettings.shared[.mangaPending] = [:]
    }
}

extension SettingKey where Value == [String: MangaTracking.Link] {
    static let mangaLinks = SettingKey("manga.links", default: [:])
}

extension SettingKey where Value == [String: Int] {
    static let mangaPending = SettingKey("manga.pending", default: [:])
    /// Series → chapter read up to somewhere else than in the source it is read from now.
    static let mangaCarried = SettingKey("manga.carried", default: [:])
    /// Chapters finished per day ("2026-12-13"), for the last months.
    static let mangaReadingLog = SettingKey("manga.readingLog", default: [:])
}
