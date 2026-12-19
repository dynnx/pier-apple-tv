import SwiftUI

/// The Home room: hero, Continue Watching, Top 10 and the catalog rails (or, in Classic Stremio mode, Continue Watching
/// followed by every installed addon catalog).
struct HomeRoomView: View {
    /// Continue Watching is re-pulled this often while Home is on screen, as upstream polls it.
    private static let continueWatchingPoll: Duration = .seconds(30)
    private static let continueWatchingCards = 16
    private static let season = "season"
    /// Where the Streaming row rests when its tabs are focused: low on the screen, its cards in full.
    private static let low = UnitPoint(x: 0.5, y: 0.9)

    @State private var model = HomeModel.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init() {}

    var body: some View {
        let settings = AppSettings.shared
        let tiles = HomeTileStore.isShown ? HomeTileStore.tiles : nil
        let sections = tiles == nil ? model.sections : []
        let resume = tiles == nil && HomeLayout.isHidden(HomeRowID.continueWatching)
            ? [] : Array(WatchingItem.current(LibraryStore.shared.continueWatching).prefix(Self.continueWatchingCards))
        let needsKey = !MetadataService.hasTMDB
        let needsAccount = !StremioAccount.shared.isSignedIn
        let showBanner = (needsKey || needsAccount) && !settings[.homeSetupBannerDismissed]

        ScrollViewReader { page in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    if let tiles {
                        tileHeader(HomeTiles.leadBanner(tiles), resume)
                    } else {
                        header(!HomeBanner.isOn ? [] : HomeHeroSlide.slides(resume: Studio.on ? resume : [], featured: model.hero))
                    }
                    if showBanner {
                        HomeSetupBanner(needsKey: needsKey, needsAccount: needsAccount)
                    }
                    if Festive.homeOn {
                        SeasonBanner(season: .christmas)
                    } else if Festive.spooktoberOn {
                        SeasonBanner(season: .spooktober)
                    }
                    if tiles == nil, !resume.isEmpty {
                        HomeContinueWatchingRow(items: resume)
                    }
                    if let tiles {
                        HomeTilesView(tiles: HomeTiles.leadBanner(tiles) == nil ? tiles : Array(tiles.dropFirst()), resume: resume) { id in
                            withAnimation(.studio()) { page.scrollTo(id, anchor: Self.low) }
                        }
                    } else if Studio.on {
                        studioRows(sections, page: page)
                    } else {
                        if ParentalGate.allows(room: .manga), !HomeLayout.isHidden(HomeRowID.continueReading) {
                            ContinueReadingRow()
                        }
                        if ParentalGate.allows(room: .sports), !HomeLayout.isHidden(HomeRowID.sports) {
                            HomeSportsRow()
                        }
                        if !model.newEpisodes.isEmpty {
                            HomeNewEpisodesRow(episodes: model.newEpisodes)
                        }
                        if ParentalGate.allows(room: .manga), !HomeLayout.isHidden(HomeRowID.newChapters) {
                            MangaUpdatesRail()
                        }
                        ForEach(HomeSources.all.filter { !HomeLayout.isHidden($0.rowID) }) { HomeSourceRow(source: $0) }
                        if Festive.homeOn {
                            SeasonHomeRow(season: .christmas)
                        } else if Festive.spooktoberOn {
                            SeasonHomeRow(season: .spooktober)
                        }
                        ForEach(sections) { section in
                            Group {
                                if let items = section.items {
                                    HomeRail(section: section, items: items)
                                } else {
                                    RowSkeleton(title: section.title, style: .poster)
                                }
                            }
                            .onAppear { model.request(section.id) }
                        }
                    }
                    if let tiles {
                        if tiles.isEmpty {
                            StatusView(symbol: "square.grid.2x2", title: "Nothing here yet", message: "Add your first tile.", actionTitle: "Add tile") {
                                navigate(HomeTileEditor.route())
                            }
                        }
                    } else if sections.isEmpty, model.hasContent || model.failed {
                        emptyState(hasResume: !resume.isEmpty)
                    }
                    footer
                }
                .padding(.bottom, 80)
            }
            .ignoresSafeArea(edges: .top)
            .task {
                // Looks for new manga chapters while Harbor is open, after Home has loaded.
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled, ParentalGate.allows(room: .manga), !HomeLayout.isHidden(HomeRowID.newChapters) else { return }
                await MangaUpdates.shared.checkIfStale()
            }
            .task {
                model.start()
                while !Task.isCancelled {
                    await LibraryStore.shared.refresh()
                    await AniListLibrary.shared.refreshIfStale()
                    model.refreshStaleEpisodes()
                    model.refreshStaleBanner()
                    try? await Task.sleep(for: Self.continueWatchingPoll)
                }
            }
        }
    }

    /// Harbor's own rows and the rails in one list, each where the viewer put it.
    @ViewBuilder
    private func studioRows(_ sections: [HomeRailSection], page scroll: ScrollViewProxy) -> some View {
        let rails = Dictionary(sections.map { ($0.id, $0) }) { a, _ in a }
        let page = model.page
        // The streaming services share one row, where the first of them stands.
        let services = page.filter(HomeRowID.isService).compactMap { rails[$0] }
        ForEach(entries(page, streaming: services.first?.id) { rails[$0] != nil }, id: \.self) { id in
            if id == Self.season {
                seasonRow
            } else if id == services.first?.id {
                HomeStreamingRow(services: services) {
                    withAnimation(.studio()) { scroll.scrollTo(id, anchor: Self.low) }
                }
            } else if let section = rails[id] {
                Group {
                    if let items = section.items {
                        HomeRail(section: section, items: items)
                    } else {
                        RowSkeleton(title: section.title, style: .poster)
                    }
                }
                .onAppear { model.request(id) }
            } else {
                ownRow(id)
            }
        }
    }

    /// The rows to draw: one entry for all streaming services, and the season's row before the first rail, or after it
    /// when that is Streaming.
    private func entries(_ page: [String], streaming: String?, isRail: (String) -> Bool) -> [String] {
        var rows = page.filter { !HomeRowID.isService($0) || $0 == streaming }
        let first = rows.firstIndex(where: isRail)
        rows.insert(Self.season, at: first.map { rows[$0] == streaming ? $0 + 1 : $0 } ?? rows.count)
        return rows
    }

    @ViewBuilder
    private func ownRow(_ id: String) -> some View {
        if let source = HomeSources.all.first(where: { $0.rowID == id }) { HomeSourceRow(source: source) } else { HomeOwnRow(id: id) }
    }

    @ViewBuilder
    private var seasonRow: some View {
        if Festive.homeOn {
            SeasonHomeRow(season: .christmas)
        } else if Festive.spooktoberOn {
            SeasonHomeRow(season: .spooktober)
        }
    }

    @ViewBuilder
    private func header(_ slides: [HomeHeroSlide]) -> some View {
        if model.isClassic {
            RoomTitle(title: "Home", subtitle: "Classic Stremio: your addon catalogs")
                .padding(.top, 70 + StudioMenu.headroom)
        } else if !slides.isEmpty {
            HomeHeroView(slides: slides)
        } else if !model.hasContent, HomeBanner.isOn {
            HomeHeroSkeleton()
        } else {
            RoomTitle(title: "Home").padding(.top, 70 + StudioMenu.headroom)
        }
    }

    /// The top of a Home made of tiles: its first banner when that is as wide as the page.
    @ViewBuilder
    private func tileHeader(_ lead: HomeTile?, _ resume: [WatchingItem]) -> some View {
        let rows = HomeTileModel.Rows()
        let slides = lead.map { HomeTilesView.slides($0, rows, resume: resume) } ?? []
        if !slides.isEmpty {
            HomeHeroView(slides: slides)
        } else if let lead, HomeTileModel.shared.shows(lead, rows, watching: false) {
            HomeHeroSkeleton().onAppear { HomeTileModel.shared.request(lead, rows) }
        } else {
            RoomTitle(title: "Home").padding(.top, 70 + StudioMenu.headroom)
        }
    }

    @ViewBuilder
    private func emptyState(hasResume: Bool) -> some View {
        if model.failed {
            StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load your catalogs",
                       message: "Pier couldn't reach the catalog servers. Check the connection and try again.",
                       actionTitle: "Try again") { model.retry() }
        } else if model.isClassic, model.specs.isEmpty {
            StatusView(symbol: "puzzlepiece.extension", title: "No addon catalogs yet",
                       message: "Classic mode shows the catalogs of your installed addons. Install an addon with catalogs, or switch back to Pier's own rows.",
                       actionTitle: "Browse addons") {
                // `.harborOpenRoom`, spelled out because the app shell is not part of this feature's typecheck set.
                NotificationCenter.default.post(name: Notification.Name("harbor.openRoom"), object: RoomID.addons.rawValue)
            }
        } else if !hasResume {
            StatusView(symbol: "eye.slash", title: "Every row is hidden",
                       message: "Bring rows back in Customize Home.")
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button {
                navigate(HomeTileStore.isShown ? HomeTileEditor.route() : Route(id: "home-customize") { HomeCustomizeView() })
            } label: {
                Label("Customize Home", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(HarborButtonStyle(.ghost, compact: true))
            Spacer()
        }
        .padding(.top, 20)
        .focusSection()
    }
}
