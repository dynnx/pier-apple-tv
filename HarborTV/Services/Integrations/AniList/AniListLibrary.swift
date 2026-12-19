import Foundation
import Observation

/// The signed-in viewer's AniList anime and manga lists. The last copy is kept so Home has them at launch.
@MainActor
@Observable
final class AniListLibrary {
    static let shared = AniListLibrary()

    private(set) var anime: [AniListEntry] = []
    private(set) var manga: [AniListEntry] = []
    private(set) var lastSync: Date?
    private(set) var isSyncing = false
    private(set) var failure: String?

    private struct Saved: Codable { var userID: Int; var at: Date; var anime: [AniListEntry]; var manga: [AniListEntry] }
    private var file: String { AppSettings.shared.profileFile("anilist-lists") }
    @ObservationIgnored private var running: Task<Void, Never>?
    /// The account the lists in memory belong to.
    @ObservationIgnored private var owner: Int?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        restore()
        for name in [Notification.Name.harborProfileChanged, .harborTrackersChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.accountChanged(profile: name == .harborProfileChanged) }
            })
        }
    }

    var isActive: Bool { AniListService.shared.isConnected }
    /// The lists' shelves belong on Home and in the rooms.
    var isOnShelves: Bool { isActive && AppSettings.shared[.aniListOnHome] && !ParentalGate.isActive }

    private func restore() {
        anime = []; manga = []; lastSync = nil; failure = nil
        owner = AniListAPI.session?.userID
        if let owner, let saved = DiskCache.data.load(Saved.self, file), saved.userID == owner {
            anime = saved.anime; manga = saved.manga; lastSync = saved.at
        }
    }

    private func accountChanged(profile: Bool) {
        guard profile || AniListAPI.session?.userID != owner else { return }
        running?.cancel()
        running = nil
        let signedOut = !profile && AniListAPI.session == nil
        restore()
        if signedOut {
            AppSettings.shared[.aniListHidden] = [:]
            DiskCache.data.remove(file)
        }
        Task { await refreshIfStale() }
    }

    // MARK: Reading the lists

    func refreshIfStale(after seconds: TimeInterval = 300) async {
        await MangaTracking.shared.retryPending()     // MyAnimeList may be linked on its own
        Task { await MangaTracking.shared.fillCountries() }
        guard AniListAPI.session != nil else { return }
        if let lastSync, Date().timeIntervalSince(lastSync) < seconds { return }
        await refresh()
    }

    func refresh() async {
        if let running { return await running.value }
        let task = Task { await load() }
        running = task
        await task.value
        if running == task { running = nil }
    }

    private func load() async {
        guard let session = AniListAPI.session else { return }
        let profile = AppSettings.shared.activeProfileID
        func isCurrent() -> Bool {
            !Task.isCancelled && AppSettings.shared.activeProfileID == profile && AniListAPI.session?.userID == session.userID
        }
        isSyncing = true
        defer { isSyncing = false }
        // Reading done offline goes up first, so the lists that come back already include it.
        await MangaTracking.shared.retryPending()
        do {
            var lists = try await AniListAPI.lists(userID: session.userID)
            guard isCurrent() else { return }
            // Harbor's library keeps anime by Kitsu id: known ones are carried over, the rest looked up for what is being watched.
            let held = Dictionary(anime.compactMap { e in e.kitsuID.map { (e.id, $0) } }, uniquingKeysWith: { a, _ in a })
            for i in lists.anime.indices { lists.anime[i].kitsuID = held[lists.anime[i].id] }
            publish(lists)
            let open = lists.anime.filter { $0.kitsuID == nil && ($0.status == .current || $0.status == .repeating) }.compactMap(\.malID)
            let found = open.isEmpty ? [:] : await AnimeIDMapper.shared.kitsuIDs(forMAL: open)
            guard isCurrent(), !found.isEmpty else { return }
            for i in anime.indices where anime[i].kitsuID == nil { anime[i].kitsuID = anime[i].malID.flatMap { found[$0] } }
            save()
        } catch is CancellationError {
        } catch {
            if isCurrent() { failure = (error as? AnimeListFailure)?.message ?? error.localizedDescription }
        }
    }

    private func publish(_ lists: (anime: [AniListEntry], manga: [AniListEntry])) {
        anime = lists.anime
        manga = lists.manga
        lastSync = Date()
        failure = nil
        save()
    }

    private func save() {
        guard let owner = AniListAPI.session?.userID else { return }
        self.owner = owner
        DiskCache.data.save(file, Saved(userID: owner, at: lastSync ?? Date(), anime: anime, manga: manga))
    }

    // MARK: Shelves

    func entry(_ id: Int, _ kind: AniListEntry.Kind) -> AniListEntry? { (kind == .anime ? anime : manga).first { $0.id == id } }

    func entries(_ kind: AniListEntry.Kind, _ status: AniListStatus) -> [AniListEntry] {
        (kind == .anime ? anime : manga).filter { $0.status == status }
    }

    private func inProgress(_ list: [AniListEntry]) -> [AniListEntry] {
        let hidden = AppSettings.shared[.aniListHidden]
        return list.filter { ($0.status == .current || $0.status == .repeating) && $0.isReady && hidden["\($0.id)"] != $0.progress }
    }
    /// Watching, with an episode out that hasn't been seen.
    var continueWatching: [AniListEntry] { inProgress(anime) }
    var continueReading: [AniListEntry] { inProgress(manga) }
    /// Watching and caught up (or not started airing): when the next one lands.
    var upcoming: [AniListEntry] {
        anime.filter { [.current, .repeating, .planning].contains($0.status) && ($0.nextAirsAt ?? .distantPast) > Date() }
            .filter { $0.status != .planning || $0.nextEpisode == 1 }
            .sorted { ($0.nextAirsAt ?? .distantFuture) < ($1.nextAirsAt ?? .distantFuture) }
    }

    /// Takes a title off the Continue rows until its progress moves.
    func hide(_ entry: AniListEntry) { AppSettings.shared[.aniListHidden]["\(entry.id)"] = entry.progress }

    /// The list entry behind an anime title.
    func anime(for item: MediaItem) -> AniListEntry? {
        guard item.isAnimeID else { return nil }
        return anime.first { $0.catalogIDs.contains(item.id) || (item.malID != nil && $0.malID == item.malID) }
    }

    // MARK: Changing entries

    /// Writes to AniList, then mirrors the answer here. Returns nil when it failed.
    @discardableResult
    func update(_ entry: AniListEntry, status: AniListStatus? = nil, progress: Int? = nil, score: Double? = nil) async -> AniListEntry? {
        let account = AniListAPI.session?.userID
        do {
            let row = try await AniListAPI.saveEntry(mediaID: entry.id, status: status, progress: progress, score: score)
            var next = self.entry(entry.id, entry.kind) ?? entry
            if let status { next.status = status }
            if let progress { next.progress = progress }
            if let score { next.score = score }
            AniListAPI.apply(row, to: &next)
            next.updatedAt = Date()
            guard AniListAPI.session?.userID == account else { return next }
            put(next)
            failure = nil
            return next
        } catch {
            failure = (error as? AnimeListFailure)?.message ?? error.localizedDescription
            return nil
        }
    }

    /// Moves progress one step; the last episode or chapter completes the title.
    @discardableResult
    func advance(_ entry: AniListEntry) async -> AniListEntry? {
        let next = entry.nextNumber
        let done = (entry.total ?? 0) > 0 && next >= (entry.total ?? 0)
        return await update(entry, status: done ? .completed : (entry.status == .repeating ? .repeating : .current), progress: next)
    }

    func remove(_ entry: AniListEntry) async -> Bool {
        let account = AniListAPI.session?.userID
        guard let entryID = entry.entryID, (try? await AniListAPI.deleteEntry(entryID)) == true else {
            failure = "AniList didn't remove it. Try again."
            return false
        }
        guard AniListAPI.session?.userID == account else { return true }
        if entry.kind == .anime { anime.removeAll { $0.id == entry.id } } else { manga.removeAll { $0.id == entry.id } }
        save()
        return true
    }

    private func put(_ entry: AniListEntry) {
        if entry.kind == .anime { anime.removeAll { $0.id == entry.id }; anime.insert(entry, at: 0) }
        else { manga.removeAll { $0.id == entry.id }; manga.insert(entry, at: 0) }
        save()
    }

    /// Keeps the lists here in step with a write that just succeeded.
    func mirror(_ id: Int, _ kind: AniListEntry.Kind, progress: Int, status: AniListStatus) {
        guard var entry = entry(id, kind) else {
            Task { await refresh() }
            return
        }
        entry.progress = progress
        entry.status = status
        entry.updatedAt = Date()
        put(entry)
    }
}
