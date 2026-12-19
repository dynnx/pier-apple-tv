import SwiftUI

extension Route {
    /// A book from the library, with every place that has it.
    static func bookWork(_ work: BookWork) -> Route { Route(id: "book-work:\(work.id)") { BookWorkView(work: work) } }
    static var bookSources: Route { Route(id: "book-sources") { BookSourcesView() } }
}

/// Where a book comes from. With several places to choose from, it is a button.
struct BookFrom: View {
    let editions: [BookToRead]
    let chosen: BookToRead
    /// Says why the source changed by itself.
    var note: String?
    let choose: (BookToRead) -> Void
    @State private var isChoosing = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if editions.count > 1 {
                Button { isChoosing = true } label: {
                    HStack(spacing: 12) {
                        Text("From \(name(chosen))")
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 17, weight: .semibold)).accessibilityHidden(true)
                    }
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .accessibilityHint("\(editions.count) copies to choose from")
                .readingDialog("Source", isPresented: $isChoosing, choices: editions.map { e in
                    ReadingChoice(title: e.id == chosen.id ? "\(name(e)) (now)" : name(e)) { if e.id != chosen.id { choose(e) } }
                } + [ReadingChoice(title: "Cancel", role: .cancel)])
            } else {
                Text("From \(name(chosen))").font(.harborCaption).foregroundStyle(theme.readingQuiet)
            }
            if let note { Text(note).font(.harborCaption).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true) }
        }
        .focusSection()
    }

    /// A library can have the same book more than once.
    private func name(_ e: BookToRead) -> String {
        let twins = editions.filter { $0.sourceId == e.sourceId }, place = Self.source(e)
        guard twins.count > 1, let i = twins.firstIndex(where: { $0.id == e.id }), i > 0 else { return place }
        return "\(place), copy \(i + 1)"
    }
    @MainActor static func source(_ e: BookToRead) -> String {
        BookSource.all.first { $0.id == e.sourceId }?.name ?? FreeLibrary(serverId: e.sourceId)?.name ?? "a source that was removed"
    }
}

/// A book's own page. It opens on the copy already being read, and goes on to the next source when one fails.
struct BookWorkView: View {
    private let editions: [BookToRead]
    @State private var chosen: BookToRead
    @State private var failed: Set<String> = []
    @State private var note: String?
    @State private var state = BookOpening()

    init(work: BookWork) {
        let order = Dictionary(BookSource.all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = work.editions.enumerated().sorted { (order[$0.element.sourceId] ?? 99, $0.offset) < (order[$1.element.sourceId] ?? 99, $1.offset) }.map(\.element)
        let shelf = Set(BookShelf.entries.map(\.id))
        editions = sorted
        _chosen = State(initialValue: sorted.first { shelf.contains($0.id) } ?? sorted[0])
    }

    var body: some View {
        Group {
            switch chosen {
            case .book(let book): BookDetailView(item: book, from: from) { read(fromStart: $0) }
            case .novel(let novel): NovelDetailView(novel: novel, from: from, failed: hasNext ? { _ = next() } : nil).id(novel.id)
            }
        }
        .opening(state)
        .onDisappear { state.cancel() }
    }

    private var from: BookFrom {
        BookFrom(editions: editions, chosen: chosen, note: note) { pick in
            note = nil; failed = []; chosen = pick
        }
    }

    private var hasNext: Bool { editions.contains { $0.id != chosen.id && !failed.contains($0.id) } }

    /// Goes to the next copy that hasn't failed, another source's before a second one from the same.
    private func next() -> Bool {
        failed.insert(chosen.id)
        let left = editions.filter { !failed.contains($0.id) }
        guard let other = left.first(where: { $0.sourceId != chosen.sourceId }) ?? left.first else { return false }
        note = "\(BookFrom.source(chosen)) couldn't open this book, so this is another copy."
        chosen = other
        return true
    }

    private func read(fromStart: Bool) {
        state.run {
            while case .book(let book) = chosen {
                do {
                    try BookSource.debugFail(book.serverId, file: true)
                    return try await BookActions.read(book, fromStart: fromStart)
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    if !next() { failed = []; throw error }
                }
            }
        }
    }
}

/// Everywhere books can come from: free libraries with one click, the person's own servers, and extensions.
struct BookSourcesView: View {
    @State private var settings = AppSettings.shared
    @State private var novels = NovelSources.shared
    @Environment(\.navigate) private var navigate

    var body: some View {
        let isBlocked = FreeLibraries.isBlocked
        let added = FreeLibraries.added
        SettingsPage(title: "Book sources", subtitle: "Books from all of these are in one library.") {
            SettingsHeading("Free libraries")
            if isBlocked {
                SettingsNote("Free libraries are off while \(ParentalGate.isActive ? "a kid profile is watching" : "the PIN keeps adult content hidden"), because Pier can't check what they hold.")
            } else {
                group {
                    ForEach(FreeLibrary.allCases) { library in
                        let isOn = added.contains(library)
                        Button { if isOn { FreeLibraries.remove(library) } else { FreeLibraries.add(library) } } label: {
                            ListRowLabel(title: library.name, detail: library.about, isOn: isOn)
                        }
                        .buttonStyle(ListRowButtonStyle())
                        .accessibilityValue(isOn ? "On" : "Off")
                    }
                }
                SettingsNote("No account needed.")
            }
            SettingsHeading("Your servers")
            group {
                ForEach(settings[.ownServers]) { server in
                    Button { navigate(.ownServer(server)) } label: {
                        ListRowLabel(title: server.name, detail: "\(server.kind.name) · \(server.host)", showsChevron: true)
                    }
                    .buttonStyle(ListRowButtonStyle())
                }
                Button { navigate(.ownServers) } label: {
                    ListRowLabel(title: "Add or change servers", detail: "Komga, Kavita, OPDS and Audiobookshelf", showsChevron: true)
                }
                .buttonStyle(ListRowButtonStyle())
            }
            if !novels.all.isEmpty || !ForeignAddons.isBlocked {
                SettingsHeading("Extensions")
                group {
                    ForEach(novels.all, id: \.id) { source in
                        Button { navigate(.novelSource(source)) } label: { ListRowLabel(title: source.name, showsChevron: true) }
                            .buttonStyle(ListRowButtonStyle())
                    }
                    if !ForeignAddons.isBlocked {
                        Button { navigate(.communityAddons(.books)) } label: { ListRowLabel(title: "Community extensions", detail: "Novel sites, from public lists", showsChevron: true) }
                            .buttonStyle(ListRowButtonStyle())
                        Button { navigate(.mangaExtensions) } label: { ListRowLabel(title: "Add or change extensions", showsChevron: true) }
                            .buttonStyle(ListRowButtonStyle())
                    }
                }
            }
        }
    }

    /// Rows in one flat card in Studio, loose in the classic look.
    @ViewBuilder
    private func group<Rows: View>(@ViewBuilder _ rows: @escaping () -> Rows) -> some View {
        if Studio.on { StudioGroup { rows() } } else { rows() }
    }
}
