import SwiftUI

// Home's rows in Studio: wide pictures with the title's logo for what you are watching and what streams, plain posters for
// the rest, and a look of their own for the season, the coming episodes, the numbered lists and the popular titles.

// MARK: - Words

enum HomeWords {
    /// "Season 2, Episode 4", or "Episode 12" where seasons mean nothing.
    static func episode(season: Int?, number: Int, anime: Bool) -> String {
        guard !anime, let season, season > 0 else { return "Episode \(number)" }
        return "Season \(season), Episode \(number)"
    }

    /// "Today", "Tomorrow", "Yesterday", "Sunday" within the week, "December 28" beyond.
    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        let away = calendar.dateComponents([.day], from: calendar.startOfDay(for: .now), to: calendar.startOfDay(for: date)).day ?? 0
        switch away {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case -6...6: return date.formatted(.dateTime.weekday(.wide))
        default: return date.formatted(.dateTime.month(.wide).day())
        }
    }

    /// The quiet line under a Continue Watching card.
    static func left(_ entry: ContinueWatchingEntry) -> String? {
        if entry.item.type != .movie, let number = entry.episode, number > 0 {
            return episode(season: entry.season ?? 1, number: number, anime: entry.item.isAnimeID || entry.item.type == .anime)
        }
        guard !entry.isUpNext else { return "Up next" }
        guard entry.duration > 0 else { return nil }
        let minutes = Int((entry.remaining / 60).rounded())
        if minutes < 1 { return "Almost done" }
        if minutes < 60 { return "\(minutes) min left" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr left" : "\(minutes / 60) hr \(minutes % 60) min left"
    }
}

// MARK: - Title logos

/// Looks up title logos once: the one the title came with, then Metahub, then TMDB.
@MainActor
enum HomeLogos {
    private static var found: [String: URL] = [:]
    private static var missing: [String: Date] = [:]

    /// The logo, when it is already in memory.
    static func ready(_ item: MediaItem) -> UIImage? { found[item.id].flatMap(TitleLogos.cached) }

    static func image(for item: MediaItem) async -> UIImage? {
        if let since = missing[item.id], Date().timeIntervalSince(since) < 10 * 60 { return nil }
        let imdb = item.imdbID ?? (item.id.hasPrefix("tt") ? item.id : nil)
        for url in [found[item.id], item.logo, imdb.flatMap(MetadataSupport.metahubLogo)].compactMap({ $0 }) {
            if let image = await load(url, item) { return image }
        }
        if let id = item.tmdbID, MetadataService.hasTMDB, let url = await ArtworkService.tmdbLogo(kind: TMDBKind(item.type), id: id),
           let image = await load(url, item) { return image }
        if !Task.isCancelled { missing[item.id] = Date() }
        return nil
    }

    private static func load(_ url: URL, _ item: MediaItem) async -> UIImage? {
        guard let image = await TitleLogos.load(url) else { return nil }
        found[item.id] = url
        return image
    }
}

/// A title's logo on its picture, or its name where it has none. Stays empty while it looks.
private struct HomeTitleMark: View {
    let item: MediaItem
    let box: CGSize
    @State private var logo: UIImage?
    @State private var settled = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let logo = logo ?? HomeLogos.ready(item) {
                Image(uiImage: logo).resizable().scaledToFit()
                    .frame(maxWidth: box.width, maxHeight: box.height, alignment: .bottomLeading)
            } else if settled {
                Text(item.title).font(.studio(box.height > 130 ? 40 : 28, .semibold)).foregroundStyle(.white)
                    .multilineTextAlignment(.leading).lineLimit(2).minimumScaleFactor(0.8)
            }
        }
        .animation(.studio(0.2), value: settled)
        .task(id: item.id) {
            logo = nil; settled = false
            logo = await HomeLogos.image(for: item)
            if !Task.isCancelled { settled = true }
        }
    }
}

// MARK: - Cards

/// Space between a card and the words under it: room for the focus ring.
private let textGap: CGFloat = 18

/// A wide picture with the title's logo on it, or with the name under it when `showsLogo` is off.
struct HomeArtCard<MenuItems: View>: View {
    let item: MediaItem
    var image: URL? = nil
    /// The quiet line under the picture.
    var line: String? = nil
    var showsLogo = true
    var progress: Double? = nil
    /// A label in the top corner, clear of the logo and the progress line. Only drawn while labels are switched on.
    var label: String? = nil
    var size = Studio.wideSize
    /// Said by VoiceOver after the title and the line ("48 min left").
    var spoken: String? = nil
    var busy = false
    let action: () -> Void
    @ViewBuilder let menu: () -> MenuItems

    @Environment(\.theme) private var theme

    private var wide: URL? {
        let imdb = item.imdbID ?? (item.id.hasPrefix("tt") ? item.id : nil)
        return item.backdrop ?? imdb.flatMap(MetadataSupport.metahubBackground) ?? item.poster
    }

    var body: some View {
        VStack(alignment: .leading, spacing: textGap) {
            Button(action: action) {
                StudioArt(title: showsLogo ? "" : item.title, image: image ?? wide, fallback: image == nil ? item.poster : wide, size: size)
                    .overlay(alignment: .bottomLeading) { if showsLogo { mark } }
                    .overlay(alignment: .bottom) { if let progress, progress > 0 { bar(progress) } }
                    .overlay { if let label, Studio.cardLabels { StudioCardMarks(badge: label) } }
                    .overlay { if busy { ZStack { Color.black.opacity(0.45); ProgressView().tint(.white) } } }
            }
            .buttonStyle(StudioCardStyle())
            .contextMenu(menuItems: menu)
            .accessibilityLabel([item.title, line, spoken].compactMap { $0 }.joined(separator: ", "))
            if showsLogo {
                if let line { Text(line).font(.studio(22)).foregroundStyle(theme.inkMuted).lineLimit(1)
                    .frame(width: size.width, alignment: .leading).accessibilityHidden(true) }
            } else {
                StudioCardText(title: item.title, detail: line, width: size.width).accessibilityHidden(true)
            }
        }
    }

    private var mark: some View {
        LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
            .frame(height: size.height * 0.65)
            .overlay(alignment: .bottomLeading) {
                HomeTitleMark(item: item, box: CGSize(width: size.width * 0.54, height: size.height * 0.44))
                    .padding(.leading, 24).padding(.bottom, 22)
            }
    }

    private func bar(_ fraction: Double) -> some View {
        Color.white.opacity(0.28).frame(height: 6)
            .overlay(alignment: .leading) { Color.white.frame(width: size.width * min(1, max(0.02, fraction)), height: 6) }
            .accessibilityHidden(true)
    }
}

/// What a long press on any title offers.
struct HomeTitleMenu: View {
    let item: MediaItem
    @Environment(\.navigate) private var navigate

    var body: some View {
        let library = LibraryStore.shared
        let watched = library.isWatched(item: item, episode: nil), saved = library.isInLibrary(item)
        Button { navigate(.detail(item)) } label: { Label("Details", systemImage: "info.circle") }
        Button { library.toggle(item) } label: {
            Label(saved ? "Remove from library" : "Add to library", systemImage: saved ? "bookmark.slash" : "bookmark")
        }
        Button { library.markWatched(item: item, episode: nil, watched: !watched) } label: {
            Label(watched ? "Mark unwatched" : "Mark watched", systemImage: watched ? "eye.slash" : "checkmark.circle")
        }
    }
}

// MARK: - Rails

/// A catalog row in Studio: numbered, led by one big picture, or plain posters.
struct HomeMixedRail: View {
    let section: HomeRailSection
    let items: [MediaItem]

    /// These rows open with their first title as one big picture.
    private static let led: Set<String> = ["tmdb-popular-movies", "tmdb-popular-tv", "cm-popular"]
    private static let bigSize = CGSize(width: 672, height: 378), besideBig = CGSize(width: 252, height: 378)

    @Environment(\.navigate) private var navigate

    var body: some View {
        let led = !section.ranked && Self.led.contains(section.id)
        StudioRow(title: section.title, subtitle: section.subtitle) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if section.ranked {
                    HomeTitleCard(item: item, rank: item.rank ?? index + 1, size: StudioRank.poster)
                } else if led, index == 0 {
                    HomeArtCard(item: item, size: Self.bigSize) { navigate(.detail(item)) } menu: { HomeTitleMenu(item: item) }
                } else {
                    HomeTitleCard(item: item, showsTitle: !led, size: led ? Self.besideBig : Metrics.posterSize)
                }
            }
            if let seeAll = section.seeAll {
                SeeAllCard(size: section.ranked ? StudioRank.poster : led ? Self.besideBig : Metrics.posterSize) { navigate(seeAll) }
            }
        }
    }
}

/// The streaming services as one row: their names as tabs beside the title, the chosen one's titles under them.
/// Each service is still a row of its own in the settings, so its place, name, numbers and hiding mean the same on every device.
struct HomeStreamingRow: View {
    let services: [HomeRailSection]
    /// Brings the whole row into view: the tabs alone would leave their cards below the screen.
    var reveal: () -> Void = {}
    /// Loads the chosen service's titles, where Home's own rows don't.
    var request: ((String) -> Void)?

    @State private var model = HomeModel.shared
    @Environment(\.rowGutter) private var gutter
    @FocusState private var tab: String?
    @Namespace private var space
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var chosen: HomeRailSection? { services.first { $0.id == model.streamingTab } ?? services.first }

    var body: some View {
        if let chosen {
            VStack(alignment: .leading, spacing: 12) {
                header(chosen)
                cards(chosen)
                    .focusSection()
            }
            .onChange(of: [chosen.id, chosen.items == nil ? "waiting" : ""], initial: true) {
                if let request { request(chosen.id) } else { model.request(chosen.id, with: services.map(\.id)) }
            }
        }
    }

    private func header(_ chosen: HomeRailSection) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Text("Streaming").font(.studioTitle(Studio.sectionSize)).foregroundStyle(theme.ink).fixedSize()
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(services) { service in
                        Button(service.title) { choose(service.id) }
                            .buttonStyle(StudioTabStyle(selected: service.id == chosen.id, space: space))
                            .focused($tab, equals: service.id)
                            .accessibilityAddTraits(service.id == chosen.id ? .isSelected : [])
                    }
                }
                // The line under a tab hangs below the words; this keeps them level with the title.
                .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 4)
            }
        }
        .padding(.leading, gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        // Coming up from any card lands on the chosen service, not on the one that happens to be nearest.
        .defaultFocus($tab, chosen.id, priority: .userInitiated)
        .onChange(of: tab) { old, id in
            guard let id else { return }
            // While the page still scrolls, the default can lose to the nearest tab: passing by must not switch services.
            if old == nil, id != chosen.id { tab = chosen.id } else { choose(id) }
        }
        .task(id: tab) {
            // The page's own scrolling to the tab can undo it, so once more when that has surely ended.
            for wait in [260, 500] {
                try? await Task.sleep(for: .milliseconds(wait))
                if !Task.isCancelled, tab != nil { reveal() }
            }
        }
    }

    private func choose(_ id: String) {
        guard model.streamingTab != id else { return }
        withAnimation(.studio()) { model.streamingTab = id }
    }

    @ViewBuilder
    private func cards(_ service: HomeRailSection) -> some View {
        if let items = service.items {
            StudioRow {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    if service.ranked {
                        HomeTitleCard(item: item, rank: item.rank ?? index + 1, size: StudioRank.poster)
                    } else {
                        HomeArtCard(item: item) { navigate(.detail(item)) } menu: { HomeTitleMenu(item: item) }
                    }
                }
                if let seeAll = service.seeAll {
                    SeeAllCard(size: service.ranked ? StudioRank.poster : Studio.wideSize) { navigate(seeAll) }
                }
            }
            // Another service starts at its first title.
            .id(service.id)
        } else {
            HStack(spacing: Studio.cardGap) {
                ForEach(0..<5, id: \.self) { _ in StudioSkeleton().frame(width: Studio.wideSize.width, height: Studio.wideSize.height) }
            }
            .padding(.leading, gutter)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
    }
}

// MARK: - Season

/// The season's films laid over one wide picture.
struct HomeSeasonRow: View {
    let title: String
    let items: [MediaItem]

    /// The Polar Express makes the best backdrop of the Christmas films.
    private static let preferred = "tt0338348"
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let scene = items.first { $0.id == Self.preferred } ?? items.first
        VStack(alignment: .leading, spacing: 24) {
            Text(title).font(.studioTitle(45)).foregroundStyle(theme.ink)
                .shadow(color: .black.opacity(0.55), radius: 10, y: 1)
                .padding(.horizontal, Metrics.gutter).accessibilityAddTraits(.isHeader)
            StudioRow {
                ForEach(items) { item in HomeTitleCard(item: item) }
            }
        }
        .padding(.top, 225)
        .padding(.bottom, 12)
        .background {
            // The picture must not decide the row's size.
            Color.clear.overlay { RemoteImage(url: scene?.backdrop, maxPixel: 1920) { Color.clear } }
                .clipped()
                .overlay {
                    LinearGradient(stops: [.init(color: theme.canvas, location: 0), .init(color: theme.canvas.opacity(0), location: 0.3),
                                           .init(color: .black.opacity(0.2), location: 0.45), .init(color: theme.canvas, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                    LinearGradient(colors: [theme.canvas.opacity(0.55), theme.canvas.opacity(0)], startPoint: .leading, endPoint: UnitPoint(x: 0.4, y: 0.5))
                }
                .padding(.horizontal, -Metrics.roomInset)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Coming episodes

/// A small poster beside the day, the title and the time.
struct HomeDayCard: View {
    let entry: CalendarEntry
    let action: () -> Void

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private static let poster = CGSize(width: 117, height: 176)

    private var line: String? {
        let episode = entry.episode.map { HomeWords.episode(season: entry.season, number: $0, anime: entry.isAnime || entry.item.isAnimeID) }
        let time = entry.airsAt.map { $0.formatted(date: .omitted, time: .shortened) }
        let words = [episode ?? entry.episodeLabel, time].compactMap { $0 }
        return words.isEmpty ? nil : words.joined(separator: ", ")
    }

    var body: some View {
        let day = HomeWords.day(entry.airsAt ?? entry.date)
        HStack(spacing: 21) {
            Button(action: action) {
                StudioArt(title: entry.item.title, image: ArtworkService.poster(for: entry.item), fallback: entry.item.poster, size: Self.poster)
            }
            .buttonStyle(StudioCardStyle(radius: 12))
            .contextMenu { Button { navigate(.detail(entry.item)) } label: { Label("Details", systemImage: "info.circle") } }
            .accessibilityLabel([day, entry.item.title, line].compactMap { $0 }.joined(separator: ", "))
            VStack(alignment: .leading, spacing: 6) {
                Text(day).font(.studio(24, .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                Text(entry.item.title).font(.studio(23, .medium)).foregroundStyle(theme.ink).lineLimit(2)
                if let line { Text(line).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).lineLimit(2) }
            }
            .frame(width: 235, alignment: .leading)
            .accessibilityHidden(true)
        }
    }
}
