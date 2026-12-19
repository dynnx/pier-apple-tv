import SwiftUI

/// The rails for one query: top results, movies, shows, anime, people, one rail per addon catalog, channels.
struct SearchResultsView: View {
    let model: SearchRoomModel
    /// Studio's pills over the results.
    @State private var picked = SearchKind.all
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    @ViewBuilder
    private var classic: some View {
        statusLine
        if model.tmdbUnavailable, model.hasResults {
            Text("TMDB did not answer, so these results come from Cinemeta and may be incomplete.")
                .font(.harborCaption).foregroundStyle(theme.inkMuted)
                .padding(.horizontal, Metrics.gutter)
        }
        if model.hasResults {
            rails.opacity(model.isStale ? 0.55 : 1)
        } else if model.isSearching || model.isStale {
            RowSkeleton(title: "Movies")
            RowSkeleton(title: "Shows")
        } else {
            empty
        }
        if ParentalGate.allows(room: .manga), !model.kidMode {
            MangaResultsRail(query: model.shownQuery)
            ComicResultsRail(query: model.shownQuery)
        }
    }

    // MARK: Studio

    private var kinds: [SearchKind] {
        SearchKind.allCases.filter { kind in
            switch kind {
            case .all, .movies, .shows: true
            case .anime: hasAnimeRoom
            case .people: model.hasTMDB
            case .channels: !isHidden(.live) && ParentalGate.allows(room: .live) && IPTVStore.shared.hasPlaylists
            case .manga, .comics: ParentalGate.allows(room: .manga)
            }
        }
    }
    private var kind: SearchKind { kinds.contains(picked) ? picked : .all }
    private var hasAnimeRoom: Bool { !isHidden(.anime) && ParentalGate.allows(room: .anime) }
    private func isHidden(_ room: RoomID) -> Bool { AppSettings.shared[.hiddenRooms].contains(room.rawValue) }

    @ViewBuilder
    private var studio: some View {
        VStack(alignment: .leading, spacing: 20) {
            StudioSegments(options: kinds.map { ($0, $0.title) }, selection: Binding(get: { kind }, set: { picked = $0 }))
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            studioStatus
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.bottom, -24)

        if kind == .all {
            if model.hasResults {
                rails.opacity(model.isStale ? 0.55 : 1)
            } else if model.isSearching || model.isStale {
                RowSkeleton(title: "Movies")
                RowSkeleton(title: "Shows")
            } else {
                empty
            }
        } else if kind != .manga, kind != .comics {
            studioKind
        }
        if kinds.contains(.manga), !model.kidMode, kind == .all || kind == .manga { MangaResultsRail(query: model.shownQuery) }
        if kinds.contains(.comics), !model.kidMode, kind == .all || kind == .comics { ComicResultsRail(query: model.shownQuery) }
    }

    /// One quiet line, always as tall, so the rows under it never jump.
    private var studioStatus: some View {
        HStack(spacing: 14) {
            if kind == .manga {
                Text("Matches from your manga sources show up here.")
            } else if kind == .comics {
                Text("Matches from your comics sources show up here.")
            } else if model.isSearching {
                ProgressView().scaleEffect(0.7).frame(width: 28, height: 28)
                Text("Searching")
            } else if model.tmdbUnavailable, model.hasResults {
                Text("TMDB did not answer, so these results come from Cinemeta and may be incomplete.")
            } else if model.hasResults {
                let count = model.resultCount
                Text("\(count) \(count == 1 ? "result" : "results") for \u{201C}\(model.shownQuery)\u{201D}")
            }
        }
        .font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).lineLimit(1)
        .frame(height: 30)
    }

    /// Everything of the chosen kind, as grids: the fused results first, then what each addon adds.
    @ViewBuilder
    private var studioKind: some View {
        let sections = studioSections
        let isEmpty = sections.isEmpty && !(kind == .people && !model.people.isEmpty) && !(kind == .channels && !model.channels.isEmpty)
        let waiting = model.isSearching || model.isStale
        if isEmpty, waiting {
            RowSkeleton(title: kind.title)
        } else if isEmpty, !model.hasResults {
            empty
        } else if isEmpty {
            StatusView(symbol: "magnifyingglass", title: "No \(kind.phrase) for \u{201C}\(model.shownQuery)\u{201D}",
                       message: "Other kinds of results did match.", actionTitle: "Show everything") { picked = .all }
        } else {
            Group {
                if kind == .people {
                    gridSection("People", count: model.people.count) {
                        LazyVGrid(columns: columns(210), alignment: .leading, spacing: 48) {
                            ForEach(model.people) { personCard($0) }
                        }
                        .padding(.horizontal, Metrics.gutter)
                        .focusSection()
                    }
                } else if kind == .channels {
                    gridSection("Channels", count: model.channels.count) {
                        LazyVGrid(columns: columns(440), alignment: .leading, spacing: Metrics.cardSpacing) {
                            ForEach(model.channels) { channelCard($0) }
                        }
                        .padding(.horizontal, Metrics.gutter)
                        .focusSection()
                    }
                } else {
                    ForEach(sections) { section in
                        gridSection(section.title, count: section.items.count) { MediaGrid(items: section.items, onSelect: open) }
                    }
                }
            }
            .opacity(model.isStale ? 0.55 : 1)
        }
    }

    private var studioSections: [SearchRoomModel.AddonRail] {
        let own: [MediaItem]
        switch kind {
        case .movies: own = model.movies
        case .shows: own = model.shows
        case .anime: own = model.anime
        default: return []
        }
        let addons = model.addonRails.compactMap { rail -> SearchRoomModel.AddonRail? in
            let items = rail.items.filter { kind.holds($0.type, animeApart: hasAnimeRoom) }
            return items.isEmpty ? nil : .init(id: rail.id, title: rail.title, items: items)
        }
        return (own.isEmpty ? [] : [.init(id: "harbor-\(kind)", title: kind.title, items: own)]) + addons
    }

    private func columns(_ width: CGFloat) -> [GridItem] {
        [GridItem(.adaptive(minimum: width, maximum: width), spacing: Metrics.cardSpacing, alignment: .top)]
    }

    private func gridSection(_ title: String, count: Int, @ViewBuilder grid: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 30) {
            RowHeader(title: title, subtitle: "\(count) \(count == 1 ? "result" : "results")")
            grid()
        }
    }

    // MARK: Rows

    private var statusLine: some View {
        HStack(spacing: 14) {
            if model.isSearching {
                ProgressView()
                Text("Searching").font(.harborTiny).tracking(2.5).textCase(.uppercase).foregroundStyle(theme.inkSubtle)
            } else if model.hasResults {
                // Never a running total: a count that grows while addons are still answering reads as a glitch.
                let count = model.resultCount
                Text("\(count) \(count == 1 ? "result" : "results") for \u{201C}\(model.shownQuery)\u{201D}")
                    .font(.harborTiny).tracking(2.5).textCase(.uppercase).foregroundStyle(theme.inkSubtle)
            }
        }
        .frame(height: 30)
        .padding(.horizontal, Metrics.gutter)
    }

    @ViewBuilder
    private var rails: some View {
        if !model.top.isEmpty {
            MediaRow(title: "Top results", items: model.top, style: .landscape, onSelect: open)
        }
        if model.peopleFirst { peopleRail }
        if !model.movies.isEmpty { MediaRow(title: "Movies", items: model.movies, onSelect: open) }
        if !model.shows.isEmpty { MediaRow(title: "Shows", items: model.shows, onSelect: open) }
        if !model.anime.isEmpty { MediaRow(title: "Anime", items: model.anime, onSelect: open) }
        if !model.peopleFirst { peopleRail }
        ForEach(model.addonRails) { rail in
            MediaRow(title: rail.title, subtitle: "\(rail.items.count)", items: rail.items, onSelect: open)
        }
        if !model.channels.isEmpty {
            CardRow(title: "Channels", items: model.channels, id: \.id, spacing: Studio.on ? Metrics.cardSpacing : 28) { channelCard($0) }
        }
        if model.pending.contains(.addons) { RowSkeleton(title: "Addons") }
    }

    @ViewBuilder
    private var peopleRail: some View {
        if !model.people.isEmpty {
            CardRow(title: "People", items: model.people, id: \.id) { personCard($0) }
        }
    }

    private func personCard(_ credit: Credit) -> some View {
        PersonCard(credit: credit) {
            model.commit()
            navigate(.person(credit.id, name: credit.name))
        }
    }

    private func channelCard(_ channel: IPTVChannel) -> some View {
        SearchChannelCard(channel: channel) {
            model.commit()
            IPTVPlayback.play(channel)
        }
    }

    private func open(_ item: MediaItem) {
        model.commit()
        navigate(.detail(item))
    }

    @ViewBuilder
    private var empty: some View {
        let query = model.shownQuery
        if model.kidMode {
            StatusView(symbol: "magnifyingglass", title: "Nothing found for \u{201C}\(query)\u{201D}",
                       message: "Search here only shows family movies and shows. Try another title.")
        } else if model.tmdbUnavailable {
            StatusView(symbol: "wifi.exclamationmark", title: "Nothing found for \u{201C}\(query)\u{201D}",
                       message: "TMDB is not answering right now, and Cinemeta and your addons had nothing either.",
                       actionTitle: "Try again") { model.retry() }
        } else if !model.hasTMDB {
            StatusView(symbol: "magnifyingglass", title: "Nothing found for \u{201C}\(query)\u{201D}",
                       message: "Cinemeta and your addons had no match. A free TMDB key in Settings adds people and many more titles.",
                       actionTitle: "Open Settings") { navigate(.settings()) }
        } else {
            StatusView(symbol: "magnifyingglass", title: "Nothing found for \u{201C}\(query)\u{201D}",
                       message: "Check the spelling, or try a shorter title.")
        }
    }
}

/// What Studio's pills over the results keep.
private enum SearchKind: CaseIterable {
    case all, movies, shows, anime, people, channels, manga, comics

    var title: String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .shows: "Shows"
        case .anime: "Anime"
        case .people: "People"
        case .channels: "Channels"
        case .manga: "Manga"
        case .comics: "Comics"
        }
    }

    /// Inside a sentence: "No movies for …".
    var phrase: String { title.lowercased() }

    /// Without an Anime pill, anime from addons stays with the shows.
    func holds(_ type: MediaType, animeApart: Bool) -> Bool {
        switch self {
        case .all: true
        case .movies: type == .movie
        case .shows: type == .series || type == .tv || (type == .anime && !animeApart)
        case .anime: type == .anime
        case .people, .channels, .manga, .comics: false
        }
    }
}

/// A Live TV channel hit: logo, name, group and playlist. Selecting it tunes straight in.
private struct SearchChannelCard: View {
    let channel: IPTVChannel
    let action: () -> Void
    @Environment(\.theme) private var theme

    private var detail: String {
        [channel.group, IPTVStore.shared.playlist(for: channel)?.name].compactMap { $0?.nilIfEmpty }.joined(separator: " · ")
    }

    var body: some View {
        let studio = Studio.on
        Button(action: action) {
            HStack(spacing: 20) {
                RemoteImage(url: channel.logoURL, maxPixel: 200, contentMode: .fit) {
                    Image(systemName: "tv").font(.system(size: 30, weight: studio ? .regular : .medium)).foregroundStyle(theme.inkSubtle)
                }
                .frame(width: 84, height: 84)
                .background(theme.elevated, in: RoundedRectangle(cornerRadius: studio ? 10 : 12, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail).font(studio ? .studio(20) : .harborTiny).foregroundStyle(studio ? theme.inkMuted : theme.inkSubtle).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(width: 440, height: 120)
            .background(theme.surface)
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(channel.name)
    }
}
