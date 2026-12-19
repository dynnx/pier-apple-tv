import Foundation

/// Somewhere titles are read from: MangaDex, an installed extension, a Suwayomi server, or another server of the viewer's own.
struct MangaSource: Hashable, Identifiable {
    enum Kind: Hashable { case mangaDex, extensionScript, foreign, suwayomi, ownServer(OwnServerKind), freeComics }
    let id: String
    let name: String
    let kind: Kind
    /// Its address, or who wrote it.
    var detail: String = ""

    /// Seanime's extensions can be searched but have no lists of their own.
    var canBrowse: Bool { kind != .extensionScript }
    var symbol: String {
        switch kind {
        case .mangaDex, .freeComics: return "books.vertical"
        case .extensionScript, .foreign: return "puzzlepiece.extension"
        case .suwayomi: return "server.rack"
        case .ownServer(let kind): return kind.symbol
        }
    }

    static let mangaDex = MangaSource(id: MangaDexProvider.sourceID, name: "MangaDex", kind: .mangaDex, detail: "mangadex.org")
}

/// What Harbor asks of a source, so the screens don't care which kind a title comes from. "Local" ids are the part after
/// `"<sourceID>::"`; everything returned is already qualified with it.
protocol MangaSourceProvider: Sendable {
    func tags(languages: [String], adult: Bool) async throws -> [MangaTag]
    /// One page (1-based) of a listing.
    func browse(tag: String, kind: MangaCatalog.BrowseKind, page: Int, query: String) async throws -> MangaCatalog.Page
    func feed(_ kind: MangaCatalog.BrowseKind, languages: [String], adult: Bool) async throws -> [MangaSummary]
    func searchAll(_ query: String, languages: [String], adult: Bool, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws
    func detail(local id: String) async throws -> MangaSummary?
    /// Oldest first.
    func chapters(local id: String, refresh: Bool) async throws -> [MangaChapter]
    func pages(localChapter id: String) async throws -> [MangaPageRef]
    func pushProgress(localChapter id: String, page: Int, totalPages: Int, completed: Bool) async
    func setInLibrary(local id: String, _ inLibrary: Bool) async throws
}

extension MangaSourceProvider {
    // Only the viewer's own servers keep the viewer's library and progress.
    func pushProgress(localChapter id: String, page: Int, totalPages: Int, completed: Bool) async {}
    func setInLibrary(local id: String, _ inLibrary: Bool) async throws {}
}

/// A chapter as a source lists it, before one copy of each is chosen.
struct MangaListedChapter: Sendable {
    var id: String
    var number: String?
    var title: String?
    var volume: String?
    var language: String
    var pages: Int
    var group: String?
    var groupId: String?
    var published: Date?
    var external: String?

    /// Several groups often translate the same chapter. One copy is kept so "next chapter" moves on: readable here
    /// before ones hosted elsewhere, then the group that did most of the series, then the newest upload.
    static func onePerChapter(_ rows: [MangaListedChapter]) -> [MangaListedChapter] {
        var share: [String: Int] = [:]
        for r in rows where r.external == nil { share[r.groupId ?? "", default: 0] += 1 }
        func better(_ a: MangaListedChapter, _ b: MangaListedChapter) -> Bool {
            if (a.external == nil) != (b.external == nil) { return a.external == nil }
            let x = share[a.groupId ?? ""] ?? 0, y = share[b.groupId ?? ""] ?? 0
            if x != y { return x > y }
            return (a.published ?? .distantPast) > (b.published ?? .distantPast)
        }
        var best: [String: MangaListedChapter] = [:], order: [String] = []
        for r in rows {
            let key = r.number ?? "one:" + r.id
            if let held = best[key] { if better(r, held) { best[key] = r } } else { best[key] = r; order.append(key) }
        }
        return order.compactMap { best[$0] }.enumerated().sorted { a, b in
            let x = a.element.number.flatMap(Double.init) ?? -1, y = b.element.number.flatMap(Double.init) ?? -1
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
    }
}
