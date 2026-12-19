import SwiftUI

/// Turns a Continue Watching card into the exact thing to play.
enum HomeResume {
    struct Target {
        var item: MediaItem
        var episode: Episode
        var episodes: [Episode]
    }

    /// The episode a series card points at, with the show's full episode list for next/previous.
    /// Nil when the card names no episode or the list does not contain it; the caller opens the detail page instead.
    static func target(for entry: ContinueWatchingEntry) async -> Target? {
        guard entry.episodeID != nil || (entry.episode ?? 0) > 0 else { return nil }
        func match(_ list: [Episode]) -> Episode? {
            if let id = entry.episodeID, let hit = list.first(where: { $0.id == id }) { return hit }
            guard let number = entry.episode, number > 0 else { return nil }
            let season = entry.season ?? 1
            return list.first { $0.season == season && $0.number == number }
        }
        // Cinemeta is the canonical list for IMDb ids and a single cached request, so try it before the full detail.
        if entry.item.id.hasPrefix("tt"), let list = try? await CinemetaClient.episodes(imdbID: entry.item.id), let episode = match(list) {
            return Target(item: entry.item, episode: episode, episodes: list)
        }
        guard let detail = try? await MetadataService.detail(for: entry.item) else { return nil }
        var list = detail.episodes
        if match(list) == nil { list = await MetadataService.allEpisodes(for: detail) }
        guard let episode = match(list) else { return nil }
        return Target(item: entry.item, episode: episode, episodes: list)
    }

    /// A show's whole episode list, empty when it can't be had.
    static func episodes(of item: MediaItem) async -> [Episode] {
        if item.id.hasPrefix("tt"), let list = try? await CinemetaClient.episodes(imdbID: item.id), !list.isEmpty { return list }
        guard let detail = try? await MetadataService.detail(for: item) else { return [] }
        let list = await MetadataService.allEpisodes(for: detail)
        return list.isEmpty ? detail.episodes : list
    }

    /// "S2 · E4 · 23m left", "Episode 7 · Up next", "1h 12m left".
    static func caption(for entry: ContinueWatchingEntry) -> String {
        var parts: [String] = []
        if entry.item.type != .movie, let number = entry.episode, number > 0 {
            if entry.item.isAnimeID || entry.item.type == .anime {
                parts.append("Episode \(number)")
            } else {
                parts.append("S\(entry.season ?? 1) · E\(number)")
            }
        }
        if let left = timeLeft(for: entry) { parts.append(left) }
        return parts.joined(separator: " · ")
    }

    /// "23m left", "1h 12m left", "Almost done" or "Up next".
    static func timeLeft(for entry: ContinueWatchingEntry) -> String? {
        if entry.isUpNext { return "Up next" }
        guard entry.duration > 0 else { return nil }
        let minutes = max(0, Int((entry.remaining / 60).rounded()))
        if minutes < 1 { return "Almost done" }
        return minutes < 60 ? "\(minutes)m left" : "\(minutes / 60)h \(minutes % 60)m left"
    }


    @MainActor private static var names: [String: String] = [:]

    /// The name of the episode that was left halfway, when it has a real one.
    @MainActor
    static func episodeName(for entry: ContinueWatchingEntry) async -> String? {
        guard !entry.isUpNext, entry.item.type.isEpisodic, entry.item.id.hasPrefix("tt"), let number = entry.episode, number > 0 else { return nil }
        let season = entry.season ?? 1, key = "\(entry.item.id):\(season):\(number)"
        if let hit = names[key] { return hit.nilIfEmpty }
        guard let list = try? await CinemetaClient.episodes(imdbID: entry.item.id), !list.isEmpty else { return nil }
        let name = list.first { $0.season == season && $0.number == number }?.title ?? ""
        names[key] = name == "Episode \(number)" ? "" : name
        return names[key]?.nilIfEmpty
    }

    /// Where selecting a Continue Watching title leads: its streams, or its page when the episode can't be found.
    @MainActor
    static func route(for watching: WatchingItem) async -> Route {
        switch watching {
        case .library(let entry):
            guard entry.item.type.isEpisodic else { return .streams(entry.item) }
            guard let target = await target(for: entry) else { return .detail(entry.item) }
            LibraryStore.shared.registerEpisodes(for: target.item, episodes: target.episodes)
            return .streams(target.item, episode: target.episode, episodes: target.episodes)
        case .listed(let entry):
            guard let target = await entry.nextEpisodeToPlay() else { return .detail(entry.mediaItem) }
            return .streams(target.item, episode: target.episode, episodes: target.episodes)
        }
    }

    /// Marks the card's own episode for a show (so the row moves on to the next one), the whole title for a movie.
    @MainActor
    static func markWatched(_ entry: ContinueWatchingEntry) {
        var episode: Episode?
        if entry.item.type.isEpisodic, let id = entry.episodeID, let number = entry.episode, number > 0 {
            episode = Episode(id: id, title: "Episode \(number)", season: entry.season ?? 1, number: number)
        }
        LibraryStore.shared.markWatched(item: entry.item, episode: episode, watched: true)
    }
}


/// The Continue Watching rail: 16:9 cards with progress; selecting one resumes the right video.
struct HomeContinueWatchingRow: View {
    let items: [WatchingItem]

    @State private var opening: String?
    @Environment(\.navigate) private var navigate

    var body: some View {
        CardRow(title: "Continue watching", items: items, id: \.id) { item in
            switch item {
            case .library(let entry): HomeContinueCard(entry: entry, busy: opening == entry.id) { open(entry) }
            case .listed(let entry): AniListContinueCard(entry: entry, onHome: true)
            }
        }
    }

    private func open(_ entry: ContinueWatchingEntry) {
        guard entry.item.type.isEpisodic else {
            navigate(.streams(entry.item))
            return
        }
        guard opening == nil else { return }
        opening = entry.id
        Task {
            let route = await HomeResume.route(for: .library(entry))
            opening = nil
            navigate(route)
        }
    }
}

private struct HomeContinueCard: View {
    let entry: ContinueWatchingEntry
    let busy: Bool
    let open: () -> Void

    @Environment(\.navigate) private var navigate

    var body: some View {
        let progress = entry.isUpNext ? nil : entry.progress
        if Studio.on {
            let isFilm = entry.item.type == .movie, left = HomeResume.timeLeft(for: entry)
            // A film's line is its time left; with that on the picture, the year stands there.
            let line = isFilm && Studio.cardLabels ? entry.item.yearText ?? "Movie" : HomeWords.left(entry)
            HomeArtCard(item: entry.item, line: line, progress: progress, label: left, spoken: isFilm && !Studio.cardLabels ? nil : left,
                        busy: busy, action: open) { menu }
        } else {
            HomeWideCard(item: entry.item, subtitle: HomeResume.caption(for: entry), progress: progress,
                         badge: entry.isUpNext ? "Up next" : nil, busy: busy, action: open) { menu }
        }
    }

    @ViewBuilder private var menu: some View {
        Button { navigate(.detail(entry.item)) } label: { Label("Details", systemImage: "info.circle") }
        Button { HomeResume.markWatched(entry) } label: { Label("Mark watched", systemImage: "checkmark.circle") }
        Button(role: .destructive) { LibraryStore.shared.dismissFromContinueWatching(entry) } label: {
            Label("Remove from Continue Watching", systemImage: "xmark.circle")
        }
    }
}

/// Recently aired episodes of shows in Continue Watching.
struct HomeNewEpisodesRow: View {
    let episodes: [HomeNewEpisode]
    var title: String? = nil

    @Environment(\.navigate) private var navigate

    var body: some View {
        CardRow(title: title ?? HomeLayout.name(HomeRowID.newEpisodes) ?? (Studio.on ? "New releases" : "New for you"),
                subtitle: Studio.on ? nil : "From shows you're watching", items: episodes, id: \.id) { card in
            if Studio.on {
                HomeArtCard(item: card.show, image: card.episode.thumbnail, line: line(card), showsLogo: false, label: "New", spoken: card.episode.title) {
                    open(card)
                } menu: { menu(card) }
            } else {
                HomeWideCard(item: card.show, image: card.episode.thumbnail, subtitle: "\(card.episode.code) · \(card.episode.title)", badge: "New") {
                    open(card)
                } menu: { menu(card) }
            }
        }
    }

    /// "Season 2, Episode 4 · Today"
    private func line(_ card: HomeNewEpisode) -> String {
        let episode = HomeWords.episode(season: card.episode.season, number: card.episode.number, anime: card.show.isAnimeID || card.show.type == .anime)
        return [episode, card.episode.released.map(HomeWords.day)].compactMap { $0 }.joined(separator: " · ")
    }

    private func open(_ card: HomeNewEpisode) {
        navigate(.streams(card.show, episode: card.episode, episodes: HomeModel.shared.episodes(forShow: card.show.id)))
    }

    @ViewBuilder
    private func menu(_ card: HomeNewEpisode) -> some View {
        let model = HomeModel.shared
        Button { navigate(.detail(card.show)) } label: { Label("Details", systemImage: "info.circle") }
        Button {
            LibraryStore.shared.markWatched(item: card.show, episode: card.episode, watched: true)
            model.dismissNewEpisodes([card.key])
        } label: { Label("Mark watched", systemImage: "checkmark.circle") }
        Button { model.dismissNewEpisodes([card.key]) } label: { Label("Dismiss", systemImage: "xmark.circle") }
        Button(role: .destructive) { model.dismissAllNewEpisodes() } label: {
            Label("Dismiss all", systemImage: "xmark.circle.fill")
        }
    }
}

/// The next episode of each followed show that has one in the coming two weeks.
struct HomeComingUpRow: View {
    let entries: [CalendarEntry]
    var title: String? = nil

    @Environment(\.navigate) private var navigate

    var body: some View {
        CardRow(title: title ?? HomeLayout.name(HomeRowID.comingUp) ?? "Coming up", items: entries, id: \.id, spacing: 30) { entry in
            HomeDayCard(entry: entry) { navigate(.detail(entry.item)) }
        }
    }
}

/// The first-run hint: Home works without any setup, and says what would make it richer.
struct HomeSetupBanner: View {
    let needsKey: Bool
    let needsAccount: Bool

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var message: String {
        if needsKey { return "Add a free TMDB key for richer rows" }
        return "Sign in to Stremio to sync your library and addons"
    }

    var body: some View {
        let studio = Studio.on
        let shape = RoundedRectangle(cornerRadius: studio ? Studio.groupRadius : 22, style: .continuous)
        HStack(spacing: 20) {
            Image(systemName: "sparkles").font(.system(size: 28, weight: studio ? .regular : .semibold)).foregroundStyle(studio ? theme.ink : theme.accent)
            Text(message).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
            Spacer(minLength: 20)
            if needsKey {
                Button("Add TMDB key") { navigate(.settings("keys")) }.buttonStyle(HarborButtonStyle(.primary, compact: true))
            }
            if needsAccount {
                Button("Sign in to Stremio") { navigate(.settings("account")) }
                    .buttonStyle(HarborButtonStyle(needsKey ? .secondary : .primary, compact: true))
            }
            Button("Dismiss") { AppSettings.shared[.homeSetupBannerDismissed] = true }
                .buttonStyle(HarborButtonStyle(.ghost, compact: true))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 16)
        .background(theme.surface.opacity(studio ? 1 : 0.8), in: shape)
        .overlay(shape.strokeBorder(studio ? .clear : theme.edgeSoft, lineWidth: 1))
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}
