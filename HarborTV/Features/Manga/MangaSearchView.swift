import SwiftUI

/// Searches every manga: AniList's catalogue and all the viewer's sources, as one list.
struct MangaSearchView: View {
    @State private var query = ""
    @State private var items: [MangaItem] = []
    @State private var searching = false
    @State private var failure: String?
    @State private var searched = ""
    @State private var attempt = 0

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                RoomTitle(title: "Search manga", subtitle: searching && !items.isEmpty ? "Searching your sources…" : nil)
                TextField("Title", text: $query)
                    .font(.harborBody)
                    .autocorrectionDisabled()
                    .padding(.horizontal, Metrics.gutter)
                content
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task(id: "\(trimmed)#\(attempt)") { await run() }
    }

    @ViewBuilder
    private var content: some View {
        if trimmed.isEmpty {
            StatusView(symbol: "magnifyingglass", title: "Find a manga", message: "Type a title. Open one to see which of your sources have it.")
        } else if !items.isEmpty {
            MangaGrid(items: items)
        } else if let failure {
            StatusView(symbol: "wifi.exclamationmark", title: "Search failed", message: failure, actionTitle: "Try again") { attempt += 1 }
        } else if searching || searched != trimmed {
            RowSkeleton()
        } else {
            StatusView(symbol: "tray", title: "No results", message: "No title matched \u{201C}\(trimmed)\u{201D}. Try its original name.")
        }
    }

    private func run() async {
        let asked = trimmed
        guard !asked.isEmpty else { items = []; searched = ""; searching = false; failure = nil; return }
        // Coming back from a title: the results are still right.
        if asked == searched, failure == nil { return }
        // Every search asks each source, so wait for a pause in typing.
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        searching = true
        failure = nil
        items = []
        do { try await MangaDirectory.search(asked) { if asked == trimmed { items = $0 } } } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
        guard !Task.isCancelled else { return }
        searched = asked
        searching = false
    }
}

/// Manga under the Search room's films and shows.
struct MangaResultsRail: View {
    let query: String
    @State private var items: [MangaItem] = []
    @State private var searched = ""

    var body: some View {
        Group {
            if items.isEmpty { Color.clear.frame(height: 1) } else { MangaRail(title: "Manga", items: Array(items.prefix(30))) }
        }
        .task(id: query) {
            guard query != searched else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let asked = query
            do {
                try await MangaDirectory.search(asked) { if asked == query { items = $0 } }
                searched = asked
            } catch { if !Task.isCancelled { items = [] } }
        }
    }
}

extension Route {
    /// Looks for a title in every source by a name that can be changed.
    static func mangaByName(_ title: String, side: ReadingSide = .manga) -> Route { Route(id: "\(side.rawValue)-name:\(title)") { MangaByNameView(title: title, side: side) } }
}

/// Every source searched by a name of the viewer's choosing, for titles filed under an unusual one.
struct MangaByNameView: View {
    @State var title: String
    var side = ReadingSide.manga

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                RoomTitle(title: "Search by name", subtitle: side == .comics ? nil : "Your place on AniList and MyAnimeList carries over. Chapters marked as read only on this Apple TV don't.")
                TextField("Title", text: $title)
                    .font(.harborBody)
                    .autocorrectionDisabled()
                    .padding(.horizontal, Metrics.gutter)
                ForEach(Comics.sources(side)) { MangaSourceSearchRail(query: title, source: $0) }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
    }
}

/// What one source answers to a search, said in words when that is nothing.
private struct MangaSourceSearchRail: View {
    let query: String
    let source: MangaSource
    @State private var items: [MangaSummary] = []
    @State private var status: String? = "Searching…"
    @State private var searched = ""
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if !items.isEmpty {
                MangaRail(title: source.name, items: items.map(MangaItem.title))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    RowHeader(title: source.name)
                    Text(status ?? "").font(.harborCaption).foregroundStyle(theme.inkMuted).padding(.horizontal, Metrics.gutter)
                }
            }
        }
        .task(id: query) { await run() }
    }

    private func run() async {
        let asked = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard asked != searched else { return }
        guard !asked.isEmpty else { items = []; status = nil; searched = ""; return }
        if items.isEmpty { status = "Searching…" }
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        let hits = MangaChunkCollector()
        var failure: String?
        do {
            try await MangaCatalog.search(asked, in: source) { chunk in
                await hits.add(chunk)
                let all = await hits.items
                await MainActor.run { if asked == query.trimmingCharacters(in: .whitespacesAndNewlines) { items = Array(all.prefix(24)) } }
            }
        } catch { failure = error.localizedDescription }
        guard !Task.isCancelled else { return }
        searched = asked
        if await hits.items.isEmpty { items = []; status = failure ?? "Nothing by that name." }
    }
}
