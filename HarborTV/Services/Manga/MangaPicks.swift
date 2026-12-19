import Foundation
import Observation

/// "Picked for you": what readers of the same titles also liked.
@MainActor
@Observable
final class MangaPicks {
    static let shared = MangaPicks()

    private struct Saved: Codable { var from: [Int]; var entries: [AniListEntry] }
    private var all: [AniListEntry] = []
    @ObservationIgnored private var from: [Int] = []
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var observer: NSObjectProtocol?

    private var file: String { AppSettings.shared.profileFile("manga-picks") + (ParentalGate.includeAdult ? "-all" : "") }

    private init() {
        restore()
        observer = NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restore() }
        }
    }

    private func restore() {
        let saved = DiskCache.data.load(Saved.self, file, maxAge: 3 * 86_400)
        all = saved?.entries ?? []
        from = saved?.from ?? []
    }

    /// Without what has been started, listed or followed since.
    var entries: [AniListEntry] {
        guard !all.isEmpty else { return [] }
        let taken = Self.taken
        return all.filter { !taken.contains($0.id) }
    }

    private static func listed(_ ids: [String]) -> [Int] {
        ids.compactMap(MangaTracking.shared.anilistID)
    }

    private static var taken: Set<Int> {
        let library = MangaLibraryStore.shared
        return Set(listed(library.history.map(\.id) + library.follows.map(\.id)) + library.follows.compactMap(\.anilistID) + AniListLibrary.shared.manga.map(\.id))
    }

    /// The titles to go by: what was read last, what is followed, then what the AniList scores say was liked.
    private static var seeds: [Int] {
        let library = MangaLibraryStore.shared
        let liked = AniListLibrary.shared.manga.filter { $0.status != .dropped && ($0.score >= 7 || $0.status == .current) }.sorted { $0.score > $1.score }
        var seen = Set<Int>()
        let followed = library.follows.prefix(6).compactMap { MangaTracking.shared.anilistID($0.id) }
        return Array((listed(library.history.prefix(6).map(\.id)) + followed + liked.prefix(6).map(\.id)).filter { seen.insert($0).inserted }.prefix(10))
    }

    func refresh() async {
        let seeds = Self.seeds
        guard !seeds.isEmpty else { all = []; return }
        guard !isLoading, Set(seeds) != Set(from) || all.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        let file = file
        guard let found = try? await AniListAPI.recommended(from: seeds, leavingOut: Self.taken), file == self.file else { return }
        all = Array(found.prefix(40))
        from = seeds
        DiskCache.data.save(file, Saved(from: seeds, entries: all))
    }
}
