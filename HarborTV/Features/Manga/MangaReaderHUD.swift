import SwiftUI

/// The reader's overlay: where you are, and the switches for layout, direction and chapters.
struct MangaReaderHUD: View {
    @Bindable var model: MangaReaderModel
    let close: () -> Void
    @Environment(\.theme) private var theme
    @FocusState private var focused: Control?

    @State private var section = Section.main
    @State private var sources = MangaSourcesModel()

    private enum Control: Hashable { case mode, retry, done, chapter(String) }
    private enum Section { case main, chapters, sources, bookmarks, comfort }
    @State private var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            Spacer()
            panel
        }
        .background {
            if !Studio.on {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.75), location: 0), .init(color: .clear, location: 0.3),
                    .init(color: .clear, location: 0.5), .init(color: .black.opacity(0.9), location: 1),
                ], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            }
        }
        .defaultFocus($focused, isFailed ? .retry : .mode)
        .onAppear { focused = isFailed ? .retry : .mode }
    }

    private var isFailed: Bool { if case .failed = model.phase { return true } else { return false } }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.manga.title).font(.harborRowTitle).foregroundStyle(.white).lineLimit(1)
            Text(model.chapter?.label ?? "").font(.harborLabel).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, Studio.on ? 48 : 60)
        .readerBar(.top)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 26) {
            if model.pageCount > 0 {
                HStack(spacing: 24) {
                    Text("Page \(model.pageLabel) of \(model.pageCount)")
                        .font(.harborLabel).monospacedDigit().foregroundStyle(.white)
                    GeometryReader { geo in
                        let fraction = CGFloat(model.page + 1) / CGFloat(max(1, model.pageCount))
                        ZStack(alignment: model.rtl && model.mode != .strip ? .trailing : .leading) {
                            Capsule().fill(.white.opacity(0.2))
                            Capsule().fill(Studio.on ? .white : theme.accent).frame(width: max(8, geo.size.width * min(1, fraction)))
                        }
                    }
                    .frame(height: Studio.on ? 5 : 8)
                    Text("\(Comics.words("Chapter", model.isComic)) \(model.chapterIndex + 1) of \(model.chapters.count)")
                        .font(.harborCaption).monospacedDigit().foregroundStyle(.white.opacity(0.65))
                }
            }
            if model.isShuffled, section == .main {
                HStack(spacing: 20) {
                    Image(systemName: "shuffle").foregroundStyle(Studio.on ? .white : theme.accent)
                    Text("\(MangaCatalog.source(model.manga.sourceID)?.name ?? "This source") sends pages out of order. Pick another under Source.")
                        .font(.harborLabel).foregroundStyle(.white)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 20) {
                        switch section {
                        case .main: mainButtons
                        case .chapters: chapterButtons
                        case .sources: sourceButtons
                        case .bookmarks: bookmarkButtons
                        case .comfort: comfortButtons
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.vertical, 24)
                }
                .scrollClipDisabled()
                .frame(height: 120)
                .onChange(of: section) { _, now in
                    guard now == .chapters, let id = model.chapter?.id else { return }
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .padding(.horizontal, -Metrics.gutter)
            .padding(.vertical, -24)
            Text(hint).font(Studio.on ? .studio(Studio.metaSize) : .harborTiny).foregroundStyle(.white.opacity(Studio.on ? 0.65 : 0.5))
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.bottom, Studio.on ? 44 : 54)
        .readerBar(.bottom)
        .focusSection()
    }

    private func show(_ next: Section) {
        section = next
        model.leaveMenu = next == .main ? nil : { show(.main) }
        switch next {
        case .main: focused = isFailed ? .retry : .mode
        case .chapters: focused = model.chapter.map { .chapter($0.id) }
        default: focused = .done
        }
    }

    @ViewBuilder
    private var mainButtons: some View {
        if isFailed {
            Button { model.retry(); model.hudVisible = false } label: { Label("Try again", systemImage: "arrow.clockwise") }
                .buttonStyle(HarborButtonStyle(.primary, compact: true))
                .focused($focused, equals: .retry)
        }
        Button(action: nextLayout) {
            Label(MangaLayout.isPicked(model.manga.id) ? model.mode.title : "Chosen for you: \(model.mode.title.lowercased())", systemImage: model.mode.symbol)
        }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            .focused($focused, equals: .mode)
        if model.mode != .strip {
            Button { model.rtl.toggle() } label: {
                Label(model.rtl ? "Right to left" : "Left to right", systemImage: model.rtl ? "arrow.left" : "arrow.right")
            }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        }
        if model.mode == .double {
            Button { model.singleCover.toggle() } label: {
                Label(model.singleCover ? "Cover alone" : "Cover paired", systemImage: "rectangle.portrait.lefthalf.inset.filled")
            }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        }
        if model.mode == .strip {
            Button { model.hudVisible = false; model.setScrolling(true) } label: { Label("Scroll by itself", systemImage: "play.fill") }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        }
        Button { show(.chapters) } label: { Label(Comics.words("Chapters", model.isComic), systemImage: "list.bullet") }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        if Comics.sources(model.isComic ? .comics : .manga).count > 1 {
            Button { show(.sources) } label: { Label("Source", systemImage: "books.vertical") }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        }
        Button { show(.bookmarks) } label: { Label("Bookmarks", systemImage: model.bookmark == nil ? "bookmark" : "bookmark.fill") }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        Button { show(.comfort) } label: { Label("Look", systemImage: "sun.min") }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        Button { model.autoNext.toggle() } label: {
            Label(Comics.words(model.autoNext ? "Auto next chapter" : "Ask before next chapter", model.isComic), systemImage: "forward.end")
        }
        .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        Button { model.openPreviousChapter() } label: { Label(Comics.words("Previous chapter", model.isComic), systemImage: "chevron.left") }
            .buttonStyle(HarborButtonStyle(.ghost, compact: true))
            .disabled(!model.hasPreviousChapter)
        Button { model.openNextChapter() } label: { Label(Comics.words("Next chapter", model.isComic), systemImage: "chevron.right") }
            .buttonStyle(HarborButtonStyle(.ghost, compact: true))
            .disabled(!model.hasNextChapter)
        Button(action: close) { Label("Close reader", systemImage: "xmark") }
            .buttonStyle(HarborButtonStyle(.ghost, compact: true))
    }

    private var doneButton: some View {
        Button { show(.main) } label: { Label("Done", systemImage: "chevron.left") }
            .buttonStyle(HarborButtonStyle(.primary, compact: true))
            .focused($focused, equals: .done)
    }

    @ViewBuilder
    private var chapterButtons: some View {
        doneButton
        ForEach(Array(model.chapters.enumerated()), id: \.element.id) { index, chapter in
            Button {
                model.openChapter(index)
                model.hudVisible = false
            } label: {
                if MangaLibraryStore.shared.isRead(chapter, in: model.manga.id) { Label(chapter.shortLabel, systemImage: "checkmark") } else { Text(chapter.shortLabel) }
            }
            .buttonStyle(ChipButtonStyle(selected: index == model.chapterIndex))
            .focused($focused, equals: .chapter(chapter.id))
            .id(chapter.id)
        }
    }

    /// Goes on reading the same chapter from another source.
    @ViewBuilder
    private var sourceButtons: some View {
        doneButton.task {
            guard sources.rows.isEmpty else { return }
            let tracking = MangaTracking.shared, manga = model.manga
            let found = model.isComic ? nil : await tracking.listing(for: manga)
            let listing = found ?? AniListEntry(id: 0, kind: .manga, title: manga.title, altTitles: manga.altTitles ?? [])
            await sources.load(listing, known: [manga] + (listing.id > 0 ? tracking.known(listing.id) : []), side: model.isComic ? .comics : .manga)
            if listing.id > 0 { for hit in sources.rows.compactMap(\.hit) { tracking.attach(listing, to: hit.id) } }
        }
        if sources.rows.isEmpty { ProgressView() }
        ForEach(sources.rows) { row in
            Button {
                guard let hit = row.hit, hit.id != model.manga.id else { return }
                model.hudVisible = false
                Task { await model.move(to: hit) }
            } label: { Text("\(row.source.name) · \(row.status)") }
                .buttonStyle(ChipButtonStyle(selected: row.id == model.manga.sourceID))
                .disabled(row.hit == nil)
        }
    }

    @ViewBuilder
    private var bookmarkButtons: some View {
        doneButton
        Button { model.toggleBookmark() } label: {
            Label(model.bookmark == nil ? "Bookmark page \(model.page + 1)" : "Remove this bookmark", systemImage: model.bookmark == nil ? "bookmark" : "bookmark.slash")
        }
        .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        .disabled(model.phase != .ready)
        ForEach(MangaBookmarks.of(model.manga.id)) { bookmark in
            Button {
                model.hudVisible = false
                model.jump(to: bookmark)
            } label: { Text(bookmark.place) }
                .buttonStyle(ChipButtonStyle(selected: bookmark.id == model.bookmark?.id))
                .contextMenu { Button(role: .destructive) { MangaBookmarks.remove(bookmark.id) } label: { Label("Remove bookmark", systemImage: "bookmark.slash") } }
        }
    }

    @ViewBuilder
    private var comfortButtons: some View {
        doneButton
        Button { model.dim = step(model.dim) } label: { Label("Dim: \(level(model.dim))", systemImage: "sun.min") }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        Button { model.warmth = step(model.warmth) } label: { Label("Warmth: \(level(model.warmth))", systemImage: "flame") }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        Button { model.invert.toggle() } label: { Label(model.invert ? "Dark pages" : "Normal pages", systemImage: "circle.lefthalf.filled") }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        if model.dim > 0 || model.warmth > 0 || model.invert {
            Button { settings[.mangaNightOnly].toggle() } label: {
                Label(settings[.mangaNightOnly] ? "Only at night" : "All day", systemImage: settings[.mangaNightOnly] ? "moon.stars" : "clock")
            }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            if settings[.mangaNightOnly] {
                Button { settings[.mangaNightStart] = (settings[.mangaNightStart] + 1) % 24 } label: { Text("From \(MangaNight.name(settings[.mangaNightStart]))") }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                Button { settings[.mangaNightEnd] = (settings[.mangaNightEnd] + 1) % 24 } label: { Text("Until \(MangaNight.name(settings[.mangaNightEnd]))") }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            }
        }
        Button { model.background = next(after: model.background) } label: { Label("Background: \(model.background.title)", systemImage: "rectangle.fill") }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        Button { model.crop.toggle() } label: { Label(model.crop ? "Blank borders cut" : "Cut blank borders", systemImage: "crop") }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        if model.mode == .strip {
            Button { model.hasGap.toggle() } label: { Label(model.hasGap ? "Gap between pages" : "No gap between pages", systemImage: "rectangle.split.1x2") }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            Button { model.scrollSpeed = Self.speeds[((Self.speeds.firstIndex { $0 >= model.scrollSpeed } ?? 0) + 1) % Self.speeds.count] } label: {
                Label("Scroll speed: \((Self.speeds.firstIndex { $0 >= model.scrollSpeed } ?? 0) + 1)", systemImage: "speedometer")
            }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
        }
        Button { model.isPrivate.toggle() } label: { Label(model.isPrivate ? "Private: not kept" : "Private reading", systemImage: model.isPrivate ? "eye.slash.fill" : "eye.slash") }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
    }

    private static let speeds: [Double] = [50, 80, 110, 150, 200, 260]
    private func step(_ value: Double) -> Double { value >= 0.99 ? 0 : min(1, (value * 4).rounded() / 4 + 0.25) }
    private func level(_ value: Double) -> String { value == 0 ? "off" : "\(Int((value * 100).rounded()))%" }

    private var hint: String {
        if section == .comfort, model.isPrivate { return "Private reading lasts until you close the reader. Nothing is kept here or sent to your lists." }
        if section == .comfort, settings[.mangaNightOnly], !MangaNight.isOn() { return "The softer look starts at \(MangaNight.name(settings[.mangaNightStart]))" }
        if section == .bookmarks { return "Select a bookmark to go there. Hold to remove it. Back returns to the menu" }
        if section != .main { return "Back returns to the menu" }
        switch model.mode {
        case .strip: return "Up and down scroll · Left and right jump a page · Play/Pause or Back hides this menu"
        default: return "\(model.rtl ? "Left" : "Right") turns to the next page · Play/Pause or Back hides this menu"
        }
    }

    /// Harbor's choice, then each layout in turn.
    private func nextLayout() {
        let all = MangaReaderMode.allCases
        guard MangaLayout.isPicked(model.manga.id) else { return model.pick(all[0]) }
        let next = (all.firstIndex(of: model.mode) ?? 0) + 1
        if next < all.count { model.pick(all[next]) } else { model.pickAutomatically() }
    }

    private func next<T: CaseIterable & Equatable>(after value: T) -> T where T.AllCases == [T] {
        let all = T.allCases
        return all[((all.firstIndex(of: value) ?? 0) + 1) % all.count]
    }
}

extension View {
    /// The flat dark bar behind the top or bottom of a reader's menu. Studio only.
    @ViewBuilder
    func readerBar(_ edge: VerticalEdge) -> some View {
        if Studio.on {
            padding(edge == .top ? .bottom : .top, 28)
                .background { ReaderBarFill() }
        } else {
            self
        }
    }
}

private struct ReaderBarFill: View {
    @Environment(\.theme) private var theme

    var body: some View { theme.canvas.opacity(0.95).ignoresSafeArea() }
}
