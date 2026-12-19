import Foundation

/// The manga side of the iPhone remote: follows and reading places kept the same on both, chapters sent here to be
/// read, and extensions installed from the links the iPhone has them from.
///
/// MangaDex and extension titles have the same id in both apps, apart from this app's "<source>::" in front. Titles from
/// a Suwayomi server are told apart by their AniList entry, since every device names its servers itself.
@MainActor
enum RemoteManga {
    // MARK: Ids

    /// The id the iPhone knows a title or chapter by; nil when it can't know it.
    static func shared(_ id: String) -> String? {
        guard let routed = MangaID.route(id), isKnown(routed.server) else { return nil }
        return routed.local
    }

    /// The reverse, for a source this Apple TV may or may not have.
    static func local(_ id: String?) -> String? {
        guard let id, let source = id.firstIndex(of: MangaID.delimiter).map({ String(id[..<$0]) }),
              isKnown(source), id.range(of: MangaID.serverSeparator) == nil else { return nil }
        return MangaID.qualify(source, id)
    }

    /// Sources with the same ids on every device.
    private static func isKnown(_ source: String) -> Bool {
        source == MangaDexProvider.sourceID || source == FreeComicsProvider.sourceID || source.hasPrefix(MangaExtensions.prefix)
    }

    static func hasSource(_ id: String) -> Bool { MangaID.route(id).map { MangaCatalog.source($0.server) != nil } ?? false }

    // MARK: Sync

    /// How much this Apple TV takes at once. An iPhone that doesn't know sends 60 KB.
    private static let room = 450_000

    /// Takes in what the iPhone has and answers with the result. Whatever happened last wins, so it doesn't matter how
    /// often or in which order devices ask.
    static func sync(_ body: LinkValue) -> LinkValue {
        let shelf = MangaShelf.shared, now = MangaShelf.now
        var removals = shelf.removals
        for (key, at) in (body["removed"]?.object ?? [:]).prefix(2000) where key.count <= 300 && (key.hasPrefix("f|") || key.hasPrefix("r|")) {
            if let at = at.number { removals.note(key, at: min(at, now)) }
        }
        func titles(_ key: String, _ count: Int) -> [LibraryTitle] {
            (body[key]?.array ?? []).prefix(count).compactMap { LibraryTitle($0, at: $0["at"]?.number ?? 0) }
        }
        if shelf.takeIn(reading: titles("reading", 400), follows: titles("follows", 1500), removals: removals, now: now) { CloudSync.shared.changedLibrary() }
        func told(_ list: LibraryTitle.List, _ count: Int) -> LinkValue {
            .array(shelf.told(list).prefix(count).map { .object(($0.value(list).object ?? [:]).merging(["at": .number($0.at)]) { $1 }) })
        }
        return .object(["reading": told(.reading, 400), "follows": told(.follow, 1500), "removed": .object(shelf.removals.times.mapValues { .number($0) }),
                        "extensions": .array(extensionIDs.map { .string($0) }), "takes": .number(Double(room))])
    }

    /// One title as the iPhone sends it.
    @MainActor
    struct Item {
        struct Reading { var id: String?; var number: String?; var label: String; var page: Int; var pages: Int; var isDone: Bool }
        var id: String?
        var anilistID: Int?
        var malID: Int?
        var title: String
        var cover: URL?
        var at: Double
        var reading: Reading?

        init?(_ raw: Any) {
            guard let raw = raw as? [String: Any], let title = RemoteServer.text(raw["title"], max: 200) else { return nil }
            func whole(_ key: String, _ range: ClosedRange<Double>) -> Int? {
                RemoteServer.number(raw[key]).flatMap { range.contains($0) ? Int($0) : nil }
            }
            self.title = title
            id = RemoteServer.text(raw["id"], max: 400).flatMap { RemoteManga.local($0) == nil ? nil : $0 }
            anilistID = whole("al", 1...100_000_000)
            malID = whole("mal", 1...100_000_000)
            guard id != nil || anilistID != nil else { return nil }
            cover = RemoteServer.text(raw["cover"], max: 600).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.user == nil && $0.password == nil ? $0 : nil }
            at = max(0, RemoteServer.number(raw["at"]) ?? 0)
            let number = RemoteServer.text(raw["chapter"], max: 12).flatMap { n in Double(n).map { (0..<100_000).contains($0) } == true ? n : nil }
            if let label = RemoteServer.text(raw["label"], max: 160) ?? number.map({ "Chapter \($0)" }) {
                let pages = whole("pages", 0...5000) ?? 0
                reading = Reading(id: RemoteServer.text(raw["chapterId"], max: 800).flatMap { RemoteManga.local($0) == nil ? nil : $0 }, number: number, label: label,
                                  page: min(whole("page", 0...5000) ?? 0, pages > 0 ? pages - 1 : 5000), pages: pages, isDone: raw["done"] as? Bool ?? false)
            }
        }

    }

    // MARK: Reading here

    /// The chapter the iPhone asked for, from the source it uses there or else from the best one here.
    static func session(for item: Item) async -> Result<MangaReaderSession, RemoteOpener.Reason> {
        func open(_ manga: MangaSummary, _ chapters: [MangaChapter]) -> MangaReaderSession? {
            let chapters = chapters.filter { $0.externalURL == nil }
            guard !chapters.isEmpty else { return nil }
            guard let wanted = item.reading else {
                return MangaLibraryStore.shared.resumePoint(for: manga.id, in: chapters)
                    .map { MangaReaderSession(manga: manga, chapters: chapters, chapterID: $0.chapter.id, page: $0.page) }
            }
            let number = wanted.number.flatMap(Double.init)
            guard let chapter = chapters.first(where: { $0.id == local(wanted.id) }) ?? chapters.first(where: { number != nil && $0.sortNumber == number }) else { return nil }
            return MangaReaderSession(manga: manga, chapters: chapters, chapterID: chapter.id, page: wanted.page, pagesThere: wanted.pages)
        }
        let tracking = MangaTracking.shared
        // A source that sends its pages shuffled is only used for what nothing else can find.
        if let id = local(item.id), hasSource(id), item.anilistID == nil || !MangaOrder.isShuffled(MangaID.route(id)?.server ?? ""), let chapters = try? await MangaCatalog.chapters(id) {
            if let al = item.anilistID { tracking.adopt(al, malID: item.malID, title: item.title, for: id) }
            if let session = open(MangaSummary(id: id, title: item.title, cover: item.cover), chapters) { return .success(session) }
        }
        var listing: AniListEntry?
        if let al = item.anilistID { listing = await MangaTracking.full(al) }
        else { listing = (try? await AniListAPI.search(item.title, .manga))?.first { $0.matches(title: item.title) } }
        guard !Task.isCancelled else { return .failure(.init(message: "Cancelled")) }
        guard let listing else { return .failure(.init(message: "No source on this Apple TV has “\(item.title)”.")) }

        let sources = MangaSourcesModel()
        let search = Task { await sources.load(listing, known: tracking.known(listing.id)) }
        defer { search.cancel() }
        let start = Date()
        while Date().timeIntervalSince(start) < 40, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            if !sources.rows.isEmpty, sources.isSettled { break }
            // A slow source doesn't hold up the ones that have it.
            if let first = sources.firstHit, sources.hasOwnLanguage, Date().timeIntervalSince(first) > 4 { break }
        }
        let hits = ([sources.best] + sources.rows.map(\.hit)).compactMap { $0 }
        for hit in hits {
            guard !Task.isCancelled else { break }
            guard let chapters = try? await MangaCatalog.chapters(hit.id), let session = open(hit, chapters) else { continue }
            tracking.attach(listing, to: hit.id)
            return .success(session)
        }
        guard !hits.isEmpty else { return .failure(.init(message: "No source on this Apple TV has “\(item.title)”.")) }
        return .failure(.init(message: "\(item.reading?.number.map { "Chapter \($0)" } ?? "That chapter") of “\(item.title)” isn't in this Apple TV's sources."))
    }

    // MARK: Extensions

    /// Everything this Apple TV has: Seanime's manga extensions and video sites by their own id, the others by `ForeignEntry.key`.
    private static var extensionIDs: [String] {
        MangaExtensions.installed.map(\.id) + ForeignAddons.installed.map(\.id) + VideoSites.added.map(\.id)
    }

    /// An extension of another app as the iPhone sends it. One address can hold a whole list, so it says which one it means.
    struct Sent {
        var url: String, format: String, id: String, name: String?
        @MainActor init?(_ raw: Any) {
            guard let raw = raw as? [String: Any], let url = raw["url"] as? String, (1...4000).contains(url.count),
                  let format = RemoteServer.text(raw["format"], max: 40), let id = raw["id"] as? String, (1...400).contains(id.count) else { return nil }
            (self.url, self.format, self.id, name) = (url, format, id, RemoteServer.text(raw["name"], max: 120))
        }
    }

    /// Installs extensions the iPhone's owner added there: Seanime's manga ones from their manifests' addresses, the others
    /// from where the iPhone has them. A video site only waits here, as this Apple TV first shows what it may reach.
    static func install(_ addresses: [String], _ others: [Sent] = []) async -> [String: Any] {
        var added: [String] = [], failed: [[String: Any]] = [], waiting: [String] = []
        for address in addresses {
            do {
                guard let url = URL(string: address), url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
                    throw MangaExtensions.Failure(message: "That isn't a web address.")
                }
                let found = try await MangaExtensions.lookUp(address)
                guard found.count == 1 else { throw MangaExtensions.Failure(message: "That link is a list, not one extension.") }
                try await MangaExtensions.install(found[0])
                added.append(found[0].name)
            } catch {
                failed.append(["url": address, "message": error.localizedDescription])
            }
        }
        for one in others {
            do {
                if one.format == "grayjay" {
                    guard let address = await ForeignAddons.formats.address(one.url), address.hasPrefix("https://") else { throw ForeignError(message: "That isn't a web address.") }
                    ExtensionInbox.shared.hold(.init(name: one.name ?? address, address: address, about: nil, icon: nil))
                    waiting.append(one.name ?? address)
                } else {
                    let (entry, list) = try await ForeignAddons.formats.sent(one.url, format: one.format, id: one.id, web: ForeignAddons.webForLinks)
                    guard ParentalGate.includeAdult || !entry.nsfw else { throw ForeignError(message: "Adult extensions are hidden on this Apple TV.") }
                    try await ForeignAddons.add(entry, from: list)
                    added.append(entry.name)
                }
            } catch {
                failed.append(["url": one.url, "id": one.id, "message": error.localizedDescription])
            }
        }
        return ["added": added, "waiting": waiting, "failed": failed, "extensions": extensionIDs]
    }
}

extension SettingKey where Value == [String: Double] {
    /// What was taken off a list and when, so the paired iPhone takes it off too.
    static let mangaRemovals = SettingKey("manga.removals", default: [:])
}
