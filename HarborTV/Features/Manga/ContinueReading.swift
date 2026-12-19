import SwiftUI

/// One card of Continue reading: a chapter open in Harbor, or the next one from AniList.
enum ReadingItem: Identifiable {
    case local(MangaProgressEntry)
    case listed(AniListEntry)

    var id: String {
        switch self {
        case .local(let entry): return "l:" + entry.id
        case .listed(let entry): return "a:\(entry.id)"
        }
    }

    /// The same title under both: the one read further wins, so nothing appears twice.
    static func merge(_ local: [MangaProgressEntry], _ listed: [AniListEntry], linked: (String) -> Int?) -> [ReadingItem] {
        var local = local
        var out: [(Date, ReadingItem)] = []
        for entry in listed {
            if let i = local.firstIndex(where: { linked($0.id) == entry.id || (linked($0.id) == nil && entry.matches(title: $0.title)) }) {
                let here = local[i].chapterNumber.flatMap(Double.init) ?? 0
                guard Double(entry.progress) > here else { continue }
                local.remove(at: i)
            }
            out.append((entry.updatedAt ?? .distantPast, .listed(entry)))
        }
        out += local.map { ($0.updatedAt, .local($0)) }
        return out.sorted { $0.0 > $1.0 }.map(\.1)
    }

    @MainActor
    static func current(_ side: ReadingSide? = nil) -> [ReadingItem] {
        let lists = AniListLibrary.shared, tracking = MangaTracking.shared
        // A series read from two sources is one card, at the place read last.
        var seen = Set<String>()
        let fits = side.map(Comics.sorter)
        let local = MangaLibraryStore.shared.history.filter { (fits?($0.id) ?? true) && seen.insert(MangaTracking.shared.series($0.id)).inserted }
        return Array(merge(local, lists.isOnShelves && side != .comics ? lists.continueReading : []) { tracking.anilistID($0) }
            .prefix(MangaLibraryStore.continueReadingLimit))
    }
}

/// The Continue reading rail, for Home and the Manga room. A title in progress opens straight in the reader.
struct ContinueReadingRow: View {
    var title = "Continue reading"
    /// Only manga or only comics; nil for both.
    var side: ReadingSide? = nil
    var onFocus: ((MangaSummary) -> Void)? = nil
    @State private var opening: String?
    @Environment(\.navigate) private var navigate

    var body: some View {
        let items = ReadingItem.current(side)
        if !items.isEmpty {
            CardRow(title: title, items: items, id: \.id) { item in
                switch item {
                case .local(let entry): local(entry)
                case .listed(let entry): listed(entry)
                }
            }
        }
    }

    private func local(_ entry: MangaProgressEntry) -> some View {
        let chapter = entry.chapterNumber.map { Comics.words("Ch. \($0)", Comics.isComic(entry.id)) } ?? entry.chapterLabel
        return MangaCoverCard(manga: entry.summary, progress: entry.completed ? nil : entry.fraction,
                              badge: opening == entry.id ? "Opening…" : nil,
                              caption: entry.completed ? "\(chapter) · read" : "\(chapter) · \(entry.pageText)",
                              onFocus: onFocus, menu: {
            AnyView(Group {
                Button { navigate(.mangaTitle(entry.summary)) } label: { Label("Open title page", systemImage: "book") }
                Button(role: .destructive) {
                    MangaLibraryStore.shared.removeFromHistory(entry.id)
                    if let listed = MangaTracking.shared.entry(for: entry.id) { AniListLibrary.shared.hide(listed) }
                } label: { Label("Remove from Continue reading", systemImage: "xmark") }
            })
        }) { Task { await resume(entry) } }
    }

    private func listed(_ entry: AniListEntry) -> some View {
        MangaCoverCard(manga: entry.summary, progress: entry.fraction, caption: "Chapter \(entry.nextNumber)", onFocus: onFocus, menu: {
            AnyView(Group {
                AniListMenu(entry: entry, navigate: navigate)
                Button(role: .destructive) { AniListLibrary.shared.hide(entry) } label: { Label("Remove from Continue reading", systemImage: "xmark") }
            })
        }) { navigate(.mangaListing(entry)) }
    }

    private func resume(_ entry: MangaProgressEntry) async {
        guard opening == nil else { return }
        opening = entry.id
        defer { opening = nil }
        let manga = entry.summary
        guard let chapters = try? await MangaCatalog.chapters(entry.id),
              let point = MangaLibraryStore.shared.resumePoint(for: entry.id, in: chapters), point.chapter.externalURL == nil, point.gap == nil else {
            navigate(.mangaTitle(manga))
            return
        }
        MangaReaderWindow.shared.open(MangaReaderSession(manga: manga, chapters: chapters.filter { $0.externalURL == nil },
                                                         chapterID: point.chapter.id, page: point.page))
    }
}
