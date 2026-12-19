import SwiftUI

/// How a row draws its items.
enum MediaRowStyle { case poster, landscape, ranked }

/// A titled horizontal rail of titles. Selecting a card opens its detail page unless `onSelect` is given.
///
///     MediaRow(title: "Trending", items: items)
///     MediaRow(title: "Top 10 Today", items: items, style: .ranked)
///     MediaRow(title: "Popular", items: items, seeAll: GridSpec(id: "popular", title: "Popular") { page in … })
struct MediaRow: View {
    let title: String
    var subtitle: String? = nil
    let items: [MediaItem]
    var style: MediaRowStyle = .poster
    /// Adds a "See all" card at the end that opens a paged grid.
    var seeAll: GridSpec? = nil
    var progress: ((MediaItem) -> Double?)? = nil
    var watched: ((MediaItem) -> Bool)? = nil
    var onFocus: ((MediaItem) -> Void)? = nil
    var onSelect: ((MediaItem) -> Void)? = nil
    /// Called when the last cards scroll into view, to append the next page.
    var onReachEnd: (() -> Void)? = nil

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 18) {
            RowHeader(title: title, subtitle: subtitle)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: style == .ranked ? 28 : Metrics.cardSpacing) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        card(item, index: index)
                            .onAppear { if index >= items.count - 4 { onReachEnd?() } }
                    }
                    if let seeAll {
                        SeeAllCard(size: style == .landscape ? Metrics.landscapeSize : Metrics.posterSize) { navigate(.grid(seeAll)) }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 34)
            }
            .scrollClipDisabled()
            .padding(.vertical, -34)
        }
        .focusSection()
    }

    @ViewBuilder
    private func card(_ item: MediaItem, index: Int) -> some View {
        let select = { if let onSelect { onSelect(item) } else { navigate(.detail(item)) } }
        switch style {
        case .poster:
            PosterCard(item: item, progress: progress?(item), watched: watched?(item) ?? false, onFocus: onFocus, action: select)
        case .landscape:
            LandscapeCard(item: item, progress: progress?(item), watched: watched?(item) ?? false, onFocus: onFocus, action: select)
        case .ranked:
            RankedPosterCard(item: item, rank: item.rank ?? index + 1, onFocus: onFocus, action: select)
        }
    }
}

/// A rail with any card content, for rows that are not plain titles (channels, people, episodes, tiles).
///
///     CardRow(title: "Cast", items: credits, id: \.id) { credit in PersonCard(credit: credit) { … } }
struct CardRow<Data: RandomAccessCollection, ID: Hashable, Card: View>: View {
    let title: String?
    var subtitle: String? = nil
    let items: Data
    let id: KeyPath<Data.Element, ID>
    var spacing: CGFloat = Metrics.cardSpacing
    @ViewBuilder let card: (Data.Element) -> Card

    @Environment(\.steadyRows) private var steady
    @Environment(\.rowGutter) private var gutter
    @FocusState private var focus: ID?
    /// The card last used, so coming back to the row lands on it.
    @State private var last: ID?

    init(title: String?, subtitle: String? = nil, items: Data, id: KeyPath<Data.Element, ID>, spacing: CGFloat = Metrics.cardSpacing,
         @ViewBuilder card: @escaping (Data.Element) -> Card) {
        self.title = title; self.subtitle = subtitle; self.items = items; self.id = id; self.spacing = spacing; self.card = card
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 18) {
            if let title { RowHeader(title: title, subtitle: subtitle) }
            if steady {
                rail { item in card(item).focused($focus, equals: item[keyPath: id]) }
                    .defaultFocus($focus, entry, priority: .userInitiated)
                    .onChange(of: focus) { _, now in if let now { last = now } }
            } else {
                rail { card($0) }
            }
        }
        .focusSection()
    }

    private var entry: ID? {
        if let last, items.contains(where: { $0[keyPath: id] == last }) { return last }
        return items.first?[keyPath: id]
    }

    private func rail<Content: View>(@ViewBuilder content: @escaping (Data.Element) -> Content) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: spacing) {
                ForEach(items, id: id) { content($0) }
            }
            .padding(.horizontal, gutter)
            .padding(.vertical, 34)
        }
        .scrollClipDisabled(gutter == Metrics.gutter)
        .padding(.vertical, -34)
    }
}

extension EnvironmentValues {
    /// Moving up or down into a `CardRow` lands on its first card, or the one last used there. Otherwise focus goes
    /// to whichever card is nearest, which drags the row sideways to bring that card into view.
    @Entry var steadyRows = false
    /// The margin at both ends of a row. Rows in a column of their own have a smaller one, and end at its edges.
    @Entry var rowGutter = Metrics.gutter
}

struct RowHeader: View {
    let title: String
    var subtitle: String? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            StudioRowHeader(title: title, subtitle: subtitle)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).font(.harborRowTitle).foregroundStyle(theme.ink)
            if let subtitle { Text(subtitle).font(.harborCaption).foregroundStyle(theme.inkSubtle) }
        }
        .padding(.horizontal, Metrics.gutter)
    }
}

struct SeeAllCard: View {
    var size: CGSize = Metrics.posterSize
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            Button(action: action) {
                theme.surface
                    .overlay {
                        VStack(spacing: 14) {
                            Image(systemName: "arrow.right").font(.system(size: 30, weight: .medium))
                            Text("See all").font(.studio(Studio.labelSize, .medium))
                        }
                        .foregroundStyle(theme.inkMuted)
                    }
                    .frame(width: size.width, height: size.height)
            }
            .buttonStyle(StudioCardStyle())
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        Button(action: action) {
            ZStack {
                theme.surface
                VStack(spacing: 14) {
                    Image(systemName: "arrow.right.circle.fill").font(.system(size: 54))
                    Text("See all").font(.harborLabel)
                }
                .foregroundStyle(theme.inkMuted)
            }
            .frame(width: size.width, height: size.height)
        }
        .buttonStyle(CardButtonStyle())
    }
}

/// A shimmering stand-in for a row that is still loading.
struct RowSkeleton: View {
    var title: String? = nil
    var style: MediaRowStyle = .poster
    @Environment(\.theme) private var theme
    @State private var pulse = false

    var body: some View {
        if Studio.on {
            StudioRowSkeleton(title: title, size: style == .landscape ? Metrics.landscapeSize : Metrics.posterSize, showsTitles: style == .landscape)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        let size = style == .landscape ? Metrics.landscapeSize : Metrics.posterSize
        VStack(alignment: .leading, spacing: 18) {
            if let title {
                RowHeader(title: title)
            } else {
                RoundedRectangle(cornerRadius: 8).fill(theme.surface).frame(width: 280, height: 30).padding(.horizontal, Metrics.gutter)
            }
            HStack(spacing: Metrics.cardSpacing) {
                ForEach(0..<8, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                        .fill(theme.surface)
                        .frame(width: size.width, height: size.height)
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .opacity(pulse ? 0.45 : 0.9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true } }
    }
}

// MARK: - Grids

/// A pageable list of titles behind a "See all" card or a filter page. Pages are 1-based; return [] when there are no more.
struct GridSpec: Identifiable, Hashable {
    let id: String
    let title: String
    var subtitle: String? = nil
    var style: MediaRowStyle = .poster
    let load: (_ page: Int) async throws -> [MediaItem]

    init(id: String, title: String, subtitle: String? = nil, style: MediaRowStyle = .poster, load: @escaping (_ page: Int) async throws -> [MediaItem]) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.style = style; self.load = load
    }
    static func == (a: GridSpec, b: GridSpec) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A full-screen paged poster grid.
struct MediaGridScreen: View {
    let spec: GridSpec
    @State private var items: [MediaItem] = []
    @State private var page = 0
    @State private var loading = false
    @State private var finished = false
    @State private var failure: String?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(spec.title).font(.harborTitle).foregroundStyle(theme.ink)
                    if let subtitle = spec.subtitle { Text(subtitle).font(.harborBody).foregroundStyle(theme.inkMuted) }
                }
                .padding(.horizontal, Metrics.gutter)
                if items.isEmpty, let failure {
                    StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load", message: failure, actionTitle: "Try again") {
                        Task { await loadMore() }
                    }
                } else if items.isEmpty, finished {
                    StatusView(symbol: "tray", title: "Nothing here yet", message: nil)
                } else {
                    MediaGrid(items: items, style: spec.style, onReachEnd: { Task { await loadMore() } }) { navigate(.detail($0)) }
                    if loading { ProgressView().frame(maxWidth: .infinity).padding(40) }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task { if items.isEmpty { await loadMore() } }
    }

    private func loadMore() async {
        guard !loading, !finished else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let next = try await spec.load(page + 1)
            page += 1
            let known = Set(items.map(\.id))
            let fresh = next.filter { !known.contains($0.id) }
            if next.isEmpty || (fresh.isEmpty && page > 1) { finished = true }
            items.append(contentsOf: fresh)
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
            if !items.isEmpty { finished = true }
        }
    }
}

/// A lazy grid of titles sized for the TV canvas. Embed inside a vertical ScrollView.
struct MediaGrid: View {
    let items: [MediaItem]
    var style: MediaRowStyle = .poster
    var progress: ((MediaItem) -> Double?)? = nil
    var watched: ((MediaItem) -> Bool)? = nil
    var onFocus: ((MediaItem) -> Void)? = nil
    var onReachEnd: (() -> Void)? = nil
    let onSelect: (MediaItem) -> Void

    var body: some View {
        let size = style == .landscape ? Metrics.landscapeSize : Metrics.posterSize
        let columns = [GridItem(.adaptive(minimum: size.width, maximum: size.width), spacing: Metrics.cardSpacing, alignment: .top)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                Group {
                    if style == .landscape {
                        LandscapeCard(item: item, progress: progress?(item), watched: watched?(item) ?? false, onFocus: onFocus) { onSelect(item) }
                    } else {
                        PosterCard(item: item, progress: progress?(item), watched: watched?(item) ?? false, showsTitle: true, onFocus: onFocus) { onSelect(item) }
                    }
                }
                .onAppear { if index >= items.count - 8 { onReachEnd?() } }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}
