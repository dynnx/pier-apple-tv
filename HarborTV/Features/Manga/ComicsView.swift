import Observation
import SwiftUI

/// The Comics side of the Manga room, under its buttons: what is being read, what was saved, the viewer's own sources and
/// the free library.
struct ComicsShelf: View {
    let model: FreeComicsModel
    let onFocus: (MangaSummary) -> Void
    @State private var library = MangaLibraryStore.shared
    @State private var settings = AppSettings.shared
    @Environment(\.navigate) private var navigate

    private static let railLimit = 40

    var body: some View {
        let fits = Comics.sorter(.comics), saved = library.follows.filter { fits($0.id) }
        let sources = Comics.sources(.comics)
        MangaUpdatesRail(side: .comics, onFocus: onFocus)
        ContinueReadingRow(side: .comics, onFocus: onFocus)
        if !saved.isEmpty {
            MangaRail(title: "Saved comics", subtitle: "\(saved.count)", items: saved.prefix(Self.railLimit).map(MangaItem.title), onFocus: onFocus)
            if saved.count > Self.railLimit {
                Button { navigate(Route(id: "comics-saved") { MangaFollowingView(side: .comics) }) } label: { Label("All \(saved.count) saved comics", systemImage: "square.grid.2x2") }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
            }
        }
        ForEach(sources.filter { $0.canBrowse && $0.kind != .freeComics }) { ComicSourceRail(source: $0, onFocus: onFocus) }
        if settings[.mangaUsesFreeComics] {
            free
        } else if sources.isEmpty {
            StatusView(symbol: "books.vertical", title: "No comics sources", message: "Turn on Free comics under Sources, or add a source of your own.",
                       actionTitle: "Sources") { navigate(.mangaSources) }
        }
    }

    @ViewBuilder
    private var free: some View {
        RowHeader(title: MangaSource.freeComics.name, subtitle: MangaSource.freeComics.detail)
        if !model.items.isEmpty {
            MangaGrid(items: model.items, onFocus: onFocus, onAppear: model.loadMoreIfNeeded(after:))
            if model.isLoading { ProgressView().frame(maxWidth: .infinity).padding(40) }
        } else if let error = model.error {
            StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load comics", message: error, actionTitle: "Try again") { model.reload() }
        } else {
            RowSkeleton()
        }
    }
}

/// The free library, a page at a time.
@MainActor
@Observable
final class FreeComicsModel {
    private(set) var items: [MangaItem] = []
    private(set) var isLoading = false
    private(set) var error: String?
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var canPage = true

    func loadIfNeeded() { if items.isEmpty, !isLoading { reload() } }

    func reload() {
        guard !isLoading else { return }
        (page, canPage, error) = (0, true, nil)
        load()
    }

    func loadMoreIfNeeded(after item: MangaItem) {
        guard canPage, !isLoading, items.suffix(14).contains(where: { $0.id == item.id }) else { return }
        load()
    }

    private func load() {
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let next = try await MangaCatalog.browse(tag: MangaID.qualify(MangaSource.freeComics.id, ""), page: page + 1)
                let seen = Set(items.map(\.id)), fresh = next.items.map(MangaItem.title).filter { !seen.contains($0.id) }
                items += fresh
                page += 1
                canPage = next.hasNext && !fresh.isEmpty
            } catch {
                // What is here stays; the next card that appears tries again.
                if items.isEmpty { self.error = error.localizedDescription }
            }
        }
    }
}

/// What one of the viewer's own sources has. A source with nothing to show, or that doesn't answer, takes no room.
private struct ComicSourceRail: View {
    let source: MangaSource
    let onFocus: (MangaSummary) -> Void
    @State private var items: [MangaItem]?

    var body: some View {
        Group {
            if let items {
                if items.isEmpty { Color.clear.frame(height: 1) } else { MangaRail(title: source.name, items: items, onFocus: onFocus) }
            } else {
                RowSkeleton(title: source.name)
            }
        }
        .task(id: source.id) {
            guard items?.isEmpty ?? true else { return }
            let found = (try? await MangaCatalog.popular(source)) ?? []
            if !Task.isCancelled { items = found.prefix(30).map(MangaItem.title) }
        }
    }
}

/// Searches every comics source at once.
struct ComicSearchView: View {
    @State private var query = ""
    @State private var items: [MangaItem] = []
    @State private var failed: [String] = []
    @State private var searching = false
    @State private var searched = ""
    @State private var attempt = 0
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                RoomTitle(title: "Search comics", subtitle: searching && !items.isEmpty ? "Searching your sources…" : nil)
                TextField("Title", text: $query)
                    .font(.harborBody)
                    .autocorrectionDisabled()
                    .padding(.horizontal, Metrics.gutter)
                content
                if !failed.isEmpty, !items.isEmpty {
                    Text("\(failed.formatted(.list(type: .and))) did not answer.").font(.harborCaption).foregroundStyle(theme.inkMuted)
                        .padding(.horizontal, Metrics.gutter)
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task(id: "\(trimmed)#\(attempt)") { await run() }
    }

    @ViewBuilder
    private var content: some View {
        if trimmed.isEmpty {
            StatusView(symbol: "magnifyingglass", title: "Find a comic", message: "Type a title. Every comics source is asked.")
        } else if !items.isEmpty {
            MangaGrid(items: items)
        } else if searching || searched != trimmed {
            RowSkeleton()
        } else if !failed.isEmpty {
            StatusView(symbol: "wifi.exclamationmark", title: "Search failed", message: "\(failed.formatted(.list(type: .and))) did not answer.",
                       actionTitle: "Try again") { searched = ""; attempt += 1 }
        } else {
            StatusView(symbol: "tray", title: "No results", message: "No comic matched \u{201C}\(trimmed)\u{201D}.", actionTitle: "Sources") { navigate(.mangaSources) }
        }
    }

    private func run() async {
        let asked = trimmed
        guard !asked.isEmpty else { (items, failed, searched, searching) = ([], [], "", false); return }
        // Coming back from a title: the results are still right.
        if asked == searched { return }
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        (searching, items, failed) = (true, [], [])
        await Comics.search(asked) { found, missing in if asked == trimmed { (items, failed) = (found, missing) } }
        guard !Task.isCancelled else { return }
        (searched, searching) = (asked, false)
    }
}

/// Comics under the Search room's films and shows.
struct ComicResultsRail: View {
    let query: String
    @State private var items: [MangaItem] = []
    @State private var searched = ""

    var body: some View {
        Group {
            if items.isEmpty { Color.clear.frame(height: 1) } else { MangaRail(title: "Comics", items: Array(items.prefix(30))) }
        }
        .task(id: query) {
            guard query != searched else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let asked = query
            var any = false
            await Comics.search(asked) { found, _ in if asked == query { items = found; any = true } }
            guard !Task.isCancelled else { return }
            if !any { items = [] }
            searched = asked
        }
    }
}

/// "Holds: Manga, Comics or Both" on a manga source's page.
struct MangaHoldsRow: View {
    let sourceID: String

    var body: some View {
        PickerRow(symbol: "books.vertical", title: "Holds", detail: "Where its titles are: with the manga, with the comics, or with both.", options: MangaHolds.allCases,
                  selection: Binding(get: { Comics.holds(sourceID) }, set: { Comics.set($0, for: sourceID) })) { $0.title }
    }
}
