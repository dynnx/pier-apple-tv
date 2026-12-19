import SwiftUI

extension SettingKey where Value == Bool {
    static let mangaNewestFirst = SettingKey("manga.newestFirst", default: true)
}

/// A title's chapters: in hundreds when there are many, searchable, with the unread ones on request.
struct MangaChapterList<Language: View>: View {
    let manga: MangaSummary
    /// In reading order.
    let chapters: [MangaChapter]
    /// The chapter reading goes on from; the list opens on the part that has it.
    let resumeID: String?
    let refreshing: Bool
    let refresh: () -> Void
    let open: (MangaChapter, Int?) -> Void
    @ViewBuilder var language: Language

    @State private var settings = AppSettings.shared
    @State private var library = MangaLibraryStore.shared
    @State private var unreadOnly = false
    @State private var searching = false
    @State private var query = ""
    @State private var part: Int?
    @Environment(\.theme) private var theme

    private static var size: Int { 100 }
    private var newestFirst: Bool { settings[.mangaNewestFirst] }
    private var isLong: Bool { chapters.count > 120 }
    private var partCount: Int { (chapters.count + Self.size - 1) / Self.size }
    private var openPart: Int {
        if let part, part < partCount { return part }
        if let resumeID, let i = chapters.firstIndex(where: { $0.id == resumeID }), i > 0 { return i / Self.size }
        return newestFirst ? partCount - 1 : 0
    }

    private var rows: [MangaChapter] {
        var list = chapters
        let text = query.trimmingCharacters(in: .whitespaces)
        if searching, !text.isEmpty { list = list.filter { $0.matches(text) } }
        else if unreadOnly { list = list.filter { !library.isRead($0, in: manga.id) } }
        else if isLong { list = Array(list[(openPart * Self.size)..<min((openPart + 1) * Self.size, list.count)]) }
        return newestFirst ? list.reversed() : list
    }

    var body: some View {
        let news = Set(MangaUpdates.shared.unread.first { $0.id == manga.id }?.chapters.map(\.id) ?? [])
        let shown = rows
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 20) {
                Text(Comics.words("Chapters", Comics.isComic(manga.id))).font(.harborRowTitle).foregroundStyle(theme.ink)
                Text("\(library.readCount(in: manga.id, of: chapters)) of \(chapters.count) read").font(.harborCaption).foregroundStyle(theme.readingQuiet)
                Spacer()
                language
                if Studio.on { tools } else { chips }
            }
            .focusSection()
            if searching {
                TextField(Comics.words("Chapter number or name", Comics.isComic(manga.id)), text: $query).autocorrectionDisabled().frame(maxWidth: 700)
            } else if isLong, !unreadOnly {
                parts
            }
            if shown.isEmpty {
                Text(searching ? Comics.words("No chapter matches.", Comics.isComic(manga.id)) : "Nothing left to read here.")
                    .font(.harborBody).foregroundStyle(theme.inkMuted).frame(maxWidth: .infinity).padding(.vertical, 40)
            }
            LazyVStack(spacing: 10) { ForEach(shown) { row($0, isNew: news.contains($0.id)) } }
                .focusSection()
        }
        .padding(.horizontal, Metrics.gutter)
    }

    @ViewBuilder private var chips: some View {
        if chapters.count > 12 {
            Chip(title: "Find", symbol: "magnifyingglass", selected: searching) { searching.toggle(); query = "" }
        }
        Chip(title: "Unread", symbol: "line.3.horizontal.decrease", selected: unreadOnly) { unreadOnly.toggle() }
        Chip(title: newestFirst ? "Newest first" : "Oldest first", symbol: "arrow.up.arrow.down") { settings[.mangaNewestFirst].toggle() }
        Chip(title: refreshing ? "Checking…" : "Refresh", symbol: "arrow.clockwise", action: refresh)
    }

    @ViewBuilder private var tools: some View {
        StudioSegments(options: [(false, "All"), (true, "Unread")], selection: $unreadOnly)
        if chapters.count > 12 {
            StudioIconButton(symbol: "magnifyingglass", label: "Find", size: 56, isOn: searching) { searching.toggle(); query = "" }
        }
        Button { settings[.mangaNewestFirst].toggle() } label: {
            Label(newestFirst ? "Newest first" : "Oldest first", systemImage: newestFirst ? "arrow.down" : "arrow.up")
        }
        .buttonStyle(.studio(size: .small))
        Button(action: refresh) { Image(systemName: "arrow.clockwise").symbolEffect(.rotate, isActive: refreshing && !Studio.reduceMotion) }
            .buttonStyle(StudioIconStyle(size: 56))
            .accessibilityLabel(refreshing ? "Checking…" : "Refresh")
    }

    private var parts: some View {
        let order = newestFirst ? Array((0..<partCount).reversed()) : Array(0..<partCount)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(order, id: \.self) { i in Chip(title: name(of: i), selected: i == openPart) { part = i }.id(i) }
                }
                .padding(.vertical, 14)
            }
            .scrollClipDisabled()
            .padding(.vertical, -14)
            .onAppear { proxy.scrollTo(openPart, anchor: .center) }
        }
        .focusSection()
    }

    /// The first and last chapter number in a part, which for a source with gaps isn't 1 to 100.
    private func name(of i: Int) -> String {
        let list = chapters[(i * Self.size)..<min((i + 1) * Self.size, chapters.count)]
        if let a = list.first(where: { $0.number != nil })?.number, let b = list.last(where: { $0.number != nil })?.number { return a == b ? a : "\(a)–\(b)" }
        return "\(i * Self.size + 1)–\(min((i + 1) * Self.size, chapters.count))"
    }

    private func row(_ chapter: MangaChapter, isNew: Bool) -> some View {
        let isRead = library.isRead(chapter, in: manga.id)
        let reading = library.progress(for: manga.id).flatMap { $0.chapterID == chapter.id && !$0.completed ? $0 : nil }
        return Button { open(chapter, reading?.page) } label: {
            ListRowLabel(symbol: chapter.externalURL != nil ? "qrcode" : isRead ? "checkmark.circle.fill" : (reading != nil ? "bookmark.fill" : "circle"),
                         title: chapter.label, detail: facts(of: chapter),
                         value: reading.map { "P" + $0.pageText.dropFirst() } ?? (isRead ? "Read" : isNew ? "New" : nil))
        }
        .buttonStyle(ListRowButtonStyle(selected: reading != nil))
        .contextMenu {
            if !isRead {
                Button { library.setRead(chapter, of: manga, true) } label: { Label("Mark as read", systemImage: "checkmark.circle") }
            } else if library.isMarkedHere(chapter, in: manga.id) {
                // What the server or AniList calls read can't be taken back from here.
                Button { library.setRead(chapter, of: manga, false) } label: { Label("Mark as unread", systemImage: "circle") }
            }
            Button { library.markRead(through: chapter, of: chapters, in: manga) } label: {
                Label("Mark this and earlier as read", systemImage: "checkmark.circle.badge.plus")
            }
            if chapter.externalURL == nil {
                Button { open(chapter, 0) } label: { Label("Read from the first page", systemImage: "arrow.counterclockwise") }
            }
        }
    }

    private func facts(of chapter: MangaChapter) -> String? {
        var parts: [String] = []
        if let group = chapter.group { parts.append(group) }
        if let site = chapter.externalSite { parts.append("on " + site) }
        if let date = chapter.published { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        if chapter.pages > 0 { parts.append("\(chapter.pages) page\(chapter.pages == 1 ? "" : "s")") }
        let code = chapter.language.lowercased()
        if !["", "en", "localsourcelang"].contains(code) { parts.append(MangaLanguage.name(code)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension MangaChapter {
    /// "12" finds 12 and 12.5, not 112; anything else is looked for in the chapter's name.
    func matches(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        if Double(text) != nil, let number { return number == text || number.hasPrefix(text + ".") || (text.contains(".") && number.hasPrefix(text)) }
        return label.localizedCaseInsensitiveContains(text)
    }
}

/// What surrounds a title: its anime, related manga, characters, and what its readers also liked.
struct MangaAboutSection: View {
    let listing: AniListEntry?
    let extras: MangaExtras?
    let failed: Bool
    let retry: () -> Void
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        if let extras {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                facts(extras)
                relations("Watch it", extras.anime)
                relations("Related manga", extras.manga)
                if !extras.characters.isEmpty {
                    CardRow(title: "Characters", items: extras.characters, id: \.id) { character($0) }
                }
                if !extras.recommendations.isEmpty {
                    AniListRail(title: "More like this", entries: extras.recommendations) { $0.averageScore.map { "\($0)%" } }
                }
                let links = listing?.officialLinks ?? []
                if !links.isEmpty { OfficialMangaLinks(title: listing?.title ?? "", links: links) }
            }
        } else if listing == nil {
            StatusView(symbol: "info.circle", title: "Nothing more to show", message: "AniList has no page for this title.")
        } else if failed {
            StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: "AniList isn't answering.", actionTitle: "Try again", action: retry)
        } else if Studio.on {
            RowSkeleton()
        } else {
            LoadingView(caption: nil).frame(height: 260)
        }
    }

    @ViewBuilder
    private func relations(_ title: String, _ items: [MangaExtras.Relation]) -> some View {
        if !items.isEmpty {
            CardRow(title: title, items: items, id: \.id) { item in
                AniListCard(entry: item.entry, caption: [item.label, item.entry.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
            }
        }
    }

    private func facts(_ extras: MangaExtras) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 56) {
                if !extras.authors.isEmpty { LabeledFact(label: extras.authors.count == 1 ? "Author" : "Authors", value: extras.authors.joined(separator: ", ")) }
                if let score = listing?.averageScore {
                    LabeledFact(label: "Score", value: "\(score)%" + (extras.ratedRank.map { " · #\($0) rated of all time" } ?? ""))
                }
                if let rank = extras.popularRank { LabeledFact(label: "Popularity", value: "#\(rank) of all time") }
                if let total = listing?.total { LabeledFact(label: "Length", value: "\(total) chapters") }
            }
            if !extras.tags.isEmpty { Text(extras.tags.joined(separator: Studio.on ? ", " : "  ·  ")).font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.accent).lineLimit(2) }
        }
        .padding(.horizontal, Metrics.gutter)
    }

    private func character(_ item: MangaExtras.Character) -> some View {
        VStack(spacing: Studio.on ? 20 : 12) {
            Button {
                navigate(.webLink(item.name, "Scan this with your phone to open the AniList page.", url: "https://anilist.co/character/\(item.id)"))
            } label: {
                MangaRemoteImage(ref: MangaPageLoader.shared.cover(for: item.image), maxWidth: MangaPageLoader.coverWidth, contentMode: .fill) { _ in
                    Image(systemName: "person.fill").font(.system(size: 60)).foregroundStyle(theme.inkSubtle).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Studio.on ? theme.elevated : theme.surface)
                }
                .frame(width: 170, height: 220)
            }
            .buttonStyle(CardButtonStyle())
            VStack(spacing: 2) {
                Text(item.name).font(.harborCaption).foregroundStyle(theme.ink)
                Text(item.role).font(.harborTiny).foregroundStyle(theme.readingQuiet)
            }
            .lineLimit(1)
            .frame(width: 170)
        }
    }
}

/// Where the publisher offers a title, for the phone.
struct OfficialMangaLinks: View {
    let title: String
    let links: [AniListEntry.Link]
    @Environment(\.navigate) private var navigate

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: "Read officially", subtitle: "Opens on your phone")
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(links) { link in
                        Chip(title: link.site, symbol: "qrcode") {
                            navigate(.webLink(link.site, "Scan this with your phone to read \(title) there.", url: link.url))
                        }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 14)
            }
            .scrollClipDisabled()
            .padding(.vertical, -14)
        }
        .focusSection()
    }
}

/// Titles with chapters that came out since the last look.
struct MangaUpdatesRail: View {
    var title = "New chapters"
    /// Only manga or only comics; nil for both.
    var side: ReadingSide? = nil
    var onFocus: ((MangaSummary) -> Void)? = nil
    @Environment(\.navigate) private var navigate

    var body: some View {
        let updates = MangaUpdates.shared, fits = side.map(Comics.sorter), items = updates.unread.filter { fits?($0.id) ?? true }
        if !items.isEmpty {
            CardRow(title: Comics.words(title, side == .comics), subtitle: updates.checkedAt.map { "Checked " + $0.formatted(.relative(presentation: .named)) },
                    items: Array(items.prefix(30)), id: \.id) { update in
                MangaCoverCard(manga: update.manga, badge: !Studio.cardLabels ? nil : update.chapters.count == 1 ? "New" : "\(update.chapters.count) new",
                               caption: caption(update),
                               onFocus: onFocus, menu: {
                    AnyView(Button { updates.dismiss(update) } label: { Label("Not now", systemImage: "eye.slash") })
                }) { navigate(.mangaTitle(update.manga)) }
            }
        }
    }

    /// How many are new, unless the label on the cover says it.
    private func caption(_ update: MangaUpdates.Update) -> String? {
        !Studio.cardLabels && update.chapters.count > 1 ? Comics.words("\(update.chapters.count) new chapters", Comics.isComic(update.id)) : update.chapters.last.map { Comics.words($0.shortLabel, $0.number != nil && Comics.isComic(update.id)) }
    }
}
