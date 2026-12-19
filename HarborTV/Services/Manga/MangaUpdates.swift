import Foundation
import Observation

/// Watches the manga being read or followed for chapters that came out since. tvOS runs nothing in the background for an
/// app like this, so it looks when the Manga room is opened.
@MainActor
@Observable
final class MangaUpdates {
    static let shared = MangaUpdates()

    struct Update: Codable, Identifiable, Hashable {
        var manga: MangaSummary
        /// The newest chapter there was before.
        var base: Double
        var chapters: [MangaChapter]
        var foundAt: Date
        var id: String { manga.id }
    }

    private struct Saved: Codable { var known: [String: Double] = [:]; var updates: [Update] = []; var checkedAt: Date? }
    private var saved = Saved()
    private(set) var isChecking = false
    @ObservationIgnored private var observer: NSObjectProtocol?

    private static let every: TimeInterval = 3 * 3600
    private var file: String { AppSettings.shared.profileFile("manga-updates") }

    private init() {
        saved = DiskCache.data.load(Saved.self, file) ?? Saved()
        observer = NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.saved = DiskCache.data.load(Saved.self, self.file) ?? Saved()
            }
        }
    }

    var checkedAt: Date? { saved.checkedAt }

    /// Titles with new chapters still to read, newest find first.
    var unread: [Update] {
        guard !saved.updates.isEmpty else { return [] }
        let ids = Set(watched.map(\.id)), library = MangaLibraryStore.shared
        return saved.updates.compactMap { update in
            guard ids.contains(update.id) else { return nil }
            var update = update
            update.chapters = update.chapters.filter { !library.isRead($0, in: update.id) }
            return update.chapters.isEmpty ? nil : update
        }
        .sorted { $0.foundAt > $1.foundAt }
    }

    /// One source per series: where it was last read, else where it was followed.
    private var watched: [MangaSummary] {
        let library = MangaLibraryStore.shared, tracking = MangaTracking.shared
        // The free comics are old and complete.
        let sources = Set(MangaCatalog.sources.map(\.id)).subtracting([FreeComicsProvider.sourceID]), recent = Date().addingTimeInterval(-150 * 86_400)
        var seen = Set<String>()
        return (library.history.filter { $0.updatedAt > recent }.map(\.summary) + library.follows)
            .filter { sources.contains($0.sourceID) && seen.insert(tracking.series($0.id)).inserted }
    }

    func dismiss(_ update: Update) {
        saved.updates.removeAll { $0.id == update.id }
        save()
    }

    func checkIfStale() async {
        if let at = saved.checkedAt, Date().timeIntervalSince(at) < Self.every { return }
        await check()
    }

    /// Asks each title's source for its chapters. A title seen for the first time only sets the mark to measure from.
    func check() async {
        guard !isChecking else { return }
        let titles = Array(watched.prefix(60)), file = file
        guard !titles.isEmpty else { return }
        isChecking = true
        defer { isChecking = false }
        var answered = 0
        for start in stride(from: 0, to: titles.count, by: 4) {
            guard !Task.isCancelled else { break }
            await withTaskGroup(of: (MangaSummary, [MangaChapter])?.self) { group in
                for manga in titles[start..<min(start + 4, titles.count)] {
                    group.addTask { (try? await MangaCatalog.chapters(manga.id, refresh: true)).map { (manga, $0) } }
                }
                for await answer in group {
                    guard let (manga, chapters) = answer, !chapters.isEmpty, file == self.file else { continue }
                    answered += 1
                    take(manga, chapters)
                }
            }
        }
        guard answered > 0, file == self.file else { return }   // offline: try again soon
        saved.checkedAt = Date()
        save()
    }

    private func take(_ manga: MangaSummary, _ chapters: [MangaChapter]) {
        guard let latest = chapters.compactMap(\.sortNumber).max() else { return }
        guard let before = saved.known[manga.id] else { saved.known[manga.id] = latest; return }
        guard latest > before else { return }
        saved.known[manga.id] = latest
        let base = saved.updates.first { $0.id == manga.id }?.base ?? before
        // Several groups can release the same chapter.
        var seen = Set<Double>()
        let fresh = chapters.filter { chapter in chapter.sortNumber.map { $0 > base && seen.insert($0).inserted } ?? false }
        saved.updates.removeAll { $0.id == manga.id }
        saved.updates.insert(Update(manga: manga, base: base, chapters: Array(fresh.suffix(60)), foundAt: Date()), at: 0)
        saved.updates = Array(saved.updates.prefix(60))
    }

    private func save() { DiskCache.data.save(file, saved) }

    #if DEBUG
    /// `HARBOR_MANGA_NEWS=2`: pretends the last two chapters of every title came out since the previous check.
    func debugForget(_ count: Int) async {
        for manga in watched {
            let numbers = Set(((try? await MangaCatalog.chapters(manga.id)) ?? []).compactMap(\.sortNumber)).sorted()
            if numbers.count > count { saved.known[manga.id] = numbers[numbers.count - count - 1] }
        }
        saved.updates = []
        saved.checkedAt = nil
    }
    #endif
}
