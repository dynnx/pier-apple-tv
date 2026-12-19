import SwiftUI

// Rows somebody added to Home themselves ("Add Source"): folders whose titles come from an addon's catalog, TMDB or a Trakt
// list. The JSON, what is accepted and what a filter means are the desktop's (`custom-sources.ts`). It is kept as it came,
// so a part this app doesn't know survives.

extension SettingKey where Value == String {
    /// The added rows, as a JSON list in the order they were added.
    static let homeSources = SettingKey("home.sources", default: "[]")
}

struct HomeSource: Identifiable {
    let id: String
    let title: String
    let folders: [HomeSourceFolder]
    let raw: LinkValue

    /// The row's name on Home, the same on every device.
    var rowID: String { HomeSources.rowPrefix + id }

    /// Nil for anything the desktop wouldn't take either.
    init?(_ raw: LinkValue) {
        guard let id = raw["id"]?.string, !id.isEmpty, let title = raw["title"]?.string, let list = raw["folders"]?.array, !list.isEmpty else { return nil }
        let folders = list.compactMap { HomeSourceFolder($0) }
        guard folders.count == list.count else { return nil }
        (self.id, self.title, self.folders, self.raw) = (id, title, folders, raw)
    }
}

struct HomeSourceFolder: Identifiable {
    let id: String
    let title: String
    let cover: URL?
    let emoji: String?
    let isPoster: Bool
    let hidesTitle: Bool
    let isGrid: Bool
    let feeds: [HomeSourceFeed]

    init?(_ raw: LinkValue) {
        guard let id = raw["id"]?.string, let title = raw["title"]?.string, let shape = raw["tileShape"]?.string, shape == "LANDSCAPE" || shape == "POSTER" else { return nil }
        let catalogs = raw["catalogSources"]?.array ?? [], natives = raw["sources"]?.array ?? []
        guard !catalogs.isEmpty || !natives.isEmpty else { return nil }
        let feeds = catalogs.compactMap { HomeSourceFeed(catalog: $0) } + natives.compactMap { HomeSourceFeed(native: $0, folder: title) }
        guard feeds.count == catalogs.count + natives.count else { return nil }
        self.id = id
        self.title = title
        cover = raw["coverImageUrl"]?.string?.nilIfEmpty.flatMap { URL(string: $0) }
        emoji = raw["coverEmoji"]?.string?.nilIfEmpty
        isPoster = shape == "POSTER"
        hidesTitle = raw["hideTitle"]?.bool ?? false
        isGrid = raw["layout"]?.string == "GRID"
        self.feeds = feeds
    }

    var size: CGSize { isPoster ? Metrics.posterSize : Studio.wideSize }
}

/// One place a folder's titles come from.
struct HomeSourceFeed {
    enum Place: Equatable {
        case catalog(addon: String, type: String, id: String)
        case discover(TMDBKind, [String: String])
        case collection(Int)
        case traktList(String)
        case unknown(String)
    }
    let title: String
    let place: Place

    init?(catalog raw: LinkValue) {
        guard let addon = raw["addonId"]?.string, let type = raw["type"]?.string, let id = raw["catalogId"]?.string else { return nil }
        title = id
        place = .catalog(addon: addon, type: type, id: id)
    }

    init?(native raw: LinkValue, folder: String) {
        guard let provider = raw["provider"]?.string, let media = raw["mediaType"]?.string else { return nil }
        title = raw["title"]?.string?.nilIfEmpty ?? folder
        func number(_ name: String) -> String? { Self.text(raw[name])?.nilIfEmpty }
        switch provider.lowercased() {
        case "trakt":
            place = number("traktListId").map(Place.traktList) ?? .unknown(provider)
        case "tmdb":
            if raw["tmdbSourceType"]?.string == "COLLECTION" {
                place = number("tmdbId").flatMap(Int.init).map(Place.collection) ?? .unknown(provider)
            } else {
                place = .discover(media == "TV" ? .tv : .movie, Self.parameters(raw))
            }
        default: place = .unknown(provider)
        }
    }

    private static func text(_ value: LinkValue?) -> String? {
        switch value {
        case .string(let text): text
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let on): on ? "true" : "false"
        default: nil
        }
    }

    /// What TMDB is asked, without the page.
    static func parameters(_ raw: LinkValue) -> [String: String] {
        var out: [String: String] = [:]
        if let sort = raw["sortBy"]?.string?.nilIfEmpty { out["sort_by"] = sort }
        for (name, value) in raw["filters"]?.object ?? [:] {
            guard let value = text(value) else { continue }
            switch name {
            case "year": out[raw["mediaType"]?.string == "TV" ? "first_air_date_year" : "primary_release_year"] = value
            case "voteCountGte": out["vote_count.gte"] = value
            case "voteAverageGte": out["vote_average.gte"] = value
            default: out[name.reduce(into: "") { $0 += $1.isUppercase ? "_" + $1.lowercased() : String($1) }] = value
            }
        }
        if raw["tmdbSourceType"]?.string == "COMPANY", let id = text(raw["tmdbId"])?.nilIfEmpty { out["with_companies"] = id }
        return out
    }

    /// An addon's list under the addon's own name for it, not its id.
    @MainActor
    var name: String {
        guard case .catalog(let addonID, let type, let id) = place,
              let found = AddonStore.shared.addons.first(where: { $0.manifest.id == addonID })?.manifest.catalogs?.first(where: { $0.type == type && $0.id == id })
        else { return title }
        return found.name?.nilIfEmpty ?? title
    }

    /// Films or shows, to tell two lists with one name apart.
    private var kind: String? {
        guard case .catalog(_, let type, _) = place else { return nil }
        return switch type { case "movie": "Movies"; case "series": "Series"; default: nil }
    }

    @MainActor
    func name(among all: [HomeSourceFeed]) -> String {
        guard all.filter({ $0.name == name }).count > 1, let kind else { return name }
        return "\(name): \(kind)"
    }

    /// Why nothing can come from here on this Apple TV right now.
    @MainActor
    var problem: String? {
        switch place {
        case .catalog(let addon, _, _): AddonStore.shared.addons.contains { $0.manifest.id == addon } ? nil : "Addon not installed"
        case .discover, .collection: MetadataService.hasTMDB ? nil : "Needs a TMDB key. Add yours in Settings."
        case .traktList: nil
        case .unknown(let provider): "\"\(provider)\" can't be shown here"
        }
    }

    @MainActor
    func load(page: Int) async throws -> [MediaItem] {
        var items: [MediaItem] = []
        switch place {
        case .catalog(let addonID, let type, let id):
            guard let addon = AddonStore.shared.addons.first(where: { $0.manifest.id == addonID }) else { return [] }
            let catalog = addon.manifest.catalogs?.first { $0.type == type && $0.id == id } ?? AddonCatalog(type: type, id: id)
            // Addons page by how many titles came before, and each has a page size of its own.
            let name = "\(addonID)|\(type)|\(id)", skip = page == 1 ? 0 : Self.offsets[name]?[page]
            guard let skip, page == 1 || catalog.supportsSkip else { return [] }
            items = try await AddonClient.catalog(addon: addon, catalog: catalog, skip: skip)
            Self.offsets[name, default: [:]][page + 1] = skip + items.count
        case .discover(let kind, let parameters):
            var query = TMDBDiscoverQuery()
            query.extra = parameters
            query.extra["page"] = String(page)
            items = try await TMDBClient.shared.discover(kind, query).items
        case .collection(let id):
            items = page == 1 ? try await TMDBClient.shared.collection(id: id).parts : []
        case .traktList(let id):
            items = try await TraktService.titles(onList: id, page: page)
        case .unknown: break
        }
        return ParentalGate.visible(items)
    }

    @MainActor private static var offsets: [String: [Int: Int]] = [:]
}

private extension TraktService {
    /// Any public list, signed in to Trakt or not.
    static func titles(onList id: String, page: Int) async throws -> [MediaItem] {
        guard let name = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_"))) else { return [] }
        let rows = try await TraktAPI.json("/lists/\(name)/items/movies,shows?page=\(page)&limit=20", authed: TraktAPI.session != nil).array ?? []
        return await hydrate(rows.compactMap { row in
            switch row["type"]?.string {
            case "movie": TraktTitle(kind: .movie, node: row["movie"])
            case "show": TraktTitle(kind: .show, node: row["show"])
            default: nil
            }
        }, limit: nil)
    }
}

// MARK: - The saved rows

enum HomeSources {
    static let rowPrefix = "source-"

    static func isSource(_ rowID: String) -> Bool { rowID.hasPrefix(rowPrefix) }

    static var all: [HomeSource] { read(AppSettings.shared[.homeSources]) }

    static func read(_ text: String) -> [HomeSource] {
        guard text != "[]" else { return [] }
        return parse(text)
    }

    /// The rows in a pasted text or an answer: a list of them, or a single one. What isn't a row is left out.
    static func parse(_ text: String) -> [HomeSource] {
        // A phone's keyboard makes typed quotes curly.
        guard let value = LinkValue(data: Data(text.utf8))
            ?? LinkValue(data: Data(text.replacingOccurrences(of: "[\u{201C}\u{201D}\u{201E}]", with: "\"", options: .regularExpression).utf8)) else { return [] }
        return (value.array ?? [value]).compactMap { HomeSource($0) }
    }

    /// A row with a known id replaces that one.
    static func add(_ rows: [HomeSource]) {
        var list = all.map(\.raw)
        for row in rows {
            if let at = list.firstIndex(where: { $0["id"]?.string == row.id }) { list[at] = row.raw } else { list.append(row.raw) }
        }
        save(list)
    }

    static func remove(_ id: String) { save(all.map(\.raw).filter { $0["id"]?.string != id }) }

    static func setGrid(_ on: Bool, folder: String, of source: String) {
        save(all.map { row in
            guard row.id == source, var fields = row.raw.object, let folders = fields["folders"]?.array else { return row.raw }
            fields["folders"] = .array(folders.map { item in
                guard var folderFields = item.object, folderFields["id"]?.string == folder else { return item }
                folderFields["layout"] = .string(on ? "GRID" : "CLASSIC")
                return .object(folderFields)
            })
            return .object(fields)
        })
    }

    private static func save(_ rows: [LinkValue]) {
        let text = String(decoding: LinkValue.array(rows).data, as: UTF8.self)
        if AppSettings.shared[.homeSources] != text { AppSettings.shared[.homeSources] = text }
    }

    // MARK: Sync

    static let family = "key|home|source|"

    static var syncValues: [String: LinkValue] {
        Dictionary(all.map { (family + $0.id, $0.raw) }) { a, _ in a }
    }

    /// Rows from another device. One this app can't read is left alone, and so is everything else.
    static func applySynced(_ changes: [String: LinkValue]) {
        var list = all.map(\.raw)
        for (key, value) in changes.sorted(by: { $0.key < $1.key }) {
            let id = String(key.dropFirst(family.count)), at = list.firstIndex { $0["id"]?.string == id }
            if value.isNull {
                if let at { list.remove(at: at) }
            } else if let row = HomeSource(value), row.id == id {
                if let at { list[at] = value } else { list.append(value) }
            }
        }
        save(list)
    }

    // MARK: Adding

    enum Problem: LocalizedError {
        case empty, fetch, format
        var errorDescription: String? {
            switch self {
            case .empty: "Enter a link or paste the JSON first."
            case .fetch: "Nothing came back from that link."
            case .format: "That isn't a source Pier can read."
            }
        }
    }

    /// `text` is a link to the JSON or the JSON itself.
    static func find(_ text: String) async throws -> [HomeSource] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Problem.empty }
        var json = text
        if !text.hasPrefix("{"), !text.hasPrefix("[") {
            let link = text.contains("://") ? text : "https://" + text
            guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
                  let data = try? await HTTP.data(url, timeout: 15) else { throw Problem.fetch }
            json = String(decoding: data, as: UTF8.self)
        }
        let rows = parse(json)
        guard !rows.isEmpty else { throw Problem.format }
        return rows
    }
}

// MARK: - The row

/// An added row: its folders as cards.
struct HomeSourceRow: View {
    let source: HomeSource
    var title: String?
    @Environment(\.navigate) private var navigate

    var body: some View {
        CardRow(title: title ?? HomeLayout.name(source.rowID) ?? source.title, items: source.folders, id: \.id) { folder in
            HomeSourceCard(folder: folder) { navigate(HomeSourcePage.route(folder, of: source)) }
        }
    }
}

private struct HomeSourceCard: View {
    let folder: HomeSourceFolder
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                if folder.cover == nil, let emoji = folder.emoji {
                    theme.elevated.overlay { Text(emoji).font(.system(size: 96)) }.frame(width: folder.size.width, height: folder.size.height)
                } else {
                    StudioArt(title: folder.title, image: folder.cover, size: folder.size)
                }
            }
            .buttonStyle(StudioCardStyle())
            .accessibilityLabel(folder.title)
            if !folder.hidesTitle, folder.cover != nil || folder.emoji != nil { StudioCardText(title: folder.title, width: folder.size.width) }
        }
    }
}

// MARK: - A folder

/// What is in a folder: one grid for a single source, else a row for each, or tabs over a grid.
struct HomeSourcePage: View {
    let folder: HomeSourceFolder
    let sourceID: String
    @State private var grid: Bool
    @State private var tab = 0
    @Environment(\.theme) private var theme

    static func route(_ folder: HomeSourceFolder, of source: HomeSource) -> Route {
        Route(id: "home-source:\(source.id):\(folder.id)") { HomeSourcePage(folder: folder, sourceID: source.id) }
    }

    private init(folder: HomeSourceFolder, sourceID: String) {
        self.folder = folder; self.sourceID = sourceID
        _grid = State(initialValue: folder.isGrid)
    }

    var body: some View {
        if folder.feeds.count == 1 {
            if let problem = folder.feeds[0].problem {
                VStack(spacing: 0) {
                    StudioPageHeader(title: folder.title) {}.padding(.top, 60)
                    StatusView(symbol: "tray", title: problem).focusable()
                    Spacer(minLength: 0)
                }
            } else {
                MediaGridScreen(spec: spec(0, title: folder.title))
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    StudioPageHeader(title: folder.title) {
                        StudioSegments(options: [(false, "Rows"), (true, "Grid")], selection: Binding(get: { grid }, set: {
                            grid = $0
                            HomeSources.setGrid($0, folder: folder.id, of: sourceID)
                        }))
                    }
                    .frame(maxWidth: .infinity)
                    .focusSection()
                    if grid {
                        StudioTabs(options: folder.feeds.indices.map { ($0, folder.feeds[$0].name(among: folder.feeds)) }, selection: $tab)
                        HomeSourceGrid(feed: folder.feeds[min(tab, folder.feeds.count - 1)]).id(tab)
                    } else {
                        ForEach(folder.feeds.indices, id: \.self) { index in
                            HomeSourceFeedRow(feed: folder.feeds[index], name: folder.feeds[index].name(among: folder.feeds),
                                              seeAll: spec(index, title: folder.feeds[index].name(among: folder.feeds)))
                        }
                    }
                }
                .padding(.top, 60)
                .padding(.bottom, 80)
            }
        }
    }

    private func spec(_ index: Int, title: String) -> GridSpec {
        let feed = folder.feeds[index]
        return GridSpec(id: "home-source:\(sourceID):\(folder.id):\(index)", title: title) { try await feed.load(page: $0) }
    }
}

private struct HomeSourceFeedRow: View {
    let feed: HomeSourceFeed
    let name: String
    let seeAll: GridSpec
    @State private var items: Loadable<[MediaItem]> = .idle
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if let problem = feed.problem {
                line(problem)
            } else {
                switch items {
                case .idle, .loading: RowSkeleton(title: name, style: .poster)
                case .failed: line("Couldn't load this.")
                case .loaded(let titles):
                    if titles.isEmpty {
                        line("Nothing here yet")
                    } else {
                        MediaRow(title: name, items: Array(titles.prefix(40)), seeAll: seeAll, onSelect: { navigate(.detail($0)) })
                    }
                }
            }
        }
        .task {
            guard items.value == nil, feed.problem == nil else { return }
            items = .loading
            do { items = .loaded(try await feed.load(page: 1)) } catch { items = .failed(error.localizedDescription) }
        }
    }

    private func line(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            RowHeader(title: name)
            Text(text).font(.harborCaption).foregroundStyle(theme.quietInk).padding(.horizontal, Metrics.gutter)
        }
    }
}

private struct HomeSourceGrid: View {
    let feed: HomeSourceFeed
    @State private var items: [MediaItem] = []
    @State private var page = 0
    @State private var loading = false
    @State private var finished = false
    @Environment(\.navigate) private var navigate

    var body: some View {
        if let problem = feed.problem {
            StatusView(symbol: "tray", title: problem)
        } else if items.isEmpty {
            Group {
                if finished { StatusView(symbol: "tray", title: "Nothing here yet") } else { ProgressView().frame(maxWidth: .infinity).padding(80) }
            }
            .task { await more() }
        } else {
            MediaGrid(items: items, onReachEnd: { Task { await more() } }) { navigate(.detail($0)) }
        }
    }

    private func more() async {
        guard !loading, !finished else { return }
        loading = true
        defer { loading = false }
        let next = (try? await feed.load(page: page + 1)) ?? []
        guard !Task.isCancelled else { return }
        page += 1
        let known = Set(items.map(\.id)), fresh = next.filter { !known.contains($0.id) }
        if fresh.isEmpty { finished = true }
        items += fresh
    }
}

// MARK: - Adding one

struct HomeAddSourceView: View {
    static func route(_ added: @escaping ([HomeSource]) -> Void = { _ in }) -> Route { Route(id: "home-add-source") { HomeAddSourceView(added: added) } }

    let added: ([HomeSource]) -> Void
    @State private var text = ""
    @State private var problem: String?
    @State private var working = false
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text("Add Source").font(.harborTitle).foregroundStyle(theme.ink)
                Text("A source is a small JSON file with folders of addon catalogs, TMDB lists or Trakt lists. Enter its link, or paste the JSON from your phone.")
                    .font(.harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                PhoneTextField(title: "Link or JSON", text: $text, prompt: "Link or JSON", onPhoneText: { _ in add() })
                    .onSubmit(add)
                    .focused($typing)
                if let problem { Text(problem).font(.harborLabel).foregroundStyle(theme.ink) }
                Button(working ? "Adding" : "Add") { add() }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .disabled(working)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
            }
            .frame(maxWidth: 1280, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 80)
        }
        .defaultFocus($typing, true)
    }

    private func add() {
        guard !working else { return }
        working = true
        problem = nil
        Task {
            do {
                let rows = try await HomeSources.find(text)
                HomeSources.add(rows)
                HomeModel.shared.layoutChanged()
                added(rows)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            working = false
        }
    }
}
