import SwiftUI
import Observation

@MainActor
@Observable
final class CollectionsRoomModel {
    static let shared = CollectionsRoomModel()

    private(set) var studios: [BrowseBrand] = []
    private(set) var networks: [BrowseBrand] = []
    private(set) var lists: [BrowseCuratedList] = []
    private(set) var awards: [AwardInfo] = []
    private(set) var isLoading = false
    private(set) var didLoad = false

    var isEmpty: Bool { studios.isEmpty && networks.isEmpty && lists.isEmpty && awards.isEmpty }

    func startIfNeeded() {
        guard !isLoading, !didLoad || isEmpty else { return }
        Task { await load() }
    }

    func load() async {
        isLoading = true
        async let studios = try? BrowseBrands.ranking(.studio)
        async let networks = try? BrowseBrands.ranking(.network)
        async let lists = try? BrowseCuratedLists.lists()
        async let awards = BrowseAwards.availableBodies()
        self.studios = await studios ?? []
        self.networks = await networks ?? []
        self.lists = await lists ?? []
        self.awards = await awards
        isLoading = false
        didLoad = true
    }
}

/// The Collections hub: franchises, studios and networks, curated lists and the awards.
struct CollectionsRoomView: View {
    @State private var model = CollectionsRoomModel.shared
    @Environment(\.navigate) private var navigate

    init() {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                RoomTitle(title: "Collections", subtitle: "Franchises, studios, critics' lists and every award winner.")
                franchises
                if model.isLoading, model.isEmpty {
                    RowSkeleton(style: .landscape)
                    RowSkeleton(style: .landscape)
                }
                brandRow("Studios", model.studios, kind: .studio)
                brandRow("Networks", model.networks, kind: .network)
                if !model.lists.isEmpty {
                    CardRow(title: "Curated lists", subtitle: "Critics' polls, registries and festival prizes", items: model.lists, id: \.id) { list in
                        BrowseCuratedListTile(list: list)
                    }
                }
                if !model.awards.isEmpty {
                    BrowseTileRow(title: "Awards", subtitle: "Every winner, by year and category", items: model.awards, id: \.type,
                            onSeeAll: { navigate(BrowseRoutes.awardsHub()) }) { info in
                        TileCard(title: info.shorthand, subtitle: info.title, symbol: "trophy.fill") { navigate(BrowseRoutes.award(info.type)) }
                    }
                }
                if model.didLoad, model.isEmpty, !BrowseTMDB.hasKey {
                    StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load Collections",
                               message: "Pier couldn't download the lists. Check the connection and try again.",
                               actionTitle: "Try again") { model.startIfNeeded() }
                }
            }
            .padding(.top, 60)
            .padding(.bottom, 80)
        }
        .onAppear { model.startIfNeeded() }
    }

    @ViewBuilder
    private var franchises: some View {
        if BrowseTMDB.hasKey {
            BrowseTileRow(title: "Franchises", subtitle: "\(BrowseCollectionsCatalog.all.count) film series", items: Array(BrowseCollectionsCatalog.all.prefix(30)), id: \.id,
                    onSeeAll: { navigate(BrowseRoutes.franchises()) }) { entry in
                BrowseFranchiseTile(entry: entry)
            }
        } else {
            BrowseKeyNotice(title: "Franchises need a TMDB key", message: "Film series and the studio and network pages are listed from TMDB. Curated lists and awards work without one.")
        }
    }

    @ViewBuilder
    private func brandRow(_ title: String, _ brands: [BrowseBrand], kind: BrowseBrandKind) -> some View {
        if !brands.isEmpty {
            BrowseTileRow(title: title, subtitle: "Ranked by what people are watching", items: Array(brands.prefix(20)), id: \.id,
                    onSeeAll: { navigate(BrowseRoutes.brands(kind)) }) { brand in
                BrowseBrandTile(brand: brand)
            }
        }
    }
}

/// A rail of tiles that ends in a "See all" card.
struct BrowseTileRow<Element, ID: Hashable, Card: View>: View {
    let title: String
    var subtitle: String? = nil
    let items: [Element]
    let id: KeyPath<Element, ID>
    var seeAllSize = CGSize(width: 225, height: 225)
    let onSeeAll: () -> Void
    @ViewBuilder let card: (Element) -> Card
    @Environment(\.rowGutter) private var gutter

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 18) {
            RowHeader(title: title, subtitle: subtitle)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Metrics.cardSpacing) {
                    ForEach(items, id: id) { card($0) }
                    SeeAllCard(size: seeAllSize, action: onSeeAll)
                }
                .padding(.horizontal, gutter)
                .padding(.vertical, 34)
            }
            .scrollClipDisabled(gutter == Metrics.gutter)
            .padding(.vertical, -34)
        }
        .focusSection()
    }
}

/// A franchise tile; artwork (and, for entries upstream lists by name only, the id) is looked up when it appears.
struct BrowseFranchiseTile: View {
    let entry: BrowseCollectionsCatalog.Entry
    var size = CGSize(width: 400, height: 225)
    @State private var summary: TMDBCollection?
    @Environment(\.navigate) private var navigate

    private var films: String? {
        guard let count = summary?.parts.count, count > 0 else { return nil }
        return "\(count) \(count == 1 ? "film" : "films")"
    }

    private func open() {
        Task {
            let id: Int?
            if let summary { id = summary.id } else { id = await BrowseCollectionsCatalog.resolveID(entry) }
            if let id { navigate(.collection(id, name: entry.name)) }
        }
    }

    var body: some View {
        Group {
            if Studio.on {
                StudioWideCard(title: entry.name, detail: films, image: summary?.backdrop ?? summary?.poster, size: size, action: open)
            } else {
                TileCard(title: entry.name, image: summary?.backdrop ?? summary?.poster, size: size, action: open)
            }
        }
        .task { if summary == nil { summary = await BrowseCollectionsCatalog.summary(entry) } }
    }
}

/// Every featured franchise, filterable by shelf.
struct BrowseFranchisesView: View {
    @State private var category: String?

    var body: some View {
        if BrowseTMDB.hasKey {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    RoomTitle(title: "Franchises", subtitle: "Film series, in the order to watch them.")
                    BrowseChipBar(options: [(String?.none, "All")] + BrowseCollectionsCatalog.categories.map { (Optional($0), $0) }, selection: category) { category = $0 }
                    let columns = [GridItem(.adaptive(minimum: 400, maximum: 400), spacing: Metrics.cardSpacing, alignment: .top)]
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 44) {
                        ForEach(BrowseCollectionsCatalog.entries(in: category)) { BrowseFranchiseTile(entry: $0) }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
                .padding(.top, 60)
                .padding(.bottom, 80)
            }
        } else {
            BrowseKeyRequiredView(title: "Franchises", message: "Film series are listed from TMDB. Add a free TMDB key in Settings to browse them.")
        }
    }
}

/// A curated list: three of its posters, its title and who compiled it.
struct BrowseCuratedListTile: View {
    let list: BrowseCuratedList
    var size = CGSize(width: 480, height: 270)
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let count = "\(list.count) \(list.type == .series ? "shows" : "films")"
        return VStack(alignment: .leading, spacing: 20) {
            Button { navigate(BrowseRoutes.curatedList(list.id)) } label: {
                theme.elevated
                    .overlay {
                        HStack(spacing: 0) {
                            ForEach(list.head.prefix(4), id: \.imdb) { item in
                                RemoteImage(url: MetadataSupport.metahubPoster(item.imdb), maxPixel: 342) { Color.clear }
                                    .frame(width: size.width / 4, height: size.height)
                                    .clipped()
                            }
                        }
                    }
                    .frame(width: size.width, height: size.height)
            }
            .buttonStyle(StudioCardStyle())
            .accessibilityLabel("\(list.title), \(list.curator), \(count)")
            StudioCardText(title: list.title, detail: "\(list.curator) · \(count)", width: size.width).accessibilityHidden(true)
        }
    }

    private var classic: some View {
        Button { navigate(BrowseRoutes.curatedList(list.id)) } label: {
            ZStack(alignment: .bottomLeading) {
                HStack(spacing: 0) {
                    ForEach(list.head.prefix(4), id: \.imdb) { item in
                        RemoteImage(url: MetadataSupport.metahubPoster(item.imdb), maxPixel: 342) { theme.raised }
                            .frame(width: size.width / 4, height: size.height)
                            .clipped()
                    }
                }
                LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 6) {
                    Text(list.curator.uppercased()).font(.harborTiny).tracking(1.5).foregroundStyle(theme.accent).lineLimit(1)
                    Text(list.title).font(.harborLabel).fontWeight(.bold).foregroundStyle(.white).lineLimit(2)
                    Text("\(list.count) \(list.type == .series ? "shows" : "films")").font(.harborTiny).foregroundStyle(.white.opacity(0.75))
                }
                .padding(22)
            }
            .frame(width: size.width, height: size.height)
        }
        .buttonStyle(CardButtonStyle())
    }
}
