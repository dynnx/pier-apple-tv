import SwiftUI

/// The rows of a Home the viewer put together from tiles. The banner that opens the page is drawn by `HomeRoomView`.
struct HomeTilesView: View {
    let tiles: [HomeTile]
    let resume: [WatchingItem]
    /// Brings a tile into view whose tabs alone would leave their cards below the screen.
    let reveal: (String) -> Void

    static let gap: CGFloat = 40
    /// Room for a lifted card at the edge of a column.
    private static let inset: CGFloat = 14

    @State private var model = HomeTileModel.shared
    @State private var home = HomeModel.shared
    @State private var width: CGFloat = 1920
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let rows = HomeTileModel.Rows()
        let lines = HomeTiles.lines(tiles) { model.shows($0, rows, watching: !resume.isEmpty) }
        Color.clear.frame(height: 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: home.build, initial: true) { model.start(tiles) }
        ForEach(lines, id: \.first?.id) { line in
            Group {
                if line.count == 1, line[0].size == .full {
                    draw(line[0], rows, width: width - 2 * Metrics.gutter)
                } else {
                    HStack(alignment: .top, spacing: Self.gap) {
                        ForEach(line) { tile in
                            let column = Self.width(tile.size, of: width - 2 * Metrics.gutter)
                            draw(tile, rows, width: column)
                                .frame(width: column + (isRail(tile) ? 2 * Self.inset : 0), alignment: .leading)
                                .padding(.horizontal, isRail(tile) ? -Self.inset : 0)
                                .environment(\.rowGutter, Self.inset)
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                }
            }
            .id(line[0].id)
            .onAppear { for tile in line { model.request(tile, rows) } }
            .onChange(of: home.build) { for tile in line { model.request(tile, rows) } }
        }
    }

    static func width(_ size: HomeTile.Size, of page: CGFloat) -> CGFloat {
        let columns = CGFloat(size.columns), one = (page - 11 * gap) / 12
        return one * columns + gap * (columns - 1)
    }

    private func isRail(_ tile: HomeTile) -> Bool { tile.kind != .banner && tile.kind != .page }

    @ViewBuilder
    private func draw(_ tile: HomeTile, _ rows: HomeTileModel.Rows, width: CGFloat) -> some View {
        switch tile.kind {
        case .continue: HomeContinueWatchingRow(items: resume)
        case .collections:
            BrowseTileRow(title: "Collections", items: Array(BrowseCollectionsCatalog.all.prefix(30)), id: \.id,
                          onSeeAll: { navigate(BrowseRoutes.franchises()) }) { BrowseFranchiseTile(entry: $0) }
        case .streaming:
            let services = rows.services
            HomeStreamingRow(services: services.map { model.section($0, ranked: HomeLayout.numbered($0.id) ?? false) }, reveal: { reveal(tile.id) }) { id in
                if let chosen = services.first(where: { $0.id == id }) { model.request(chosen) }
                services.forEach(model.request)
            }
        case .page: if let room = HomeTilePages.room(tile.source) { page(tile, room).padding(.horizontal, tile.size == .full ? Metrics.gutter : 0) }
        case .banner:
            HomeTileBanner(items: bannerItems(tile, rows), width: width, slim: tile.look == .slim)
                .padding(.horizontal, tile.size == .full ? Metrics.gutter : 0)
        case .row:
            switch rows.row(tile.source) {
            case .catalog(let spec): rail(tile, spec)
            case .own(let id): HomeOwnRow(id: id, title: tile.name)
            case .source(let source): HomeSourceRow(source: source, title: tile.name)
            case nil: EmptyView()
            }
        }
    }

    @ViewBuilder
    private func rail(_ tile: HomeTile, _ spec: HomeRowSpec) -> some View {
        let section = model.section(spec, title: tile.name, ranked: HomeTileModel.isNumbered(tile, spec))
        if let items = section.items {
            if section.ranked || (tile.look == nil && tile.size == .full) {
                HomeRail(section: section, items: items)
            } else {
                StudioRow(title: section.title, subtitle: section.subtitle) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        if tile.look == .wide {
                            HomeArtCard(item: item) { navigate(.detail(item)) } menu: { HomeTitleMenu(item: item) }
                        } else {
                            HomeTitleCard(item: item)
                        }
                    }
                    if let seeAll = section.seeAll {
                        SeeAllCard(size: tile.look == .wide ? Studio.wideSize : Metrics.posterSize) { navigate(seeAll) }
                    }
                }
            }
        } else {
            RowSkeleton(title: section.title, style: .poster)
        }
    }

    private func bannerItems(_ tile: HomeTile, _ rows: HomeTileModel.Rows) -> [MediaItem]? {
        let slides = Self.slides(tile, rows, resume: resume).map(\.item)
        if !slides.isEmpty { return slides }
        return nil
    }

    /// What a banner shows now, for the one that opens the page too.
    static func slides(_ tile: HomeTile, _ rows: HomeTileModel.Rows, resume: [WatchingItem]) -> [HomeHeroSlide] {
        switch tile.source {
        case HomeTiles.mix: HomeHeroSlide.slides(resume: resume, featured: HomeModel.shared.hero)
        case HomeTiles.picks: HomeHeroSlide.slides(resume: [], featured: HomeModel.shared.hero)
        default:
            HomeHeroSlide.slides(resume: [], featured: HomeBanner.slides(rows.row(tile.source)?.spec.flatMap { HomeTileModel.shared.items[$0.id] } ?? [], limit: 6))
        }
    }

    private func page(_ tile: HomeTile, _ room: RoomID) -> some View {
        Button { NotificationCenter.default.post(name: .harborOpenRoom, object: room.rawValue) } label: {
            HStack(spacing: 22) {
                Image(systemName: room.symbol).font(.system(size: 30)).foregroundStyle(theme.inkMuted).frame(width: 44)
                Text(tile.name ?? room.title).font(.studio(28, .medium)).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, minHeight: 108)
            .background(theme.elevated)
        }
        .buttonStyle(StudioCardStyle())
    }
}

/// One of Pier's own rows on Studio's Home. Draws nothing while it has nothing.
struct HomeOwnRow: View {
    let id: String
    var title: String? = nil
    @State private var model = HomeModel.shared

    var body: some View {
        let title = title ?? HomeLayout.name(id)
        switch id {
        case HomeRowID.continueReading: ContinueReadingRow(title: title ?? "Continue reading")
        case HomeRowID.newEpisodes: if !model.newEpisodes.isEmpty { HomeNewEpisodesRow(episodes: model.newEpisodes, title: title) }
        case HomeRowID.comingUp: if !model.comingUp.isEmpty { HomeComingUpRow(entries: model.comingUp, title: title) }
        case HomeRowID.sports: HomeSportsRow(title: title)
        case HomeRowID.newChapters: MangaUpdatesRail(title: title ?? "New chapters")
        default: EmptyView()
        }
    }
}

/// A banner among the tiles: one title at a time, the next one every ten seconds until it is selected.
struct HomeTileBanner: View {
    /// nil while they load.
    let items: [MediaItem]?
    let width: CGFloat
    let slim: Bool

    private static let hold: Duration = .seconds(10)
    @State private var index = 0
    @FocusState private var focused: Bool
    @Environment(\.navigate) private var navigate

    private var size: CGSize { CGSize(width: width, height: slim ? 210 : width > 1200 ? 460 : width > 700 ? 400 : 340) }

    var body: some View {
        if let items, !items.isEmpty {
            let item = items[index % items.count]
            HomeArtCard(item: item, size: size) { navigate(.detail(item)) } menu: { HomeTitleMenu(item: item) }
                .focused($focused)
                .overlay(alignment: .topTrailing) { if items.count > 1 { dots(items.count) } }
                .task(id: "\(index)|\(focused)|\(items.count)") {
                    guard items.count > 1, !focused, !Studio.reduceMotion else { return }
                    // Its menu takes focus away from it, and must stay with the title it was opened on.
                    repeat {
                        try? await Task.sleep(for: Self.hold)
                        guard !Task.isCancelled else { return }
                    } while RemoteKeys.isCovered
                    withAnimation(.studio(0.4)) { index = (index + 1) % items.count }
                }
        } else {
            StudioSkeleton().frame(width: size.width, height: size.height)
        }
    }

    private func dots(_ count: Int) -> some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { i in
                Circle().fill(.white.opacity(i == index % count ? 1 : 0.4)).frame(width: 8, height: 8)
            }
        }
        .padding(22)
        .shadow(color: .black.opacity(0.6), radius: 4)
        .accessibilityHidden(true)
    }
}
