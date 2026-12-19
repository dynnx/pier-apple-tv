import SwiftUI

/// The stream picker for a movie or an episode: live results from every stream addon and the user's media
/// servers, grouped by quality, with the best pick on top. Owner of `Destinations.streams`.
struct StreamPickerView: View {
    @State private var model: StreamPickerModel
    @State private var didFocusList = false
    @FocusState private var focus: PlayPickerFocus?
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @Environment(\.dismiss) private var dismiss

    /// - Parameter autoPlay: nil follows the Play press that opened the screen (`PlayActions.play`); true or false forces it.
    init(item: MediaItem, episode: Episode?, episodes: [Episode], autoPlay: Bool? = nil) {
        _model = State(initialValue: StreamPickerModel(item: item, episode: episode, episodes: episodes, autoPlay: autoPlay))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if Studio.on { studio } else { classic }
        }
        .ignoresSafeArea(edges: .top)
        .defaultFocus($focus, model.isAutoActive ? .autoPrimary : model.firstFocusID.map { .row($0) })
        .onExitCommand(perform: model.isAutoActive ? { model.cancelAuto() } : nil)
        .task { model.start() }
        .onDisappear { model.stop() }
        .onChange(of: model.firstFocusID) { _, id in focusList(id) }
        .onChange(of: model.auto) { _, state in
            switch state {
            case .off:
                didFocusList = false
                focusList(model.firstFocusID)
            case .searching, .exhausted: focus = .autoSecondary
            case .starting: focus = .autoPrimary
            }
        }
        .onChange(of: model.shouldDismiss) { _, leave in if leave { dismiss() } }
        .alert("Play this torrent?", isPresented: Binding(get: { model.askingAbout != nil }, set: { if !$0 { model.askingAbout = nil } }),
               presenting: model.askingAbout) { stream in
            Button("Play") { model.agreeToTorrents(stream) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(TorrentEngine.notice)
        }
    }

    @ViewBuilder
    private var studio: some View {
        theme.canvas.ignoresSafeArea()
        if model.isAutoActive {
            StudioHeroArt(url: model.item.backdrop ?? model.episode?.thumbnail ?? model.item.poster, height: 1080).ignoresSafeArea()
            PlayAutoStage(model: model, focus: $focus).padding(.horizontal, Metrics.gutter)
        } else {
            HStack(alignment: .top, spacing: 48) {
                PlayPickerSide(model: model).frame(width: 420, alignment: .leading)
                sources.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 70)
        }
    }

    @ViewBuilder
    private var classic: some View {
        // Full-screen, evenly dimmed artwork: the source list scrolls the whole height, so the backdrop must not end part-way down.
        Color.clear
            .overlay {
                RemoteImage(url: model.item.backdrop ?? model.episode?.thumbnail ?? model.item.poster, maxPixel: 1920) { theme.canvas }
            }
            .overlay(theme.canvas.opacity(0.74))
            .clipped()
            .ignoresSafeArea()
        HStack(alignment: .top, spacing: 64) {
            PlayPickerSidebar(model: model)
                .frame(width: 470, alignment: .leading)
            Group {
                if model.isAutoActive {
                    PlayAutoCard(model: model, focus: $focus)
                } else {
                    sources
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 70)
    }

    /// Lands focus on the best row once, when the first rows arrive; after that the viewer is in charge.
    private func focusList(_ id: String?) {
        guard !didFocusList, !model.isAutoActive, let id else { return }
        didFocusList = true
        focus = .row(id)
    }

    // MARK: List

    @ViewBuilder
    private var sources: some View {
        if model.hasNoStreamAddons && model.copies.isEmpty {
            if model.copiesLoaded {
                StatusView(symbol: "puzzlepiece.extension",
                           title: "No streaming sources yet",
                           message: "Pier needs at least one stream addon before it can play \(model.item.title). Install one in Addons, then come back.",
                           actionTitle: "Open addons") { navigate(.settings("addons")) }
            } else {
                LoadingView(caption: "Looking for sources")
            }
        } else {
            VStack(alignment: .leading, spacing: 18) {
                filterRail
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Studio.on ? 0 : 12) {
                        banners
                        if !model.copies.isEmpty {
                            sectionHeader("Your servers", count: model.copies.count)
                            ForEach(model.copies) { copy in
                                PlayServerRow(copy: copy, model: model, focus: $focus).playListRow(isFirst: copy.id == model.copies.first?.id)
                            }
                        }
                        ForEach(model.groups) { group in
                            sectionHeader(group.title, count: group.id == "best" ? nil : group.streams.count)
                            ForEach(group.streams) { stream in
                                PlayStreamRow(stream: stream, model: model, focus: $focus) { navigate(.settings($0)) }
                                    .playListRow(isFirst: stream.id == group.streams.first?.id)
                            }
                        }
                        footer
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 80)
                }
                .focusSection()
            }
        }
    }

    @ViewBuilder
    private func sectionHeader(_ title: String, count: Int?) -> some View {
        if Studio.on {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(theme.ink)
                if let count { Text(String(count)).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).monospacedDigit() }
            }
            .padding(.top, 30).padding(.bottom, 10)
            .padding(.leading, 24)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        } else {
            classicHeader(title, count: count)
        }
    }

    private func classicHeader(_ title: String, count: Int?) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.harborCaption).fontWeight(.bold).foregroundStyle(theme.ink)
            if let count { Text(String(count)).font(.harborCaption).foregroundStyle(theme.inkSubtle) }
        }
        .padding(.top, 18)
        .padding(.leading, 6)
    }

    private var filterRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                Chip(title: "All", selected: !model.hasFilters) { model.clearFilters() }
                if model.cachedCount > 0 {
                    Chip(title: "Cached only · \(model.cachedCount)", symbol: "bolt.fill", selected: model.cachedOnly) { model.cachedOnly.toggle() }
                }
                ForEach(model.resolutionOptions, id: \.resolution) { option in
                    Chip(title: "\(option.resolution.rawValue) · \(option.count)", selected: model.resolution == option.resolution) {
                        model.resolution = model.resolution == option.resolution ? nil : option.resolution
                    }
                }
                if model.addonOptions.count > 1 {
                    ForEach(model.addonOptions, id: \.status.id) { option in
                        Chip(title: "\(option.status.name) · \(option.count)", selected: model.addonURL == option.status.id) {
                            model.addonURL = model.addonURL == option.status.id ? nil : option.status.id
                        }
                    }
                }
                Chip(title: model.sortMode == .harbor ? "Pier pick" : "Addon order", symbol: "arrow.up.arrow.down") { model.toggleSort() }
                Chip(title: "Refresh", symbol: "arrow.clockwise") { model.refresh() }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    @ViewBuilder
    private var banners: some View {
        if Studio.on { VStack(spacing: 16) { bannerList }.padding(.top, hasBanner ? 12 : 0) } else { bannerList }
    }

    private var hasBanner: Bool { model.failure != nil || model.onlyUnsupported || model.collection.preferenceFellBack }

    @ViewBuilder
    private var bannerList: some View {
        if let failure = model.failure {
            PlayPickerBanner(symbol: "exclamationmark.triangle.fill", message: failure.message, isError: true) {
                if let next = failure.suggestion {
                    Button { model.select(next) } label: { Label("Try \(next.titleLine)", systemImage: "play.fill") }
                        .buttonStyle(HarborButtonStyle(.primary, compact: true))
                }
                if let section = failure.settingsSection, let label = failure.settingsLabel {
                    Button(label) { navigate(.settings(section)) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
                }
                Button("Dismiss") { model.dismissFailure() }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
            }
        }
        if model.onlyUnsupported {
            PlayPickerBanner(symbol: "lock.fill", message: unsupportedMessage) {
                if let remedy = unsupportedRemedy {
                    Button(remedy.label) { navigate(.settings(remedy.section)) }.buttonStyle(HarborButtonStyle(.primary, compact: true))
                }
            }
        }
        if model.collection.preferenceFellBack {
            PlayPickerBanner(symbol: "line.3.horizontal.decrease.circle", message: "No sources match your saved filter. Showing all sources.") {
                EmptyView()
            }
        }
    }

    private var unsupportedReasons: [String] {
        var seen: Set<String> = []
        return model.collection.streams.compactMap(\.playability.reason).filter { seen.insert($0).inserted }
    }
    private var unsupportedRemedy: (section: String, label: String)? {
        unsupportedReasons.lazy.compactMap(StreamPickerModel.remedy).first
    }
    private var unsupportedMessage: String {
        let reason = unsupportedReasons.first { StreamPickerModel.remedy(for: $0) != nil } ?? unsupportedReasons.first
        return "None of these sources can play on Apple TV yet. \(reason ?? "")".trimmingCharacters(in: .whitespaces)
    }

    @ViewBuilder
    private var footer: some View {
        let collection = model.collection
        if model.isLoading, Studio.on, collection.streams.isEmpty, model.copies.isEmpty {
            PlayPickerSkeleton()
        } else if model.isLoading {
            HStack(spacing: 18) {
                ProgressView()
                Text(collection.streams.isEmpty ? "Looking for sources" : "More sources are still arriving")
                    .font(.harborLabel).foregroundStyle(theme.inkMuted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, collection.streams.isEmpty && model.copies.isEmpty ? 140 : 28)
        } else if collection.streams.isEmpty {
            if model.copies.isEmpty { emptyState }
        } else if model.visibleStreams.isEmpty {
            StatusView(symbol: "line.3.horizontal.decrease.circle", title: "No sources match these filters",
                       actionTitle: "Clear filters") { model.clearFilters() }
        }
        if !collection.streams.isEmpty || !model.copies.isEmpty { hiddenRows }
    }

    /// What the rules and the settings left out, at the end of the list.
    @ViewBuilder
    private var hiddenRows: some View {
        let fakes = model.collection.hiddenAsFake.count
        let settings = model.collection.hiddenBySettings.count
        if fakes + settings > 0 {
            VStack(spacing: 12) {
                if fakes > 0 {
                    hiddenRow("eye.slash", "\(fakes) hidden as fake or mismatched", "See what they are and why they are not in the list")
                }
                if settings > 0 {
                    hiddenRow("slider.horizontal.3", "\(settings) hidden by your settings", "Quality, size, language and the other rules you set")
                }
            }
            .padding(.top, Studio.on ? 40 : 24)
        }
    }

    private func hiddenRow(_ symbol: String, _ title: String, _ detail: String) -> some View {
        Button(action: openHidden) {
            ListRowLabel(symbol: symbol, title: title, detail: detail, showsChevron: true)
        }
        .buttonStyle(ListRowButtonStyle())
    }

    private func openHidden() {
        navigate(Route(id: "streams-hidden:\(model.item.id):\(model.episode?.id ?? "")") { [model] in StreamHiddenView(model: model) })
    }

    /// Upstream's empty ladder: retry, then widen the trust filter step by step.
    private var emptyState: some View {
        let dropped = model.collection.hiddenAsFake.count
        let recordings = model.collection.cinemaRecordings
        let failed = model.collection.failedAddons
        var title = "No sources found"
        var message = "Pier asked \(model.collection.addons.count == 1 ? "1 addon" : "\(model.collection.addons.count) addons") and got nothing back."
        if recordings > 0 {
            title = "Only cinema recordings so far"
            message = recordings == 1 ? "1 source was filmed or copied in a cinema, and you chose to hide those."
                : "\(recordings) sources were filmed or copied in a cinema, and you chose to hide those."
        } else if dropped > 0 {
            title = "Strict filters dropped everything"
            message = dropped == 1 ? "Pier dropped 1 suspicious or mismatched result." : "Pier dropped \(dropped) suspicious or mismatched results."
        } else if !failed.isEmpty {
            message = "\(failed.map(\.name).joined(separator: ", ")) did not answer. Try again in a moment."
        } else if !DebridAccounts.shared.hasAny {
            message += " A debrid service or more stream addons usually turn up results."
        }
        return VStack(spacing: Studio.on ? 0 : 20) {
            if Studio.on {
                StudioEmpty(symbol: "magnifyingglass", title: title, message: message).padding(.bottom, -40)
            } else {
                Image(systemName: "magnifyingglass").font(.system(size: 64, weight: .light)).foregroundStyle(theme.inkSubtle)
                Text(title).font(.harborRowTitle).foregroundStyle(theme.ink)
                Text(message).font(.harborBody).foregroundStyle(theme.inkMuted).multilineTextAlignment(.center).frame(maxWidth: 820)
            }
            HStack(spacing: 20) {
                if recordings > 0 {
                    Button("Show them") { model.refresh(filterLevel: model.widenedTo, recordings: true) }.buttonStyle(HarborButtonStyle(.primary))
                        .focused($focus, equals: .emptyAction)
                } else if dropped > 0, model.filterLevel == .strict {
                    Button("Search wider") { model.refresh(filterLevel: .balanced) }.buttonStyle(HarborButtonStyle(.primary))
                        .focused($focus, equals: .emptyAction)
                    Button("Show everything") { model.refresh(filterLevel: .off) }.buttonStyle(HarborButtonStyle(.secondary))
                } else if dropped > 0, model.filterLevel == .balanced {
                    Button("Show everything") { model.refresh(filterLevel: .off) }.buttonStyle(HarborButtonStyle(.primary))
                        .focused($focus, equals: .emptyAction)
                } else {
                    Button("Try again") { model.refresh(filterLevel: model.widenedTo) }.buttonStyle(HarborButtonStyle(.primary))
                        .focused($focus, equals: .emptyAction)
                    if !DebridAccounts.shared.hasAny {
                        Button("Set up a debrid service") { navigate(.settings("debrid")) }.buttonStyle(HarborButtonStyle(.secondary))
                    }
                }
                if dropped + recordings > 0 {
                    Button("See what was hidden", action: openHidden).buttonStyle(HarborButtonStyle(.secondary))
                }
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 70)
        .focusSection()
    }
}

/// The left column: what is about to play, where it resumes, and how each addon is doing.
private struct PlayPickerSidebar: View {
    let model: StreamPickerModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            RemoteImage(url: model.item.poster, maxPixel: 500) { PosterFallback(item: model.item) }
                .frame(width: 190, height: 285)
                .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 20, y: 12)
            VStack(alignment: .leading, spacing: 8) {
                Text(model.item.title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(3).minimumScaleFactor(0.7)
                if let line = model.episodeLine {
                    Text(line).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(2)
                } else if let year = model.item.yearText {
                    Text(year).font(.harborBody).foregroundStyle(theme.inkMuted)
                }
            }
            if let resume = model.resumeSeconds {
                VStack(alignment: .leading, spacing: 12) {
                    Chip(title: "Resume from \(PlayPickerFormat.clock(resume))", symbol: "play.fill", selected: !model.startOver) { model.startOver = false }
                    Chip(title: "Start over", symbol: "arrow.counterclockwise", selected: model.startOver) { model.startOver = true }
                }
                .focusSection()
            }
            Text(model.summaryLine).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2)
            VStack(alignment: .leading, spacing: 8) {
                let statuses = model.collection.addons
                ForEach(statuses.prefix(7)) { PlayAddonStatusChip(status: $0) }
                if statuses.count > 7 {
                    Text("+\(statuses.count - 7) more addons").font(.harborTiny).foregroundStyle(theme.inkSubtle).padding(.leading, 6)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Studio's left column: a still, what is about to play, where it resumes, and how each addon is doing.
private struct PlayPickerSide: View {
    let model: StreamPickerModel
    @Environment(\.theme) private var theme

    var body: some View {
        let still = model.episode?.thumbnail ?? model.item.backdrop
        VStack(alignment: .leading, spacing: 24) {
            StudioArt(title: model.item.title, image: still ?? model.item.poster,
                      size: still == nil ? CGSize(width: 176, height: 264) : CGSize(width: 420, height: 236))
                .clipShape(RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                if let episode = model.episode {
                    Text("\(model.item.title) · \(episode.code)").font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted).lineLimit(1)
                }
                Text(model.episode?.title.nilIfEmpty ?? model.item.title).font(.studioTitle(36)).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.75)
                if model.episode == nil, let year = model.item.yearText {
                    Text(year).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted)
                }
            }
            if let resume = model.resumeSeconds { PlayResumeChoice(model: model, seconds: resume) }
            VStack(alignment: .leading, spacing: 8) {
                Text(model.summaryLine).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted).lineLimit(2).padding(.bottom, 6)
                let statuses = model.collection.addons
                ForEach(statuses.prefix(7)) { PlayAddonStatusChip(status: $0) }
                if statuses.count > 7 {
                    Text("+\(statuses.count - 7) more addons").font(.studio(Studio.microSize)).foregroundStyle(theme.inkMuted)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Studio's rows while the first addon has yet to answer.
private struct PlayPickerSkeleton: View {
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { _ in
                HStack(spacing: 24) {
                    StudioSkeleton(radius: 8).frame(width: 84, height: 28).frame(width: 116, alignment: .leading)
                    VStack(alignment: .leading, spacing: 12) {
                        StudioSkeleton(radius: 6).frame(width: 440, height: 22)
                        StudioSkeleton(radius: 6).frame(width: 300, height: 18)
                    }
                    Spacer(minLength: 0)
                    StudioSkeleton(radius: 6).frame(width: 90, height: 20)
                }
                .padding(.horizontal, 24).padding(.vertical, 24)
            }
        }
        .padding(.top, 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Looking for sources")
    }
}
