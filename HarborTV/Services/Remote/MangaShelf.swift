import Foundation

/// The manga followed and read on this Apple TV, the way a paired iPhone and the Pier account are told about it. Both go
/// through here, so a title taken off or read on either side is settled the same way.
@MainActor
final class MangaShelf: LibraryShelf {
    static let shared = MangaShelf()
    private init() {}

    /// Settings have little room on tvOS.
    private static let maxRemovals = 1000
    var removals: LibraryRemovals { LibraryRemovals(AppSettings.shared[.mangaRemovals]) }
    static var now: Double { milliseconds(Date()) }
    static func milliseconds(_ date: Date?) -> Double { ((date?.timeIntervalSince1970 ?? 0) * 1000).rounded() }

    @discardableResult
    private func keep(_ new: LibraryRemovals) -> Bool {
        let new = new.kept(Self.maxRemovals, now: Self.now)
        guard new != AppSettings.shared[.mangaRemovals] else { return false }
        AppSettings.shared[.mangaRemovals] = new
        return true
    }

    private static func names(_ id: String) -> [String] { LibraryTitle.names(RemoteManga.shared(id), MangaTracking.shared.anilistID(id)) }

    /// Remembers that a title was taken off a list (or put back), so the copies elsewhere don't undo it.
    func changed(_ mangaID: String, in list: LibraryTitle.List, removed: Bool) {
        var times = removals.times
        for name in Self.names(mangaID) { times[list.rawValue + "|" + name] = removed ? Self.now : nil }
        keep(LibraryRemovals(times))
    }

    // MARK: Telling

    private static func title(_ id: String, title: String, cover: URL?, at: Date?, malID: Int? = nil) -> LibraryTitle? {
        let tracking = MangaTracking.shared, known = RemoteManga.shared(id), al = tracking.anilistID(id)
        guard known != nil || al != nil else { return nil }
        // Suwayomi covers come from the viewer's own server and can carry its password.
        let cover = cover.flatMap { (known != nil || MangaTracking.unsourced(id) != nil) && $0.scheme == "https" ? $0.absoluteString : nil }
        return LibraryTitle(id: known, anilistID: al, malID: tracking.links[id]?.malID ?? malID, title: title, cover: cover, at: milliseconds(at))
    }

    func told(_ list: LibraryTitle.List) -> [LibraryTitle] {
        let library = MangaLibraryStore.shared
        var seen = Set<String>()
        func once(_ title: LibraryTitle) -> Bool { title.names.last.map { seen.insert($0).inserted } ?? false }
        switch list {
        case .follow:
            return library.follows.compactMap { Self.title($0.id, title: $0.title, cover: $0.cover, at: $0.followedAt, malID: $0.malID) }.filter(once)
        case .reading:
            return library.history.compactMap { entry in
                guard var title = Self.title(entry.id, title: entry.title, cover: entry.cover, at: entry.updatedAt) else { return nil }
                title.reading = .init(chapterID: RemoteManga.shared(entry.chapterID), number: entry.chapterNumber, label: entry.chapterLabel,
                                      page: entry.page, pages: entry.totalPages, isDone: entry.completed)
                return title
            }.filter(once)
        }
    }

    // MARK: Taking

    func take(reading: [LibraryTitle], follows: [LibraryTitle], removals: LibraryRemovals, now: Double) {
        _ = takeIn(reading: reading, follows: follows, removals: removals, now: now)
    }

    /// Whether anything here changed.
    func takeIn(reading: [LibraryTitle], follows: [LibraryTitle], removals: LibraryRemovals, now: Double) -> Bool {
        let library = MangaLibraryStore.shared, tracking = MangaTracking.shared
        var history = LibraryIndex(library.history.filter { !removals.isGone(.reading, Self.names($0.id), at: Self.milliseconds($0.updatedAt)) }) { Self.names($0.id) }
        var followed = LibraryIndex(library.follows.filter { !removals.isGone(.follow, Self.names($0.id), at: Self.milliseconds($0.followedAt)) }) { Self.names($0.id) }
        var read: [(mangaID: String, chapterID: String)] = []

        /// The id to keep the title under here: its own when this Apple TV has the source, else its AniList entry, whose
        /// page finds it in the sources there are.
        func place(_ title: LibraryTitle) -> (id: String, isSourced: Bool)? {
            if let id = RemoteManga.local(title.id), RemoteManga.hasSource(id) { return (id, true) }
            return title.anilistID.map { (MangaTracking.unsourced + "\($0)", false) }
        }
        var isNew = false
        tracking.together {
            for title in reading {
                let at = min(title.at, now), held = history.held(title.names)
                // Half a second either way is the same moment, rounded.
                guard let r = title.reading, !removals.isGone(.reading, title.names, at: at),
                      !held.contains(where: { Self.milliseconds($0.updatedAt) + 500 >= at }), let home = place(title) else { continue }
                var entry = MangaProgressEntry(id: home.id, title: title.title, cover: title.cover.flatMap(URL.init(string:)) ?? held.lazy.compactMap(\.cover).first,
                                               chapterID: home.isSourced ? RemoteManga.local(r.chapterID) ?? "" : "", chapterNumber: r.number, chapterLabel: r.label,
                                               page: r.page, totalPages: r.pages, updatedAt: Date(timeIntervalSince1970: at / 1000), completed: r.isDone)
                entry.anilistID = title.anilistID
                history.remove(title.names)
                history.add(entry, names: title.names)
                if r.isDone, !entry.chapterID.isEmpty { read.append((home.id, entry.chapterID)) }
                // One without a source counts by itself, whichever source it is opened from.
                if home.isSourced, let al = title.anilistID, let n = r.number.flatMap(Double.init) { tracking.noteRead(r.isDone ? Int(n) : Int(n) - 1, series: "a:\(al)") }
            }
            for title in follows {
                let at = min(title.at, now)
                guard !removals.isGone(.follow, title.names, at: at), !followed.has(title.names), let home = place(title) else { continue }
                var manga = MangaSummary(id: home.id, title: title.title, cover: title.cover.flatMap(URL.init(string:)))
                (manga.anilistID, manga.malID, manga.followedAt) = (title.anilistID, title.malID, Date(timeIntervalSince1970: at / 1000))
                followed.add(manga, names: title.names)
            }
            isNew = library.adopt(history: history.all, follows: followed.all, read: read)
        }
        return keep(removals) || isNew
    }
}
