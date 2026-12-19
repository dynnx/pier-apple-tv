import SwiftUI
import Observation

/// What the Browse pane is showing. Lives in the room so switching panes keeps the place.
@MainActor
@Observable
final class AddonsBrowseState {
    var category: String?
    /// What the lists made for other apps are asked. Its text is `query`.
    var wish = CommunityWish()
    /// How many of those were found, or nil while they are still being read.
    var foreignCount: Int?
    /// Stremio's directory only has films, shows and anime.
    var asksStremio: Bool { wish.kind == nil || wish.kind == .video || wish.kind == .anime }
    private var slug: String? { wish.kind == .anime ? "anime" : category }
    var query = ""
    var sort: AddonCatalogIndex.Sort = .stars
    private(set) var addons: [AddonSummary] = []
    private(set) var total = 0
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var hasNextPage = false
    @ObservationIgnored private var loadedKey = ""

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func key(showAdult: Bool) -> String { "\(slug ?? "")|\(trimmedQuery.lowercased())|\(sort.rawValue)|\(showAdult)" }

    func select(category slug: String?) {
        category = slug
    }

    /// Loads the first page for the current filters; a no-op when they are already on screen.
    func reload(showAdult: Bool, force: Bool = false) async {
        let wanted = key(showAdult: showAdult)
        if wanted == loadedKey, hasLoaded, !force { return }
        isLoading = true
        let result = await fetch(page: 1, showAdult: showAdult)
        guard !Task.isCancelled, wanted == key(showAdult: showAdult) else { return }
        addons = result.entries.uniqued()
        total = result.total
        page = 1
        hasNextPage = result.hasNextPage
        loadedKey = wanted
        hasLoaded = true
        isLoading = false
    }

    func loadMore(showAdult: Bool) async {
        let wanted = key(showAdult: showAdult)
        guard hasNextPage, !isLoading, wanted == loadedKey else { return }
        isLoading = true
        defer { isLoading = false }
        let result = await fetch(page: page + 1, showAdult: showAdult)
        guard wanted == key(showAdult: showAdult) else { return }
        page += 1
        hasNextPage = result.hasNextPage && !result.entries.isEmpty
        addons = (addons + result.entries).uniqued()
    }

    private func fetch(page: Int, showAdult: Bool) async -> (entries: [AddonSummary], total: Int, hasNextPage: Bool) {
        let search = trimmedQuery
        let result = await AddonCatalogIndex.list(sort: sort, category: slug, search: search.isEmpty ? nil : search,
                                                  page: page, showAdult: showAdult)
        return (AddonsRoomModel.shared.remember(result.entries), result.total, result.hasNextPage)
    }
}

private extension Array where Element == AddonSummary {
    /// The directory and Stremio's own lists overlap; a grid must not hold the same addon twice.
    func uniqued() -> [AddonSummary] {
        var seen = Set<String>()
        return filter { seen.insert($0.id).inserted }
    }
}

/// The whole directory: search, category chips, sort, and the adult switch behind its age check.
struct AddonsBrowsePane: View {
    @Bindable var state: AddonsBrowseState
    @State private var model = AddonsRoomModel.shared
    @State private var settings = AppSettings.shared
    @State private var showsAgeGate = false
    @FocusState private var searching: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let showAdult = settings[.showAdult]
        let categories = model.categories.filter { showAdult || $0.slug != "nsfw" }
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            controls(showAdult: showAdult)
            if !MangaExtensions.isBlocked { CommunityKindChips(kind: $state.wish.kind) }
            if state.asksStremio {
                if state.wish.kind != .anime { categoryChips(categories) }
            }
            // A category is Stremio's own, so the other lists have nothing to say about it.
            if !MangaExtensions.isBlocked, state.category == nil {
                VStack(alignment: .leading, spacing: 10) {
                    Text("For other apps").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.horizontal, Metrics.gutter)
                    CommunityAddonsSection(wish: $state.wish, short: state.asksStremio ? 6 : 12) { state.foreignCount = $0 }
                    if state.foreignCount == 0 {
                        Text(state.wish.language == .usual ? "Nothing found in \(state.wish.language.title). Try all languages." : "Nothing found.")
                            .font(.harborLabel).foregroundStyle(theme.inkMuted).padding(.horizontal, Metrics.gutter)
                    }
                }
            }
            if state.asksStremio {
                if !MangaExtensions.isBlocked { Text("For Stremio").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.horizontal, Metrics.gutter) }
                results(showAdult: showAdult)
            }
        }
        // Going back to a kind Stremio has needs its list for what was typed meanwhile.
        .task(id: "\(state.asksStremio)|" + state.key(showAdult: showAdult)) {
            // Typing fires a request per keystroke otherwise.
            guard state.asksStremio else { return }
            if !state.trimmedQuery.isEmpty { try? await Task.sleep(for: .milliseconds(450)) }
            guard !Task.isCancelled else { return }
            await state.reload(showAdult: showAdult)
        }
        .task { await model.loadDiscover() }
        .onChange(of: state.query, initial: true) { _, text in state.wish.text = text }
        .onChange(of: state.wish.kind) { _, kind in if kind != nil { state.select(category: nil) } }
        .onChange(of: showAdult) { _, now in
            if !now, state.category == "nsfw" { state.select(category: nil) }
        }
        .fullScreenCover(isPresented: $showsAgeGate) {
            AddonAgeGateView(onPass: { settings[.showAdult] = true }, onClose: { showsAgeGate = false })
                .environment(\.theme, theme)
        }
    }

    private func controls(showAdult: Bool) -> some View {
        HStack(spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "magnifyingglass").font(.system(size: 26, weight: Studio.on ? .regular : .semibold)).foregroundStyle(theme.addonHintInk)
                TextField("Search addons", text: $state.query)
                    .focused($searching)
                    .font(.harborLabel)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
            .frame(maxWidth: 720)
            if !state.trimmedQuery.isEmpty {
                // The button goes away with the words, so the focus goes back to the field first.
                Button { searching = true; state.query = "" } label: { Label("Clear", systemImage: "xmark") }
                    .buttonStyle(HarborButtonStyle(.ghost, compact: true))
            }
            Spacer(minLength: 20)
            if !state.asksStremio {
                EmptyView()
            } else if Studio.on {
                StudioSegments(options: [(.stars, "Most starred"), (.createdAt, "Newest")], selection: $state.sort)
            } else {
                Chip(title: "Most starred", symbol: "star", selected: state.sort == .stars) { state.sort = .stars }
                Chip(title: "Newest", symbol: "clock", selected: state.sort == .createdAt) { state.sort = .createdAt }
            }
            // Kids profiles never get the switch; everyone else passes the age check to turn it on.
            if !settings.activeProfile.isKid {
                Chip(title: showAdult ? "Adult shown" : "Adult hidden", symbol: showAdult ? "eye" : "eye.slash", selected: showAdult) {
                    if showAdult { settings[.showAdult] = false } else { showsAgeGate = true }
                }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private func categoryChips(_ categories: [AddonIndexEntry.Category]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                Chip(title: "All", selected: state.category == nil) { state.select(category: nil) }
                ForEach(categories, id: \.slug) { category in
                    Chip(title: AddonSummary.humanize(category.name), selected: state.category == category.slug) {
                        state.select(category: state.category == category.slug ? nil : category.slug)
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 14)
        }
        .scrollClipDisabled()
        .padding(.vertical, -14)
        .focusSection()
    }

    @ViewBuilder
    private func results(showAdult: Bool) -> some View {
        if !state.hasLoaded || (state.isLoading && state.addons.isEmpty) {
            AddonsLoading()
            AddonsLoading()
        } else if state.addons.isEmpty {
            StatusView(symbol: "magnifyingglass",
                       title: state.trimmedQuery.isEmpty ? "Nothing in this category" : "No addon matches \"\(state.trimmedQuery)\"",
                       message: "Try another word or category. An addon that is not listed can still be added with its manifest URL.",
                       actionTitle: "Show everything") {
                state.query = ""
                state.select(category: nil)
            }
        } else {
            Text(state.total == 1 ? "1 addon" : "\(max(state.total, state.addons.count).formatted()) addons")
                .font(.harborCaption).foregroundStyle(theme.addonHintInk)
                .padding(.horizontal, Metrics.gutter)
            AddonGrid(addons: state.addons) {
                Task { await state.loadMore(showAdult: showAdult) }
            }
            if state.isLoading { ProgressView().frame(maxWidth: .infinity).padding(30) }
        }
    }
}
