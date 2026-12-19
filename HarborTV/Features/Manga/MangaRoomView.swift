import SwiftUI

/// The Manga room: what the viewer is reading, then every manga there is. Where to read one is chosen on its page.
struct MangaRoomView: View {
    @State private var model = MangaDirectoryModel()
    @State private var comics = FreeComicsModel()
    @State private var settings = AppSettings.shared
    @State private var library = MangaLibraryStore.shared
    @State private var highlighted: MangaSummary?
    @State private var focusTask: Task<Void, Never>?
    @Environment(\.navigate) private var navigate
    @FocusState private var focusedAction: Action?

    private enum Action: Hashable { case search, sources }
    @State private var isRolling = false

    private static let railLimit = 40

    init() {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                MangaHero(manga: highlighted ?? (side == .comics ? comics.items : model.items).first?.summary, eyebrow: highlighted == nil ? side.title : nil)
                actions
                if side == .comics {
                    ComicsShelf(model: comics, onFocus: highlight)
                } else {
                    manga
                }
            }
            .padding(.bottom, 80)
        }
        .ignoresSafeArea(edges: .top)
        .defaultFocus($focusedAction, .search)
        .task(id: side) {
            guard side == .manga else { if settings[.mangaUsesFreeComics] { comics.loadIfNeeded() }; return }
            model.loadIfNeeded()
            await AniListLibrary.shared.refreshIfStale()
            await MangaPicks.shared.refresh()
            #if DEBUG
            if let count = ProcessInfo.processInfo.environment["HARBOR_MANGA_NEWS"].flatMap(Int.init) { await MangaUpdates.shared.debugForget(count) }
            #endif
            await MangaUpdates.shared.checkIfStale()
        }
        .onReceive(NotificationCenter.default.publisher(for: .harborProfileChanged)) { _ in highlighted = nil; if side == .manga { model.reload() } }
        .onReceive(NotificationCenter.default.publisher(for: .harborSourcesChanged)) { _ in if side == .comics, settings[.mangaUsesFreeComics] { comics.loadIfNeeded() } }
    }

    /// Shows the focused title in the hero, once focus has rested on it.
    private func highlight(_ manga: MangaSummary) {
        guard manga.id != highlighted?.id else { return }
        focusTask?.cancel()
        focusTask = Task {
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.3)) { highlighted = manga } }
        }
    }

    private var side: ReadingSide { settings[.readingSide] }

    private func choose(_ new: ReadingSide) {
        guard new != side else { return }
        focusTask?.cancel()
        highlighted = nil
        settings[.readingSide] = new
    }

    @ViewBuilder
    private var manga: some View {
        let fits = Comics.sorter(.manga), follows = library.follows.filter { fits($0.id) }
        MangaRecommendedCard()
        MangaUpdatesRail(side: .manga, onFocus: highlight)
        ContinueReadingRow(side: .manga, onFocus: highlight)
        if !follows.isEmpty {
            MangaRail(title: "Following", subtitle: "\(follows.count)", items: follows.prefix(Self.railLimit).map(MangaItem.title), onFocus: highlight)
            if follows.count > Self.railLimit {
                Button { navigate(Route(id: "manga-following") { MangaFollowingView(side: .manga) }) } label: { Label("All \(follows.count) followed titles", systemImage: "square.grid.2x2") }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
            }
        }
        planned
        picks
        filters
        listing
    }

    /// One row for both sides, so focus stays where it is when the side changes.
    private var actions: some View {
        HStack(spacing: 20) {
            if Studio.on {
                StudioSegments(options: ReadingSide.allCases.map { ($0, $0.title) }, selection: Binding(get: { side }, set: choose)).padding(.trailing, 12)
            } else {
                ForEach(ReadingSide.allCases, id: \.self) { one in Chip(title: one.title, selected: side == one) { choose(one) } }
            }
            Button {
                navigate(side == .comics ? Route(id: "comics-search") { ComicSearchView() } : Route(id: "manga-search") { MangaSearchView() })
            } label: { Label("Search", systemImage: "magnifyingglass") }
                .buttonStyle(HarborButtonStyle(.primary))
                .focused($focusedAction, equals: .search)
            Button { navigate(.mangaSources) } label: { Label("Sources", systemImage: "books.vertical") }
                .buttonStyle(HarborButtonStyle(.secondary))
                .focused($focusedAction, equals: .sources)
            if !library.history.isEmpty || !MangaBookmarks.all.isEmpty {
                Button { navigate(.mangaHistory) } label: { Label("Your reading", systemImage: "clock") }
                    .buttonStyle(HarborButtonStyle(.secondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    @ViewBuilder
    private var planned: some View {
        let lists = AniListLibrary.shared
        let plan = lists.isActive ? lists.entries(.manga, .planning) : []
        if !plan.isEmpty {
            MangaRail(title: "Plan to read", subtitle: "From your AniList", items: plan.prefix(30).map(MangaItem.listed), onFocus: highlight)
        }
    }

    @ViewBuilder
    private var picks: some View {
        let picks = MangaPicks.shared.entries
        if !picks.isEmpty {
            MangaRail(title: "Picked for you", subtitle: "Liked by readers of what you read", items: picks.prefix(24).map(MangaItem.listed), onFocus: highlight)
        }
    }

    /// Opens a well-liked title that isn't on the viewer's lists, from what the filter covers.
    private func surprise() {
        guard !isRolling else { return }
        isRolling = true
        Task {
            defer { isRolling = false }
            var filter = model.filter
            filter.minScore = max(filter.minScore, 73)
            filter.sort = "POPULARITY_DESC"
            let mine = Set(AniListLibrary.shared.manga.map(\.id) + library.history.compactMap { MangaTracking.shared.anilistID($0.id) })
            // A narrow filter may have a single page.
            for page in [Int.random(in: 1...12), 1] {
                let found = (try? await AniListAPI.mangaPage(filter, page: page))?.entries ?? []
                if let pick = found.filter({ !mine.contains($0.id) && $0.mediaStatus != "NOT_YET_RELEASED" }).randomElement() {
                    return navigate(.mangaListing(pick))
                }
            }
        }
    }

    private var filters: some View {
        let count = model.filter.isCustom ? model.filter.customCount : 0
        return VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: "All manga")
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    Chip(title: count > 0 ? "Filters · \(count)" : "Filters", symbol: "slider.horizontal.3", selected: model.filter.isCustom) {
                        navigate(.mangaFilters(model.filter) { model.select($0) })
                    }
                    Chip(title: isRolling ? "Picking…" : "Surprise me", symbol: "dice", action: surprise)
                    ForEach(MangaFilter.all) { filter in
                        Chip(title: filter.title, symbol: Studio.on ? nil : filter.symbol, selected: model.filter == filter) { model.select(filter) }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 14)
            }
            .scrollClipDisabled()
            .padding(.vertical, -14)
        }
        .focusSection()
    }

    @ViewBuilder
    private var listing: some View {
        if !model.items.isEmpty {
            MangaGrid(items: model.items, onFocus: highlight, onAppear: model.loadMoreIfNeeded(after:))
            if model.isLoadingMore { ProgressView().frame(maxWidth: .infinity).padding(40) }
        } else if model.isLoading {
            RowSkeleton()
        } else if let error = model.error {
            StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load manga", message: error, actionTitle: "Try again") { model.reload() }
        } else {
            StatusView(symbol: "books.vertical", title: "Nothing here yet", actionTitle: "Load again") { model.reload() }
        }
    }
}

/// The room's hero: the focused title's cover, facts and synopsis over a soft wash of its artwork.
struct MangaHero: View {
    let manga: MangaSummary?
    var eyebrow: String? = nil
    var height: CGFloat = 600
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let manga, !Studio.on {
                MangaCoverArt(manga: manga)
                    .blur(radius: 60)
                    .opacity(0.45)
                    .frame(maxWidth: .infinity, maxHeight: height)
                    .clipped()
                    .padding(.horizontal, -Metrics.roomInset)
                    .id(manga.id)
                    .transition(.opacity)
            }
            if !Studio.on {
                LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: theme.canvas, location: 1)], startPoint: .top, endPoint: .bottom)
                    .padding(.horizontal, -Metrics.roomInset)
            }
            if let manga {
                HStack(alignment: .bottom, spacing: 48) {
                    VStack(alignment: .leading, spacing: 16) {
                        if let eyebrow, Studio.on { Text(eyebrow).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.ink.opacity(0.88)) }
                        else if let eyebrow { Text(eyebrow.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent) }
                        Text(manga.title).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                        MangaFactsLine(manga: manga)
                        if let overview = manga.overview, !overview.isEmpty {
                            Text(overview).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(3).lineSpacing(4)
                        }
                    }
                    .frame(maxWidth: 1000, alignment: .leading)
                    Spacer(minLength: 0)
                    MangaCoverArt(manga: manga)
                        .frame(width: 240, height: 360)
                        .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                        .shadow(color: .black.opacity(Studio.on ? 0 : 0.5), radius: 24, y: 12)
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 24)
                .id(manga.id)
                .transition(.opacity)
            } else {
                RoomTitle(title: eyebrow ?? "Manga", subtitle: "Read on the big screen").padding(.bottom, 30)
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
    }
}

/// "★ 8.9 · Ongoing · 2019 · Author · Source"
struct MangaFactsLine: View {
    let manga: MangaSummary
    var extra: [String] = []
    @Environment(\.theme) private var theme

    private var facts: [String] {
        var parts: [String] = []
        if let status = manga.statusText { parts.append(status) }
        if let year = manga.year { parts.append(String(year)) }
        if let author = manga.author { parts.append(author) }
        if !manga.genres.isEmpty { parts.append(manga.genres.prefix(3).joined(separator: ", ")) }
        if let source = manga.sourceName { parts.append(source) }
        return parts + extra
    }

    var body: some View {
        HStack(spacing: 14) {
            if let rating = manga.rating, rating > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "star.fill").foregroundStyle(Studio.on ? theme.ink : Color(red: 0.96, green: 0.77, blue: 0.19))
                    Text(String(format: "%.1f", rating)).foregroundStyle(theme.ink)
                }
            }
            ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                if index > 0 || (manga.rating ?? 0) > 0 { Circle().fill(theme.inkSubtle).frame(width: 5, height: 5) }
                Text(fact).foregroundStyle(theme.inkMuted)
            }
        }
        .font(.harborLabel)
        .lineLimit(1)
    }
}

/// Everything followed, for a library too long for a row.
struct MangaFollowingView: View {
    let side: ReadingSide
    private let library = MangaLibraryStore.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let fits = Comics.sorter(side)
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                Text(side == .comics ? "Saved comics" : "Following").font(.harborTitle).foregroundStyle(theme.ink).padding(.horizontal, Metrics.gutter)
                MangaGrid(items: library.follows.filter { fits($0.id) }.map(MangaItem.title))
            }
            .padding(.vertical, 60)
        }
    }
}
