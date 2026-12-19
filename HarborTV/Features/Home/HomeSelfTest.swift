#if DEBUG
import SwiftUI

/// `-debugHomeTest YES`: the banner's choices, added sources, tiles and the lines that carry them to other devices.
/// Puts every setting back. Prints "[HomeTest] done: N passed, M failed".
@MainActor
enum HomeSelfTest {
    private static let source = """
    {"id":"mine","title":"Evenings","pinToTop":true,"folders":[{"id":"f1","title":"Space","tileShape":"POSTER","coverEmoji":"🚀","layout":"GRID",
     "catalogSources":[{"addonId":"com.linvo.cinemeta","type":"movie","catalogId":"top"}],
     "sources":[{"provider":"tmdb","title":"Nineties","mediaType":"TV","sortBy":"popularity.desc","filters":{"year":1994,"voteCountGte":200,"withGenres":"878"}},
                {"provider":"tmdb","title":"Alien","mediaType":"MOVIE","tmdbSourceType":"COLLECTION","tmdbId":8091},
                {"provider":"trakt","title":"","mediaType":"MOVIE","traktListId":1234},
                {"provider":"elsewhere","title":"Odd","mediaType":"MOVIE"}]}]}
    """

    @discardableResult
    static func run() -> Int {
        var passed = 0, failed = 0
        func check(_ ok: Bool, _ what: String) {
            if ok { passed += 1 } else { failed += 1; print("[HomeTest] FAILED: \(what)") }
        }
        let settings = AppSettings.shared
        let texts = [SettingKey.homeHeroFeed, .homeHeroSource, .homeSources, .homeTiles].map { ($0, settings[$0]) }
        let wasOn = settings[.homeTilesOn], hidden = settings[.homeHiddenRows]
        defer {
            for (key, value) in texts { settings[key] = value }
            settings[.homeTilesOn] = wasOn
            settings[.homeHiddenRows] = hidden
            HomeModel.shared.layoutChanged()
            print("[HomeTest] done: \(passed) passed, \(failed) failed")
        }

        // The published list.
        func titles(_ key: String, _ count: Int, picture: Bool = true) -> String {
            "\"\(key)\":[" + (0..<count).map { "{\"id\":\"tt\(key)\($0)\",\"type\":\"movie\",\"name\":\"\(key) \($0)\"\(picture ? ",\"background\":\"https://x.test/\($0).jpg\"" : "")}" }.joined(separator: ",") + "]"
        }
        let pool = Data("{\"sources\":{\(titles("now", 6)),\(titles("trakt", 5)),\(titles("simkl", 5, picture: false))}}".utf8)
        check(HomeBanner.titles(pool, .trakt).first?.title == "trakt 0", "Trakt's list")
        check(HomeBanner.titles(pool, .simkl).first?.title == "now 0", "an empty list shows what is trending")
        check(HomeBanner.titles(Data("{\"sources\":{\(titles("now", 3))}}".utf8), .trending).isEmpty, "too few titles count as none")
        check(HomeBanner.titles(Data("no".utf8), .trending).isEmpty, "a broken answer")

        // Added sources.
        let rows = HomeSources.parse("[\(source)]"), feeds = rows.first?.folders.first?.feeds ?? []
        check(rows.count == 1 && rows[0].rowID == "source-mine" && feeds.count == 5, "a source is read")
        if feeds.count == 5 {
            check(feeds[0].place == .catalog(addon: "com.linvo.cinemeta", type: "movie", id: "top"), "addon catalog")
            check(feeds[1].place == .discover(.tv, ["sort_by": "popularity.desc", "first_air_date_year": "1994", "vote_count.gte": "200", "with_genres": "878"]), "filters: \(feeds[1].place)")
            check(feeds[2].place == .collection(8091), "collection")
            check(feeds[3].place == .traktList("1234") && feeds[3].title == "Space", "Trakt list, named after its folder")
            check(feeds[4].place == .unknown("elsewhere"), "unknown provider")
        }
        check(HomeSources.parse(source).count == 1, "a single source")
        check(HomeSources.parse(source.replacingOccurrences(of: "\"", with: "\u{201D}")).count == 1, "curly quotes from a phone")
        check(HomeSources.parse("{\"id\":\"x\",\"title\":\"X\",\"folders\":[]}").isEmpty, "no folders, no source")
        settings[.homeSources] = "[]"
        HomeSources.add(rows)
        HomeSources.add(rows)
        check(HomeSources.all.count == 1 && HomeSources.all.first?.raw["pinToTop"]?.bool == true, "added once, unknown parts kept")
        let value = HomeSources.syncValues[HomeSources.family + "mine"]
        HomeSources.applySynced([HomeSources.family + "mine": .null])
        check(HomeSources.all.isEmpty, "removed elsewhere")
        if let value { HomeSources.applySynced([HomeSources.family + "mine": value, HomeSources.family + "other": value, HomeSources.family + "bad": .string("x")]) }
        check(HomeSources.all.map(\.id) == ["mine"], "added elsewhere, what isn't a source left alone")

        // The lines other devices read.
        func line(_ key: String) -> LinkLine? { HomeLink.lines.first { $0.key == key } }
        func trip(_ key: String, _ value: LinkValue, _ what: String) {
            guard let line = line(key) else { return check(false, "no line \(key)") }
            line.write([key: value])
            check(line.read()?[key] == value, "\(what): \(String(describing: line.read()?[key]))")
            line.write([key: .null])
            check(line.read()?[key]?.isNull != false, "\(what), back to the start")
        }
        trip("key|home|banner", .string("tmdb-trending-tv"), "banner row")
        trip("key|home|feed", .string("simkl"), "banner feed")
        trip("key|home|tilesOn", .bool(true), "tiles on")
        let odd = LinkValue(data: Data(#"[{"id":"a","kind":"banner","size":"full","source":"mix"},{"id":"b","kind":"hologram","size":"full"},{"id":"c","kind":"page","size":"third","source":"music"}]"#.utf8)) ?? .null
        trip("key|home|tiles", odd, "tiles, unknown ones too")
        line("key|home|feed")?.write(["key|home|feed": .string("nonsense")])
        check(HomeBanner.feed == .trending, "an unknown feed changes nothing")

        // Tiles.
        line("key|home|tiles")?.write(["key|home|tiles": odd])
        let tiles = HomeTileStore.tiles, shown = HomeTileModel.Rows()
        check(tiles.map(\.id) == ["a", "c"] && HomeTileStore.needsPicks, "tiles read")
        check(!HomeTileModel.shared.shows(tiles[1], shown, watching: true), "a page this app lacks is not drawn")
        check(HomeTileWords(tiles[1], shown).isMissing && HomeTileWords(tiles[0], shown).name == "What you're watching, then picks", "words")
        check(HomeTilePages.room("ebook") == .books && HomeTilePages.id(.videos) == "video-sites", "the desktop's page names")
        HomeTileStore.tiles = HomeTiles.resize(HomeTiles.remove(tiles, "a"), "c", .half)
        check(HomeTileStore.tiles.map(\.id) == ["c"] && HomeTileStore.syncValue.array?.contains { $0["kind"]?.string == "hologram" } == true, "an edit keeps a newer app's tile")
        HomeTileStore.tiles = []
        check(HomeTileStore.syncValue.isNull, "clearing clears everything")
        let seed = HomeTileModel.seed()
        check(!seed.isEmpty && Set(seed.map(\.id)).count == seed.count, "a start from the normal Home: \(seed.count)")
        check(!seed.contains { $0.source.map(HomeRowID.isService) == true } && seed.filter { $0.kind == .streaming }.count <= 1, "services share a tile")
        check(!seed.contains { $0.source?.contains("://") == true }, "no address in a tile")

        // Moving on the map: full, half + half, full.
        let map = [HomeTile(id: "1", kind: .continue), HomeTile(id: "2", kind: .continue, size: .half), HomeTile(id: "3", kind: .continue, size: .half), HomeTile(id: "4", kind: .continue)]
        func moved(_ id: String, _ way: MoveCommandDirection) -> String { HomeTileEditor.moved(map, id, way).map(\.id).joined() }
        check(moved("3", .left) == "1324" && moved("2", .right) == "1324", "left and right")
        check(moved("1", .left) == "1234" && moved("4", .right) == "1234", "the ends")
        check(moved("4", .up) == "1423" && moved("3", .up) == "3124" && moved("1", .down) == "2134", "up and down: \(moved("4", .up)) \(moved("3", .up)) \(moved("1", .down))")
        check(moved("1", .up) == "1234" && moved("4", .down) == "1234", "top and bottom")
        return failed
    }
}
#endif
