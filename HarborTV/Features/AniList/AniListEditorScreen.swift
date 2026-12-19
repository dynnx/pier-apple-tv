import SwiftUI

extension Route {
    /// `manga` is the source's title behind the entry; with it, a wrong match can be corrected.
    static func aniListEditor(_ entry: AniListEntry, manga: MangaSummary? = nil) -> Route {
        Route(id: "anilist-edit:\(entry.id)") { AniListEditorScreen(entry: entry, manga: manga) }
    }
    static func aniListMatch(_ manga: MangaSummary) -> Route { Route(id: "anilist-match:\(manga.id)") { AniListMatchScreen(manga: manga) } }
    /// For a title whose AniList entry still has to be looked up.
    static func aniListLookup(id: String, manga: MangaSummary? = nil, _ lookup: @escaping () async -> AniListEntry?) -> Route {
        Route(id: "anilist-lookup:\(id)") { AniListLookupScreen(manga: manga, lookup: lookup) }
    }
}

/// Status, progress and score of one AniList entry. Nothing is sent until Save.
struct AniListEditorScreen: View {
    let entry: AniListEntry
    var manga: MangaSummary? = nil

    @State private var status: AniListStatus
    @State private var progress: Int
    @State private var score: Double
    @State private var isSaving = false
    @State private var failure: String?
    @FocusState private var isOnSave: Bool
    @State private var confirmRemove = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init(entry: AniListEntry, manga: MangaSummary? = nil) {
        self.entry = entry
        self.manga = manga
        _status = State(initialValue: entry.status ?? .planning)
        _progress = State(initialValue: entry.progress)
        _score = State(initialValue: entry.score)
    }

    private var limit: Int { max(entry.total ?? entry.released ?? 9999, entry.progress) }

    var body: some View {
        Group {
            if Studio.on { studio } else { classic }
        }
        .onChange(of: status) { _, now in if now == .completed, let total = entry.total { progress = total } }
        .confirmationDialog("Remove \(entry.title) from your AniList?", isPresented: Binding(get: { confirmRemove && !Studio.on }, set: { confirmRemove = $0 }), titleVisibility: .visible) {
            Button("Remove", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        } message: { Text("Its progress and score on AniList are deleted.") }
        .fullScreenCover(isPresented: Binding(get: { confirmRemove && Studio.on }, set: { confirmRemove = $0 })) {
            StudioDialog(title: "Remove \(entry.title) from your AniList?", message: "Its progress and score on AniList are deleted.") {
                HStack(spacing: 16) {
                    Button("Cancel") { confirmRemove = false }.buttonStyle(.studio(.secondary))
                    Button("Remove") { confirmRemove = false; remove() }.buttonStyle(.studio(.danger))
                }
            }
            .environment(\.theme, theme)
            .presentationBackground(.clear)
        }
    }

    private var statusRow: some View {
        PickerRow(symbol: status.symbol, title: "Status", options: AniListStatus.allCases, selection: $status) { $0.title(entry.kind) }
    }

    private var progressRow: some View {
        AniListStepper(title: entry.kind == .anime ? "Episodes watched" : "Chapters read",
                       value: entry.total.map { "\(progress) of \($0)" } ?? "\(progress)",
                       steps: [-10, -1, 1, 10].map { step in (step > 0 ? "+\(step)" : "\(step)", { progress = min(limit, max(0, progress + step)) }) })
    }

    private var scoreRow: some View {
        AniListStepper(title: "Score", value: score > 0 ? String(format: "%.1f", score) : "Not scored",
                       steps: [("−1", { change(-1) }), ("−½", { change(-0.5) }), ("+½", { change(0.5) }), ("+1", { change(1) })])
    }

    private var studio: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 70) {
                MangaCoverArt(manga: entry.summary, maxWidth: 800)
                    .frame(width: 360, height: 540)
                    .clipShape(RoundedRectangle(cornerRadius: Studio.groupRadius, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 32) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(entry.title).font(.studioTitle(Studio.titleSize)).foregroundStyle(theme.ink).lineLimit(2)
                        Text((["AniList"] + [entry.year.map(String.init), entry.total.map { "\($0) \(entry.unit)s" }].compactMap { $0 }).joined(separator: ", "))
                            .font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    StudioGroup {
                        statusRow
                        progressRow
                        scoreRow
                    }
                    if let failure { SettingsOutcomeLine(outcome: .failed(failure)) }
                    HStack(spacing: 16) {
                        Button(isSaving ? "Saving…" : "Save", action: save).buttonStyle(.studio(.primary)).disabled(isSaving).focused($isOnSave)
                        Button("Cancel") { dismiss() }.buttonStyle(.studio(.secondary))
                    }
                    // As wide as the rows, or going down from their right side jumps over it.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                    .defaultFocus($isOnSave, true, priority: .userInitiated)
                    StudioGroup {
                        if let manga {
                            Button { navigate(.aniListMatch(manga)) } label: {
                                ListRowLabel(symbol: "arrow.left.arrow.right", title: "This is a different title", showsChevron: true)
                            }
                            .buttonStyle(ListRowButtonStyle())
                        }
                        Button { navigate(.aniListPage(entry)) } label: { ListRowLabel(symbol: "qrcode", title: "Open on AniList", showsChevron: true) }
                            .buttonStyle(ListRowButtonStyle())
                        if entry.entryID != nil {
                            Button { confirmRemove = true } label: { ListRowLabel(symbol: "trash", title: "Remove from my list") }
                                .buttonStyle(ListRowButtonStyle())
                                .disabled(isSaving)
                        }
                    }
                }
                .frame(maxWidth: 1100, alignment: .leading)
                .focusSection()
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var classic: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 70) {
                VStack(alignment: .leading, spacing: 18) {
                    MangaCoverArt(manga: entry.summary, maxWidth: 800)
                        .frame(width: 320, height: 480)
                        .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                    Text(entry.title).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(3)
                    Text([entry.year.map(String.init), entry.total.map { "\($0) \(entry.unit)s" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.harborCaption).foregroundStyle(theme.inkSubtle)
                }
                .frame(width: 400, alignment: .leading)
                VStack(alignment: .leading, spacing: 18) {
                    Text("AniList").font(.harborTitle).foregroundStyle(theme.ink)
                    statusRow
                    progressRow
                    scoreRow
                    if let failure { SettingsOutcomeLine(outcome: .failed(failure)) }
                    HStack(spacing: 20) {
                        Button(isSaving ? "Saving…" : "Save", action: save).buttonStyle(HarborButtonStyle(.primary)).disabled(isSaving).focused($isOnSave)
                        Button("Cancel") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary))
                    }
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                    .defaultFocus($isOnSave, true, priority: .userInitiated)
                    if let manga {
                        Button { navigate(.aniListMatch(manga)) } label: {
                            ListRowLabel(symbol: "arrow.left.arrow.right", title: "This is a different title", showsChevron: true)
                        }
                        .buttonStyle(ListRowButtonStyle())
                    }
                    Button { navigate(.aniListPage(entry)) } label: { ListRowLabel(symbol: "qrcode", title: "Open on AniList", showsChevron: true) }
                        .buttonStyle(ListRowButtonStyle())
                    if entry.entryID != nil {
                        Button { confirmRemove = true } label: { ListRowLabel(symbol: "trash", title: "Remove from my list") }
                            .buttonStyle(ListRowButtonStyle())
                            .disabled(isSaving)
                    }
                }
                .frame(maxWidth: 1000, alignment: .leading)
                .focusSection()
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func change(_ step: Double) { score = min(10, max(0, score + step)) }

    private func save() {
        isSaving = true
        Task { finish(await AniListLibrary.shared.update(entry, status: status, progress: progress, score: score == entry.score ? nil : score) != nil) }
    }

    private func remove() {
        isSaving = true
        Task { finish(await AniListLibrary.shared.remove(entry)) }
    }

    private func finish(_ ok: Bool) {
        isSaving = false
        if ok { dismiss() } else { failure = AniListLibrary.shared.failure ?? "AniList didn't save that." }
    }
}

/// A value with buttons that move it.
private struct AniListStepper: View {
    let title: String
    let value: String
    let steps: [(label: String, act: () -> Void)]
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.ink)
                Text(value).font(.studio(Studio.metaSize)).monospacedDigit().foregroundStyle(theme.inkMuted)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 16)
            ForEach(steps, id: \.label) { step in
                Button(step.label, action: step.act).buttonStyle(.studio(.secondary, size: .small)).accessibilityLabel("\(title) \(step.label)")
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .focusSection()
    }

    private var classic: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.harborLabel).foregroundStyle(theme.ink)
                Text(value).font(.harborCaption).monospacedDigit().foregroundStyle(theme.inkMuted)
            }
            Spacer()
            ForEach(steps, id: \.label) { step in
                Button(step.label, action: step.act).buttonStyle(ChipButtonStyle()).accessibilityLabel("\(title) \(step.label)")
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
        .background(theme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .focusSection()
    }
}

private struct AniListLookupScreen: View {
    let manga: MangaSummary?
    let lookup: () async -> AniListEntry?
    @State private var entry: AniListEntry?
    @State private var missing = false
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        if let entry {
            AniListEditorScreen(entry: entry, manga: manga)
        } else if missing {
            StatusView(symbol: "questionmark.circle", title: "Not found on AniList", message: "AniList has no entry by this name, or couldn't be reached.",
                       actionTitle: manga == nil ? nil : "Match it by hand", action: manga.map { manga in { navigate(.aniListMatch(manga)) } })
        } else {
            Group {
                if Studio.on { skeleton } else { LoadingView(caption: "Looking on AniList") }
            }
            .task { entry = await lookup(); missing = entry == nil }
        }
    }

    private var skeleton: some View {
        HStack(alignment: .top, spacing: 70) {
            StudioSkeleton(radius: Studio.groupRadius).frame(width: 360, height: 540)
            VStack(alignment: .leading, spacing: 32) {
                Text("Looking on AniList").font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted)
                StudioSkeleton(radius: 12).frame(width: 520, height: 44)
                StudioSkeleton(radius: Studio.groupRadius).frame(height: 260)
            }
            .frame(maxWidth: 1100, alignment: .leading)
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.vertical, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Picks the AniList entry for a source's manga by hand.
struct AniListMatchScreen: View {
    let manga: MangaSummary
    @State private var query: String
    @State private var hits: [AniListEntry] = []
    @State private var isSearching = false
    @Environment(\.dismiss) private var dismiss

    init(manga: MangaSummary) {
        self.manga = manga
        _query = State(initialValue: manga.title)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                RoomTitle(title: "Match on AniList", subtitle: "Choose the entry that \(manga.title) should update.").padding(.bottom, 16)
                Group {
                    TextField("Title", text: $query).font(.harborBody).autocorrectionDisabled()
                    if isSearching, hits.isEmpty {
                        if Studio.on {
                            ForEach(0..<4, id: \.self) { _ in StudioSkeleton().frame(height: 140) }
                        } else {
                            ProgressView().frame(maxWidth: .infinity).padding(40)
                        }
                    }
                    ForEach(hits) { hit in
                        Button { choose(hit) } label: {
                            HStack(spacing: 24) {
                                MangaCoverArt(manga: hit.summary).frame(width: 72, height: 108).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                ListRowLabel(title: hit.title, detail: [hit.year.map(String.init), hit.total.map { "\($0) chapters" }].compactMap { $0 }.joined(separator: Studio.on ? ", " : " · "),
                                             checked: MangaTracking.shared.links[manga.id]?.anilistID == hit.id)
                            }
                        }
                        .buttonStyle(ListRowButtonStyle())
                    }
                    Button { choose(nil) } label: { ListRowLabel(symbol: "nosign", title: "Don't track this title") }
                        .buttonStyle(ListRowButtonStyle())
                }
                .frame(maxWidth: 1200, alignment: .leading)
                .padding(.horizontal, Metrics.gutter)
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, query.count > 1 else { return }
            isSearching = true
            if let found = try? await AniListAPI.search(query, .manga), !Task.isCancelled { hits = found }
            isSearching = false
        }
    }

    private func choose(_ entry: AniListEntry?) {
        MangaTracking.shared.choose(entry, for: manga.id)
        dismiss()
    }
}
