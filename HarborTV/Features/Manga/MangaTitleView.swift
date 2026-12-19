import SwiftUI

/// A manga's page: cover, synopsis and facts, the sources that have it, and the chosen source's chapters.
/// Opens from a catalogue entry (and finds it in the sources) or from a title already in one.
struct MangaTitleView: View {
    private let start: MangaSummary?
    /// Comics have no page on AniList: what the source says is all there is.
    private let isComic: Bool
    /// AniList's entry for the title.
    @State private var listing: AniListEntry?
    /// The title in the source being read from.
    @State private var picked: MangaSummary?
    @State private var sources = MangaSourcesModel()
    @State private var detail: MangaSummary?
    @State private var info: MangaUpdatesClient.Info?
    @State private var chapters: [MangaChapter] = []
    @State private var isLoading = true
    @State private var error: String?
    @State private var extras: MangaExtras?
    @State private var extrasFailed = false
    @State private var tab = Tab.chapters
    @State private var refreshing = false
    @State private var library = MangaLibraryStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var focus: Field?

    private enum Field: Hashable { case primary }
    private enum Tab: Hashable { case chapters, about }
    private var tracking: MangaTracking { .shared }

    init(manga: MangaSummary) {
        start = manga
        isComic = Comics.isComic(manga.id)
        // A title followed from the catalogue belongs to no source yet.
        _picked = State(initialValue: manga.sourceID.isEmpty || MangaOrder.isShuffled(manga.sourceID) ? nil : manga)
    }

    init(entry: AniListEntry) {
        start = nil
        isComic = false
        _listing = State(initialValue: entry)
        _picked = State(initialValue: MangaTracking.shared.known(entry.id).first { !MangaOrder.isShuffled($0.sourceID) })
    }

    /// Until a source is found, what the catalogue says stands in.
    private var manga: MangaSummary { picked ?? listing?.summary ?? start ?? MangaSummary(id: "", title: "") }

    /// The page stays the same whichever source is picked: AniList's facts first, the source's where it has none.
    private var current: MangaSummary {
        let base = manga
        var out = detail.flatMap { $0.id == base.id ? $0 : nil } ?? base
        out.cover = out.cover ?? base.cover
        if out.title.isEmpty || out.title == "Untitled" { out.title = base.title }
        out.anilistID = out.anilistID ?? base.anilistID
        out.sourceName = out.sourceName ?? base.sourceName
        if let listing {
            out.title = listing.title
            out.altTitle = listing.altTitles.first ?? out.altTitle
            out.cover = listing.cover ?? out.cover
            out.overview = listing.synopsis ?? out.overview
            if !listing.genres.isEmpty { out.genres = listing.genres }
            out.status = listing.mediaStatus?.lowercased() ?? out.status
            out.year = listing.year ?? out.year
            out.rating = listing.averageScore.map { Double($0) / 10 } ?? out.rating
            out.anilistID = listing.id
            out.malID = listing.malID ?? out.malID
        }
        out.overview = out.overview ?? info?.overview
        out.rating = out.rating ?? info?.rating
        if out.genres.isEmpty { out.genres = info?.genres ?? [] }
        return out
    }

    private var side: ReadingSide { isComic ? .comics : .manga }
    private var sourceIDs: [String] { Comics.sources(side).map(\.id) }
    private var resume: MangaLibraryStore.Resume? { picked == nil ? nil : library.resumePoint(for: manga.id, in: chapters) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 40) {
                header
                if isComic {
                    EmptyView()
                } else if Studio.on {
                    StudioTabs(options: [(Tab.chapters, "Chapters"), (Tab.about, "About")], selection: $tab)
                } else {
                    HStack(spacing: 16) {
                        Chip(title: "Chapters", symbol: "list.bullet", selected: tab == .chapters) { tab = .chapters }
                        Chip(title: "About", symbol: "info.circle", selected: tab == .about) { tab = .about }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
                switch tab {
                case .chapters:
                    // With one source there is nothing to choose.
                    if !isComic || sources.rows.count > 1 { MangaSourcesSection(model: sources, picked: picked?.sourceID, title: current.title, side: side, pick: pick) }
                    if picked != nil { chapterSection }
                case .about:
                    MangaAboutSection(listing: listing, extras: extras, failed: extrasFailed) { Task { await loadExtras() } }
                }
            }
            .padding(.top, 50)
            .padding(.bottom, 80)
        }
        .defaultFocus($focus, .primary)
        .task(id: picked?.id) { await load() }
        .task(id: sourceIDs) { await findSources() }
        .task(id: listing?.id) { await loadExtras() }
        .task(id: current.title) { if !isComic, info == nil, !current.title.isEmpty { info = await MangaCatalog.catalogueInfo(for: current.title) } }
        .onChange(of: tracking.links[manga.id]) { _, link in
            // Matched to another title by hand: the page is about that one now.
            guard start != nil, let picked, link?.chosen == true, link?.anilistID != listing?.id else { return }
            Task { extras = nil; listing = await tracking.listing(for: picked) }
        }
    }

    // MARK: Header

    private var header: some View {
        let shown = current
        return HStack(alignment: .top, spacing: 56) {
            MangaCoverArt(manga: shown, maxWidth: 800)
                .frame(width: 360, height: 540)
                .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                .shadow(color: .black.opacity(Studio.on ? 0 : 0.45), radius: 24, y: 12)
            VStack(alignment: .leading, spacing: 20) {
                Text(shown.title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.6)
                if let alt = shown.altTitle, alt != shown.title {
                    Text(alt).font(.harborLabel).foregroundStyle(theme.readingQuiet).lineLimit(1)
                }
                MangaFactsLine(manga: plain(shown), extra: chapters.isEmpty ? [] : ["\(chapters.count) \(isComic ? "issue" : "chapter")\(chapters.count == 1 ? "" : "s")"])
                if !shown.genres.isEmpty {
                    Text(shown.genres.prefix(8).joined(separator: Studio.on ? ", " : "  ·  ")).font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.accent).lineLimit(2)
                }
                if let overview = shown.overview, !overview.isEmpty {
                    Text(overview).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(Studio.on ? 5 : 7).lineSpacing(4)
                }
                facts
                buttons
                if let note { Text(note).font(.harborCaption).foregroundStyle(theme.inkMuted) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Metrics.gutter)
    }

    /// Without the genres, which have a line of their own here.
    private func plain(_ manga: MangaSummary) -> MangaSummary {
        var copy = manga
        copy.genres = []
        return copy
    }

    @ViewBuilder
    private var facts: some View {
        if let info, !info.authors.isEmpty || !info.publishers.isEmpty || info.type != nil {
            HStack(alignment: .top, spacing: 48) {
                ForEach(Array(Dictionary(grouping: info.authors, by: \.role).sorted { $0.key < $1.key }.prefix(2)), id: \.key) { role, people in
                    LabeledFact(label: role, value: people.map(\.name).prefix(3).joined(separator: ", "))
                }
                if let type = info.type { LabeledFact(label: "Type", value: type) }
                if let publisher = info.publishers.first { LabeledFact(label: "Publisher", value: publisher) }
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 20) {
            // Always focusable, so focus rests here while the sources are still being asked.
            Button(action: startOrContinue) { Label(primaryTitle, systemImage: primarySymbol).lineLimit(1) }
                .buttonStyle(HarborButtonStyle(.primary))
                .focused($focus, equals: .primary)
            if Studio.on {
                StudioIconButton(symbol: followed.isEmpty ? "heart" : "heart.fill", label: followTitle, action: toggleFollow)
            } else {
                Button(action: toggleFollow) {
                    Label(followTitle, systemImage: followed.isEmpty ? "heart" : "heart.fill")
                }
                .buttonStyle(HarborButtonStyle(.secondary))
            }
            if !isComic, AniListService.shared.isConnected, listing != nil || picked != nil {
                let mine = myEntry
                Button(action: openAniList) {
                    Label(mine?.status == nil ? "Add to AniList" : "AniList · \(mine?.progressText ?? "")", systemImage: mine?.status?.symbol ?? "plus.circle").lineLimit(1)
                }
                .buttonStyle(HarborButtonStyle(.secondary))
            }
            if let anime = extras?.adaptation {
                Button { navigate(.aniListTitle(anime)) } label: { Label("Watch anime", systemImage: "play.tv") }.buttonStyle(HarborButtonStyle(.secondary))
            }
            if chapters.count > 1, library.progress(for: manga.id) != nil, let first = chapters.first(where: { $0.externalURL == nil }) {
                Button { open(first, page: 0) } label: { Label("Start over", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(HarborButtonStyle(.ghost))
            }
        }
        .padding(.top, 8)
        .focusSection()
    }

    private var followTitle: String { followed.isEmpty ? (isComic ? "Save" : "Follow") : (isComic ? "Saved" : "Following") }
    private var hasNoSource: Bool { picked == nil && (sourceIDs.isEmpty || (sources.isSettled && !sources.rows.isEmpty)) }

    private var primaryTitle: String {
        if let resume {
            let title = Comics.words(resume.title, isComic && resume.chapter.number != nil)
            // Some comics have file names for issue names, longer than the row.
            if title.count > 56 { return resume.page > 0 ? "Continue · page \(resume.page + 1)" : "Start reading" }
            return title
        }
        if hasNoSource { return sourceIDs.isEmpty ? "Add a source" : "Search by another name" }
        if picked == nil { return "Finding sources…" }
        return Comics.words(isLoading ? "Loading chapters…" : "No chapters", isComic)
    }
    private var primarySymbol: String {
        if hasNoSource { return sourceIDs.isEmpty ? "plus" : "magnifyingglass" }
        return resume?.chapter.externalURL == nil ? "book.fill" : "qrcode"
    }

    private var note: String? {
        let parts = [resume?.gap, resume?.chapter.externalSite.map { Comics.words("This chapter is only on", isComic) + " \($0)." }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func startOrContinue() {
        if let resume { return open(resume.chapter, page: resume.page) }
        guard hasNoSource else { return }
        navigate(sourceIDs.isEmpty ? .mangaSources : .mangaByName(current.title, side: side))
    }

    // MARK: Following

    /// The same series may be followed from another source, or from the catalogue.
    private var followed: [MangaSummary] {
        library.follows.filter { follow in
            follow.id == manga.id || (listing.map { tracking.anilistID(follow.id) == $0.id } ?? false)
        }
    }

    private func toggleFollow() {
        let held = followed
        if held.isEmpty { library.setFollowing(current, true) } else { held.forEach { library.setFollowing($0, false) } }
    }

    // MARK: AniList

    private var myEntry: AniListEntry? {
        tracking.entry(for: manga.id) ?? (tracking.links[manga.id]?.chosen == true ? nil : listing.flatMap { AniListLibrary.shared.entry($0.id, .manga) })
    }

    private func openAniList() {
        let link = tracking.links[manga.id], target = picked == nil ? nil : current
        if let mine = myEntry { navigate(.aniListEditor(mine, manga: target)) }
        else if link?.chosen == true, link?.anilistID == nil, let target { navigate(.aniListMatch(target)) }
        else if let listing, link?.anilistID == nil || link?.anilistID == listing.id { navigate(.aniListEditor(listing, manga: target)) }
        else if let target {
            navigate(.aniListLookup(id: target.id, manga: target) {
                guard let id = await MangaTracking.shared.link(target)?.anilistID else { return nil }
                return try? await AniListAPI.media(id, .manga)
            })
        }
    }

    // MARK: Chapters

    private var languages: [String] { current.languages ?? [] }

    @ViewBuilder
    private var chapterSection: some View {
        if !chapters.isEmpty {
            chapterList
        } else if isLoading, Studio.on {
            ReadingRowsSkeleton().accessibilityElement().accessibilityLabel(Comics.words("Loading chapters", isComic))
        } else if isLoading {
            LoadingView(caption: Comics.words("Loading chapters", isComic)).frame(height: 260)
        } else {
            let here = MangaLanguage.name(MangaCatalog.language(for: manga.id))
            StatusView(symbol: error == nil ? "list.bullet" : "exclamationmark.triangle", title: Comics.words(error == nil ? "No chapters" : "Couldn't load chapters", isComic),
                       message: error ?? (languages.isEmpty ? Comics.words("The source lists no chapters for this title.", isComic) : "Nothing here in \(here). Try another language."),
                       actionTitle: "Try again") { Task { await refresh() } }
            if !languages.isEmpty { languageMenu.frame(maxWidth: .infinity) }
        }
    }

    private var chapterList: some View {
        MangaChapterList(manga: current, chapters: chapters, resumeID: resume?.chapter.id, refreshing: refreshing, refresh: { Task { await refresh() } },
                         open: { open($0, page: $1) }) {
            if languages.count > 1 { languageMenu }
        }
        .id(manga.id)
    }

    @ViewBuilder
    private var languageMenu: some View {
        let selected = MangaLanguage.name(MangaCatalog.language(for: manga.id))
        if Studio.on {
            Menu { languageChoices } label: { StudioMenuLabel(title: selected, symbol: "globe") }.buttonStyle(.studio(size: .small))
        } else {
            Menu { languageChoices } label: { Label(selected, systemImage: "globe") }.buttonStyle(ChipButtonStyle())
        }
    }

    private var languageChoices: some View {
        let id = manga.id, selected = MangaCatalog.language(for: id)
        return ForEach(languages.sorted { MangaLanguage.name($0) < MangaLanguage.name($1) }, id: \.self) { code in
            Button {
                MangaCatalog.setLanguage(code, for: id)
                chapters = []
                Task { await load() }
            } label: {
                if code == selected { Label(MangaLanguage.name(code), systemImage: "checkmark") } else { Text(MangaLanguage.name(code)) }
            }
        }
    }

    /// Opens a chapter in the reader, or hands it to the phone when only its publisher has it.
    private func open(_ chapter: MangaChapter, page: Int?) {
        if let url = chapter.externalURL {
            let site = chapter.externalSite ?? "the publisher's site"
            navigate(.webLink(chapter.label, Comics.words("This chapter is only on", isComic) + " \(site). Scan this with your phone to read it there.", url: url))
            return
        }
        guard picked != nil else { return }
        MangaReaderWindow.shared.open(MangaReaderSession(manga: current, chapters: chapters.filter { $0.externalURL == nil },
                                                         chapterID: chapter.id, page: page))
    }

    // MARK: Work

    /// Asks every source for this title and, unless one is open already, opens the best of them.
    private func findSources(refresh: Bool = false) async {
        // Coming back to the page: everything was already asked.
        if !refresh, !sources.rows.isEmpty, sources.isSettled, sources.rows.map(\.id) == sourceIDs { return }
        if !isComic, listing == nil, let start { listing = await tracking.listing(for: start) }
        guard !Task.isCancelled else { return }
        let names = current
        let subject = listing ?? AniListEntry(id: 0, kind: .manga, title: names.title, altTitles: names.altTitles ?? [])
        guard !subject.title.isEmpty else { return }
        let known = ((picked ?? start).flatMap { $0.sourceID.isEmpty ? nil : [$0] } ?? []) + (listing.map { tracking.known($0.id) } ?? [])
        async let asking: Void = sources.load(subject, known: known, side: side, refresh: refresh)
        // Slow sources shouldn't hold up reading: a moment after the first answer is enough to compare.
        while picked == nil, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            let settled = !sources.rows.isEmpty && sources.isSettled
            let waited = sources.firstHit.map { Date().timeIntervalSince($0) > (sources.hasOwnLanguage ? 2 : 12) } ?? false
            if settled || waited, picked == nil, let best = sources.best { show(best) }
            if settled || sourceIDs.isEmpty { break }
        }
        await asking
    }

    private func loadExtras() async {
        guard let id = listing?.id, id > 0 else { return }
        extrasFailed = false
        // A card carries only the basics of a title.
        if listing?.synopsis == nil, let full = await MangaTracking.full(id), listing?.id == id { listing = full }
        guard extras == nil else { return }
        do { extras = try await AniListAPI.extras(id) } catch { if !Task.isCancelled { extrasFailed = true } }
    }

    private func show(_ manga: MangaSummary) {
        if let listing { tracking.attach(listing, to: manga.id) }
        chapters = []
        isLoading = true
        error = nil
        detail = nil
        picked = manga
    }

    /// A source chosen by hand is also the first choice for the next title.
    private func pick(_ manga: MangaSummary) {
        guard manga.id != picked?.id else { return }
        AppSettings.shared[.mangaPreferredSource] = manga.sourceID
        show(manga)
    }

    private func refresh() async {
        refreshing = true
        defer { refreshing = false }
        await load(refresh: true)
        await findSources(refresh: true)
    }

    private func load(refresh: Bool = false) async {
        guard let manga = picked else { return }
        if chapters.isEmpty { isLoading = true }
        error = nil
        // AniList already described an extension's title.
        let described = listing != nil && MangaCatalog.source(manga.sourceID)?.kind == .extensionScript
        async let facts = described ? nil : try? MangaCatalog.detail(manga.id)
        do {
            let list = try await MangaCatalog.chapters(manga.id, refresh: refresh)
            guard picked?.id == manga.id, !Task.isCancelled else { return }
            chapters = list
        } catch {
            guard picked?.id == manga.id, !Task.isCancelled else { return }
            if chapters.isEmpty { self.error = error.localizedDescription }
        }
        isLoading = false
        if let found = await facts, picked?.id == manga.id { detail = found }
        if !isComic, AniListService.shared.isConnected || MALService.shared.isConnected { await tracking.link(current) }
    }
}

/// Where to read a title: every source, whether it has it, and how far it goes. Selecting one switches to its chapters.
struct MangaSourcesSection: View {
    let model: MangaSourcesModel
    let picked: String?
    let title: String
    var side = ReadingSide.manga
    let pick: (MangaSummary) -> Void
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 20) {
                Text("Sources").font(.harborRowTitle).foregroundStyle(theme.ink)
                if !model.isSettled { ProgressView() }
                Spacer()
                if Studio.on {
                    Button { navigate(.mangaByName(title, side: side)) } label: { Label("Search by another name", systemImage: "magnifyingglass") }.buttonStyle(.studio(size: .small))
                    Button { navigate(.mangaSources) } label: { Label("Add sources", systemImage: "plus") }.buttonStyle(.studio(size: .small))
                } else {
                    Chip(title: "Search by another name", symbol: "magnifyingglass") { navigate(.mangaByName(title, side: side)) }
                    Chip(title: "Add sources", symbol: "plus") { navigate(.mangaSources) }
                }
            }
            .focusSection()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 540), spacing: 20)], alignment: .leading, spacing: 16) {
                ForEach(model.rows) { row in
                    Button { if let hit = row.hit { pick(hit) } } label: {
                        ListRowLabel(symbol: row.id == picked ? "checkmark.circle.fill" : "circle", title: row.source.name, detail: row.status)
                    }
                    .buttonStyle(ListRowButtonStyle(selected: row.id == picked))
                    .disabled(row.hit == nil)
                }
            }
            .focusSection()
            if model.isSettled, !model.rows.isEmpty, !model.rows.contains(where: { $0.hit != nil }) {
                Text("None of your sources has this one under its usual names. Add another source, or search by another name.")
                    .font(.harborCaption).foregroundStyle(theme.inkMuted)
            }
        }
        .padding(.horizontal, Metrics.gutter)
    }
}
