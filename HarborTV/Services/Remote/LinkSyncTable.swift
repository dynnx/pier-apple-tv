import CryptoKit
import Foundation

/// Everything kept the same on this Apple TV and paired iPhones, one line each.
///
/// To add a setting, add a line to `lines`: `setting("pref|name", .someKey)` for a Bool in `AppSettings`,
/// `.toggle(key, start:read:write:)` for a switch kept elsewhere, `.one(key, start:read:write:)` for anything else. `read`
/// gives the value, `write` takes one from another device (`.null`: back to how it started) and `start` is what it is before
/// anyone touched it. The same key goes into LinkSyncTable.swift in Harbor for iPhone and src/lib/tv-link/sync-lines.ts.
/// Nothing else is needed: changes in an `@Observable` store are noticed by themselves, and a key an app has no line for
/// passes through it untouched.
@MainActor
enum LinkSyncTable {
    /// `held` gives what is remembered under a key, for lines that share a value with something this app doesn't have.
    static func lines(held: @escaping (String) -> LinkValue?, playlists: LinkPlaylistKeys) -> [LinkLine] {
        var all: [LinkLine] = [
            setting("pref|skipIntro", .playerAutoSkipIntro),
            setting("pref|skipRecap", .playerAutoSkipRecap),
            setting("pref|skipCredits", .playerAutoSkipCredits),
            setting("pref|autoPlayNext", .playerAutoplayNext),
            setting("pref|subtitlesOff", .playerSubtitlesOffByDefault),
            setting("pref|keepSameSource", .playKeepSource),
            .one("pref|holdSpeed", start: .number(2), read: { .number(AppSettings.shared[.playerHoldSpeed]) },
                 write: { v in if let x = v.isNull ? 2 : v.number, (1...4).contains(x) { AppSettings.shared[.playerHoldSpeed] = x } }),
            quality("pref|minQuality", .streamMinQuality),
            quality("pref|maxQuality", .streamMaxQuality),
            languages("pref|audioLanguages", .audioLanguages),
            languages("pref|subtitleLanguages", .subtitleLanguages),
            .toggle("sports.only", start: false, read: { sports.onlyMyTeams }, write: { if sports.onlyMyTeams != $0 { sports.onlyMyTeams = $0 } }),
        ]
        all += sportsLines
        all += mangaLines
        all += liveLines(held, playlists)
        all += titleLines
        all += themeLines
        // After the theme, which brings an accent of its own.
        all += CloudSettings.lines
        return all
    }

    // MARK: Settings

    private static func setting(_ key: String, _ name: SettingKey<Bool>) -> LinkLine {
        .toggle(key, start: name.defaultValue, read: { AppSettings.shared[name] }, write: { if AppSettings.shared[name] != $0 { AppSettings.shared[name] = $0 } })
    }

    private static let qualities: [(shared: String, here: StreamResolution)] = [("2160", .uhd), ("1080", .p1080), ("720", .p720)]
    private static func quality(_ key: String, _ name: SettingKey<String>) -> LinkLine {
        .one(key, start: .string(""), read: {
            // A limit the others don't have, such as 480p, stays here.
            let own = AppSettings.shared[name]
            return own.isEmpty ? .string("") : qualities.first { $0.here.rawValue == own }.map { .string($0.shared) }
        }, write: { v in
            guard let shared = v.isNull ? "" : v.string else { return }
            let own = qualities.first { $0.shared == shared }?.here.rawValue ?? ""
            guard shared.isEmpty || !own.isEmpty, AppSettings.shared[name] != own else { return }
            AppSettings.shared[name] = own
        })
    }

    private static func languages(_ key: String, _ name: SettingKey<[String]>) -> LinkLine {
        func value(_ codes: [String]) -> LinkValue { .array(codes.map(LinkValue.string)) }
        return .one(key, start: value(name.defaultValue), read: { value(AppSettings.shared[name]) }, write: { v in
            if v.isNull { AppSettings.shared[name] = name.defaultValue; return }
            guard let sent = v.array?.compactMap(\.string) else { return }
            let codes = sent.filter { (2...3).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isLowercase } }
            guard codes.count == sent.count, codes.count <= 20 else { return }
            let own = AppSettings.shared[name]
            // An iPhone keeps one language where this keeps several: the first changes, the rest stay behind it.
            let next = codes.count == 1 ? codes + own.filter { $0 != codes[0] } : codes
            if next != own { AppSettings.shared[name] = next }
        })
    }

    static func tail(_ key: String) -> String { key.firstIndex(of: "|").map { String(key[key.index(after: $0)...]) } ?? "" }
    private static func parts(_ key: String) -> (String, String) { let t = tail(key); return (t.firstIndex(of: "|").map { String(t[..<$0]) } ?? t, tail(t)) }

    // MARK: Sports

    private static var sports: SportsFavoritesStore { .shared }

    private static var sportsLines: [LinkLine] {
        var all: [LinkLine] = [
            .toggle("sports.chosen", start: false, read: { sports.favorites.chosen == true }, write: { if $0 { sports.adopt { $0.chosen = true } } }),
            LinkLine(key: "team|", read: {
                Dictionary(sports.favorites.teams.map { t in
                    ("team|\(t.leagueKey)|\(t.id)", .object(["id": .string(t.id), "leagueKey": .string(t.leagueKey), "group": .string(t.group), "name": .string(t.name),
                                                             "abbr": .string(t.abbr), "logo": .string(LinkValue.string(t.logo).badge)]))
                }) { $1 }
            }, write: { changes in
                sports.adopt { favorites in
                    for (key, value) in changes.sorted(by: { $0.key < $1.key }) {
                        let held = favorites.teams.firstIndex { "team|\($0.leagueKey)|\($0.id)" == key }
                        if value.isNull { if let held { favorites.teams.remove(at: held) }; continue }
                        guard held == nil, let id = value["id"]?.text(60), let league = value["leagueKey"]?.text(60).flatMap(SportsLeagueCatalog.league(key:)),
                              let name = value["name"]?.text(120) else { continue }
                        favorites.teams.append(SportsTeam(id: id, leagueKey: league.key, group: league.group, name: name, abbr: value["abbr"]?.text(20) ?? "",
                                                          logo: value["logo"]?.badge ?? ""))
                    }
                }
            }, mark: { .array([$0["leagueKey"] ?? .null, $0["id"] ?? .null]) }),
            LinkLine(key: "league|", read: {
                // The starter leagues are not a choice, so they are not sent as one.
                guard sports.favorites.personalized else { return [:] }
                return Dictionary(sports.favorites.leagues.enumerated().map { ("league|" + $1, .object(["n": .number(Double($0))])) }) { $1 }
            }, write: { changes in
                let added = changes.filter { !$0.value.isNull }.sorted { ($0.value["n"]?.number ?? 0, $0.key) < ($1.value["n"]?.number ?? 0, $1.key) }.map { tail($0.key) }
                sports.adopt { favorites in
                    let before = favorites.personalized ? favorites.leagues : []
                    var next = before.filter { changes["league|" + $0]?.isNull != true }
                    next += added.filter { !next.contains($0) && SportsLeagueCatalog.league(key: $0) != nil }
                    guard next != before else { return }
                    favorites.leagues = next
                    favorites.personalized = true
                    favorites.chosen = true
                }
            }, mark: { _ in .number(1) }),
            LinkLine(key: "esports|", read: {
                Dictionary(SportsEsportsStore.shared.teams.map { t in
                    ("esports|\(t.title.rawValue)|\(t.key)", .object(["game": .string(t.title.rawValue), "id": .string(t.teamID), "name": .string(t.name),
                                                                      "logo": .string(LinkValue.string(t.logo ?? "").badge)]))
                }) { $1 }
            }, write: { changes in
                let store = SportsEsportsStore.shared
                for (key, value) in changes {
                    let held = store.teams.first { "esports|\($0.title.rawValue)|\($0.key)" == key }
                    if value.isNull { if let held { store.toggle(held) }; continue }
                    guard held == nil, let title = SportsEsportsTitle(rawValue: parts(key).0), let name = value["name"]?.text(120) else { continue }
                    store.toggle(SportsEsportsClub(title: title, teamID: value["id"]?.text(80) ?? "", name: name, logo: value["logo"]?.badge.nilIfEmpty))
                }
            }, mark: { _ in .number(1) }),
        ]
        for row in SportsPageRow.allCases {
            all.append(.toggle("sports.hidden|" + row.rawValue, start: SportsPageRow.hiddenAtFirst.contains(row.rawValue),
                               read: { !sports.shows(row) }, write: { if sports.shows(row) == $0 { sports.set(row, shown: !$0) } }))
        }
        return all
    }

    // MARK: Manga

    private static var mangaLines: [LinkLine] {
        [
            .one("manga.pref|language", start: .string("en"), read: { .string(AppSettings.shared[.mangaChapterLanguage]) }, write: { v in
                guard let code = v.isNull ? "en" : v.string, (2...6).contains(code.count), code.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }) else { return }
                if AppSettings.shared[.mangaChapterLanguage] != code { AppSettings.shared[.mangaChapterLanguage] = code }
            }),
            setting("manga.pref|autoNext", .mangaAutoNextChapter),
            setting("manga.pref|rtl", .mangaReaderRTL),
            setting("manga.pref|dataSaver", .mangaDataSaver),
            LinkLine(key: "manga.layout|", read: {
                Dictionary(uniqueKeysWithValues: AppSettings.shared[.mangaLayouts].filter { $0.key.hasPrefix("a:") }.map {
                    ("manga.layout|" + $0.key, .object(["mode": .string($0.value)]))
                })
            }, write: { changes in
                var picks = AppSettings.shared[.mangaLayouts]
                for (key, value) in changes where tail(key).hasPrefix("a:") {
                    picks[tail(key)] = value["mode"]?.string.flatMap(MangaReaderMode.init(rawValue:))?.rawValue
                }
                if picks != AppSettings.shared[.mangaLayouts] { AppSettings.shared[.mangaLayouts] = picks }
            }, mark: { $0["mode"] ?? .null }),
        ]
    }

    // MARK: Live TV

    /// What makes the same playlist on two devices one.
    static var playlistIdentities: [(id: String, identity: String?)] {
        IPTVStore.shared.sources.map { list in
            (list.id, list.xtream.map { LinkPlaylist.identity(address: $0.server, user: $0.username) } ?? LinkPlaylist.identity(address: list.url))
        }
    }

    static func channelKey(_ channel: IPTVChannel) -> String {
        if let id = channel.xtreamStreamID { return "x:" + id }
        if let id = channel.tvgID, !id.isEmpty { return "t:" + id }
        return "n:" + channel.name.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Group names of a playlist, which can hold a hundred thousand channels: gathered once for each time it loads.
    private static var groupNames: [String: (count: Int, last: String, names: Set<String>)] = [:]
    private static func groups(of list: String) -> Set<String> {
        let channels = IPTVStore.shared.liveChannels(of: list), last = channels.last?.id ?? ""
        if let known = groupNames[list], known.count == channels.count, known.last == last { return known.names }
        let names = Set(channels.compactMap(\.group))
        groupNames[list] = (channels.count, last, names)
        return names
    }

    private static func liveLines(_ held: @escaping (String) -> LinkValue?, _ playlists: LinkPlaylistKeys) -> [LinkLine] {
        var live: IPTVStore { .shared }
        func keys() -> [String: String]? { playlists.keys(playlistIdentities) }
        func lists(_ key: String) -> [String] { (keys() ?? [:]).filter { $0.value == parts(key).0 }.keys.sorted() }
        return [
            LinkLine(key: "live.fav|", read: {
                guard let keys = keys() else { return nil }
                return Dictionary(live.favorites.compactMap { favorite -> (String, LinkValue)? in
                    let channel = favorite.channel
                    return keys[channel.playlistID].map { ("live.fav|\($0)|\(channelKey(channel))", .object(["name": .string(channel.name)])) }
                }) { a, _ in a }
            }, write: { changes in
                for (key, value) in changes {
                    let channel = parts(key).1
                    for list in lists(key) {
                        let held = live.favorites.map(\.channel).filter { $0.playlistID == list && channelKey($0) == channel }
                        if value.isNull { held.forEach(live.toggleFavorite); continue }
                        if !held.isEmpty { break }
                        let all = live.liveChannels(of: list), same = all.filter { channelKey($0) == channel }, name = value["name"]?.string ?? ""
                        guard let found = same.first(where: { $0.name == name }) ?? same.first ?? (name.isEmpty ? nil : all.first { $0.name == name }) else { continue }
                        if !live.isFavorite(found) { live.toggleFavorite(found) }
                        break
                    }
                }
            }, mark: { _ in .number(1) }, retry: true, away: { lists($0).isEmpty }),
            // This app hides and pins a group by its name, whichever playlist it is in.
            LinkLine(key: "live.group|", read: {
                guard let keys = keys() else { return nil }
                _ = live.lineup.groups.count
                var out: LinkLine.Values = [:]
                for list in live.sources {
                    guard let key = keys[list.id] else { continue }
                    // What can't be seen yet is neither hidden nor shown.
                    guard live.hasLoaded(list.id) else { return nil }
                    for group in groups(of: list.id) {
                        let hidden = live.isGroupHidden(group), pinned = live.pinnedGroups.contains(group)
                        if hidden || pinned { out["live.group|\(key)|\(group)"] = .object(["hidden": .bool(hidden), "pinned": .bool(pinned)]) }
                    }
                }
                return out
            }, write: { changes in
                for (key, value) in changes where !lists(key).isEmpty {
                    let group = parts(key).1, hidden = value["hidden"]?.bool == true, pinned = value["pinned"]?.bool == true && !hidden
                    guard !group.isEmpty else { continue }
                    // Either one undoes the other, so the one that goes comes first.
                    if live.isGroupHidden(group), !hidden { live.toggleGroupHidden(group) }
                    if live.pinnedGroups.contains(group), !pinned { live.toggleGroupPinned(group) }
                    if !live.isGroupHidden(group), hidden { live.toggleGroupHidden(group) }
                    if !live.pinnedGroups.contains(group), pinned { live.toggleGroupPinned(group) }
                }
            }, retry: true, away: { lists($0).isEmpty }),
        ]
    }

    // MARK: Lists, the watchlist and Continue Watching

    private static func isTitle(_ id: String) -> Bool { !id.isEmpty && id.count <= 200 && !id.contains { $0 == "|" || $0.isWhitespace } }
    private static func type(_ type: MediaType) -> LinkValue { .string(type == .movie ? "movie" : "series") }
    private static func poster(_ url: URL?) -> LinkValue { .string(LinkValue.poster(url?.absoluteString) ?? "") }
    private static func item(_ id: String, _ value: LinkValue, _ name: String) -> MediaItem {
        let type: MediaType = value["type"]?.string != "series" ? .movie : StremioLibraryIDs.isAnime(id) ? .anime : .series
        return MediaItem(id: id, type: type, title: name, poster: value["poster"]?.poster.flatMap(URL.init(string:)))
    }
    private static func milliseconds(_ date: Date?) -> Double? { date.map { ($0.timeIntervalSince1970 * 1000).rounded() } }

    private static var titleLines: [LinkLine] {
        var library: LibraryStore { .shared }
        return [
            LinkLine(key: "list|", read: {
                Dictionary(CustomListsStore.shared.lists.map { list in
                    ("list|" + list.id.lowercased(), .object(["name": .string(list.name), "items": .array(list.items.filter { isTitle($0.id) }.map {
                        .object(["id": .string($0.id), "type": type($0.type), "name": .string($0.title), "poster": poster($0.poster)])
                    })]))
                }) { $1 }
            }, write: { changes in
                let store = CustomListsStore.shared
                for (key, value) in changes {
                    let held = store.lists.first { $0.id.lowercased() == tail(key) }
                    if value.isNull { if let held { store.adopt(held.id, nil) }; continue }
                    guard let name = value["name"]?.text(120), let rows = value["items"]?.array else { continue }
                    var list = held ?? CustomList(id: tail(key), name: name)
                    list.name = name
                    list.items = rows.prefix(500).compactMap { row in
                        guard let id = row["id"]?.text(200), isTitle(id) else { return nil }
                        return held?.items.first { $0.id == id } ?? item(id, row, row["name"]?.text(200) ?? "")
                    }
                    if list != held { list.updatedAt = Date() }
                    store.adopt(list.id, list)
                }
            }),
            LinkLine(key: "watchlist|", read: {
                Dictionary(library.own.watchlist.filter { isTitle($0.id) && [.movie, .series, .anime].contains($0.type) }.map {
                    ("watchlist|" + $0.id, .object(["type": type($0.type), "name": .string($0.title), "poster": poster($0.poster)]))
                }) { a, _ in a }
            }, write: { changes in
                for (key, value) in changes {
                    let id = tail(key), name = value["name"]?.text(200)
                    guard isTitle(id), value.isNull || name != nil, (library.mirror.items[id]?.isBookmarked == true) == value.isNull else { continue }
                    let title = library.mirror.items[id]?.mediaItem ?? item(id, value, name ?? "")
                    if value.isNull { library.remove(title) } else { library.add(title) }
                }
            }, mark: { _ in .number(1) }, when: { milliseconds(library.mirror.items[tail($0)]?.created) }),
            LinkLine(key: "watch|", read: {
                Dictionary(library.own.continueWatching.prefix(100).compactMap { entry -> (String, LinkValue)? in
                    let id = entry.item.id, video = entry.episodeID ?? id, next = entry.isUpNext || entry.duration <= 0
                    guard isTitle(id), !video.contains("|") else { return nil }
                    var row: [String: LinkValue] = ["type": type(entry.item.type), "name": .string(entry.item.title), "poster": poster(entry.item.poster),
                                                    "position": .number(next ? 0 : entry.position.rounded()), "duration": .number(next ? 0 : entry.duration.rounded())]
                    // Ready to start, after the one before it was finished.
                    if next { row["next"] = .bool(true) }
                    return ("watch|\(id)|\(video)", .object(row))
                }) { a, _ in a }
            }, write: { changes in
                // The next episode comes with the one before it taken off; that goes first.
                for (key, value) in changes.sorted(by: { $0.value.isNull && !$1.value.isNull }) {
                    let (id, video) = parts(key)
                    // The title on screen keeps its place until it is closed.
                    guard isTitle(id), !video.isEmpty, PlayerPresenter.shared.current?.item.map(library.recordID(for:)) != id else { continue }
                    let held = library.own.continueWatching.first { $0.item.id == id }
                    if value.isNull {
                        if let held, (held.episodeID ?? id) == video { library.dismissFromContinueWatching(held) }
                        continue
                    }
                    let next = value["next"]?.bool == true, position = value["position"]?.number ?? -1, duration = value["duration"]?.number ?? 0
                    guard let name = value["name"]?.text(200), next || (position >= 0 && duration > 0 && position <= duration && duration < 360_000) else { continue }
                    // It is already up next here, after an episode this app knows was finished.
                    if next, held?.isUpNext == true, held?.episodeID == video { continue }
                    library.adoptProgress(library.mirror.items[id]?.mediaItem ?? item(id, value, name), video: video, position: position, duration: duration, next: next)
                }
            }, mark: { .array([.number((($0["position"]?.number ?? 0) / 15).rounded(.down)), $0["next"] ?? .null]) },
            when: { key in milliseconds(library.own.continueWatching.first { $0.item.id == parts(key).0 }?.lastWatched) },
            // An episode stops being offered after a while. That is this app tidying up, not the viewer.
            away: { key in
                guard let record = library.mirror.items[parts(key).0], library.mirror.dismissed[record.id] == nil, let last = record.state.lastWatchedDate else { return false }
                return record.state.videoID != parts(key).1 && Date().timeIntervalSince(last) > LibraryStore.upNextWindow
            }),
        ]
    }

    // MARK: Themes

    private static var artStamps: [String: String] = [:]
    static func forgetArtStamps() { artStamps = [:] }

    private static var themeLines: [LinkLine] {
        var store: ThemeStore { .shared }
        return [
            LinkLine(key: "theme|", read: {
                Dictionary(store.customThemes.compactMap { theme in LinkValue(theme).map { ("theme|" + theme.id, $0) } }) { $1 }
            }, write: { changes in
                for (key, value) in changes {
                    if value.isNull { store.remove(tail(key)); continue }
                    guard let theme = value.decoded(PortableTheme.self), theme.id == tail(key) else { continue }
                    store.save(theme)
                }
            }),
            LinkLine(key: "theme.art|", read: {
                var out: LinkLine.Values = [:]
                for theme in store.customThemes where theme.background != nil {
                    if artStamps[theme.id] == nil, let data = store.art(theme.id) { artStamps[theme.id] = stamp(data) }
                    if let stamp = artStamps[theme.id] { out["theme.art|" + theme.id] = .string(stamp) }
                }
                return out
            }, write: { changes in
                for (key, value) in changes {
                    guard let data = value["jpeg"]?.string.flatMap({ Data(base64Encoded: $0) }), var theme = store.customThemes.first(where: { $0.id == tail(key) }) else { continue }
                    if theme.background == nil { theme.background = .init(dim: 0.65) }
                    store.save(theme, art: data)
                }
                // Saving tells of a change a moment later; the new stamp is needed now.
                forgetArtStamps()
            }, // tvOS clears pictures when storage runs low, which isn't the viewer taking one off.
            away: { key in store.customThemes.contains { $0.id == tail(key) && $0.background != nil } },
            load: { key in store.art(tail(key)).map { .object(["jpeg": .string($0.base64EncodedString())]) } }),
            LinkLine(key: "theme.use", read: { store.followsOthers ? ["theme.use": sharedTheme(store.activeID)] : nil }, write: { changes in
                guard store.followsOthers, let sent = changes["theme.use"] else { return }
                if let look = sent["look"]?.string, store.use(look) { return }
                if let id = sent["id"]?.string { store.use(id) }
            }),
        ]
    }
    /// Studio grey goes out as Studio with a `look`: Harbor apps from before it know only `id`, and would ignore a new one.
    private static func sharedTheme(_ id: String) -> LinkValue {
        id == HarborTheme.studioGrey.id ? .object(["id": .string(HarborTheme.studio.id), "look": .string(id)]) : .object(["id": .string(sharedName(id))])
    }
    /// This app's only MinUI is the dark one.
    private static func sharedName(_ id: String) -> String { id == "minui" ? "minui-dark" : id }
    static func stamp(_ data: Data) -> String { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }

    // MARK: Sealed

    /// Channel lists, keys, sign-ins, the PIN, addons and the whole Home layout. They travel sealed: to iPhones the viewer
    /// shares them with, and in the sealed file on GitHub (CloudSync), which only the sync passphrase opens.
    static func sealedLines(_ playlists: LinkPlaylistKeys) -> [LinkLine] {
        func sealed(_ key: String, _ values: @escaping () -> LinkLine.Values?, _ write: @escaping (LinkLine.Values) -> Void) -> LinkLine {
            LinkLine(key: key, read: { values()?.mapValues { .string(stamp($0.data)) } }, write: write, load: { values()?[$0] })
        }
        func secret(_ key: String, _ read: @escaping () -> String, _ write: @escaping (String) -> Void) -> LinkLine {
            sealed(key, { let own = read(); return own.isEmpty ? [:] : [key: .string(own)] }, { changes in
                guard let value = changes[key] else { return }
                if value.isNull { write("") }
                else if let text = value.string, (4...400).contains(text.count), text.unicodeScalars.allSatisfy({ (0x21...0x7e).contains($0.value) }) { write(text) }
            })
        }
        var live: IPTVStore { .shared }
        func keys() -> [String: String]? { playlists.keys(playlistIdentities) }
        var all: [LinkLine] = [
            sealed("live.list|", {
                guard let keys = keys() else { return nil }
                return Dictionary(live.sources.compactMap { list -> (String, LinkValue)? in
                    guard let key = keys[list.id] else { return nil }
                    let value: [String: LinkValue] = if let login = list.xtream {
                        ["kind": .string("xtream"), "name": .string(list.name), "server": .string(login.server), "username": .string(login.username), "password": .string(login.password)]
                    } else {
                        ["kind": .string("m3u"), "name": .string(list.name), "url": .string(list.url), "epg": .string(list.epgURL ?? "")]
                    }
                    return ("live.list|" + key, .object(value))
                }) { a, _ in a }
            }, { changes in
                guard let keys = keys() else { return }
                for (key, value) in changes {
                    let held = keys.filter { $0.value == tail(key) }.keys.sorted()
                    if value.isNull { held.forEach(live.removePlaylist); continue }
                    guard let name = value["name"]?.text(120) else { continue }
                    let made: IPTVPlaylist
                    if value["kind"]?.string == "xtream" {
                        guard let server = webAddress(value["server"]), let user = value["username"]?.text(300), let password = value["password"]?.text(300) else { continue }
                        made = .xtream(name: name, server: server, username: user, password: password)
                    } else {
                        guard value["kind"]?.string == "m3u", let url = webAddress(value["url"]) else { continue }
                        made = .m3u(name: name, url: url, epgURL: webAddress(value["epg"]))
                    }
                    guard !held.isEmpty else { live.addPlaylist(made); continue }
                    for id in held {
                        guard var list = live.playlist(id: id) else { continue }
                        list.name = name
                        // A new password on the same list: it keeps its id, and so its favourites. The same login written
                        // another way stays as it is, since it names its channels differently.
                        if list.xtreamCredentials != made.xtreamCredentials || made.xtreamCredentials == nil {
                            (list.kind, list.url, list.xtream, list.epgURL) = (made.kind, made.url, made.xtream, made.epgURL ?? list.epgURL)
                        }
                        live.updatePlaylist(list)
                    }
                }
            }),
            secret("key|tmdb", { AppSettings.shared[.tmdbKey] }, { key in
                guard AppSettings.shared[.tmdbKey] != key else { return }
                AppSettings.shared[.tmdbKey] = key
                NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
            }),
            secret("together", { TogetherStore.shared.relayURL }, { value in
                if value.isEmpty || (["ws://", "wss://", "http://", "https://"].contains(where: value.hasPrefix) && !value.contains("@")) { TogetherStore.shared.relayURL = value }
            }),
        ]
        let services: [(DebridService, String)] = [(.realDebrid, "realdebrid"), (.torBox, "torbox"), (.allDebrid, "alldebrid"), (.premiumize, "premiumize"), (.debridLink, "debridlink")]
        // The viewer's own book and audiobook servers. Under "key|", which never goes into the Harbor account.
        var servers = sealed("key|server|", {
            Dictionary(OwnServers.all.compactMap { server -> (String, LinkValue)? in
                // A server whose password can't be read right now is left as it is everywhere.
                guard let secret = OwnServerSecrets.read(server.id) else { return nil }
                return ("key|server|" + serverName(server), .object([
                    "kind": .string(server.kind.rawValue), "name": .string(server.name), "address": .string(secret.feed ?? server.base),
                    "username": .string(server.username ?? ""), "password": .string(secret.password ?? ""), "key": .string(secret.key ?? ""),
                    "usesKey": .bool(server.usesKey),
                ]))
            }) { a, _ in a }
        }, { changes in
            for (key, value) in changes {
                let held = OwnServers.all.first { "key|server|" + serverName($0) == key }
                if value.isNull { if let held { OwnServers.remove(held.id) }; continue }
                guard let kind = value["kind"]?.string.flatMap(OwnServerKind.init(rawValue:)), let address = webAddress(value["address"]), let url = URL(string: address) else { continue }
                var secret = OwnServerSecret(password: value["password"]?.text(400), key: value["key"]?.text(1000))
                if kind == .opds { secret.feed = address }
                let usesKey = value["usesKey"] == .bool(true), username = usesKey ? nil : value["username"]?.text(300)
                let base = kind == .opds ? OwnServerHTTP.origin(url) : address
                let server = OwnServer(id: held?.id ?? OwnServers.id(kind, url, username), kind: kind, name: value["name"]?.text(120) ?? kind.name, base: base, username: username, usesKey: usesKey)
                guard server != held || OwnServerSecrets.read(server.id) != secret else { continue }
                try? OwnServers.save(server, secret: secret)
            }
        })
        // A server whose password can't be read right now wasn't removed. A feed's name needs its secret, so while one
        // can't be read, none of them counts as removed.
        servers.away = { key in
            OwnServers.all.contains { OwnServerSecrets.read($0.id) == nil && ($0.kind == .opds || "key|server|" + serverName($0) == key) }
        }
        all.append(servers)
        for (service, name) in services {
            all.append(secret("key|debrid|" + name, { DebridAccounts.shared.key(for: service) }, { DebridAccounts.shared.setKey($0, for: service) }))
        }
        for (key, name) in [("key|omdb", SettingKey<String>.omdbKey), ("key|rpdb", .rpdbKey), ("key|mdblist", .mdblistKey), ("key|fanart", .fanartKey),
                            ("key|wyzie", .wyzieApiKey), ("key|theintrodb", .theIntroDbKey)] {
            all.append(secret(key, { AppSettings.shared[name] }, { if AppSettings.shared[name] != $0 { AppSettings.shared[name] = $0 } }))
        }
        all += sessionLines(sealed)
        // The profile's PIN. The pads here take four digits, so a longer one from another device is left out.
        var pin = secret("key|pin", { AppSettings.shared.activeProfile.pin }, { value in
            var profile = AppSettings.shared.activeProfile
            guard !profile.isKid, profile.pin != value, value.isEmpty || (value.count == 4 && value.allSatisfy { ("0"..."9").contains($0) }) else { return }
            profile.pin = value
            AppSettings.shared.updateProfile(profile)
        })
        pin.away = { _ in !AppSettings.shared.activeProfile.pin.isEmpty }
        all.append(pin)
        all.append(LinkLine(key: CloudAddons.family, read: { AddonStore.shared.syncValues }, write: { AddonStore.shared.applySynced($0) }, retry: true))
        // Manga, book and stream extensions, the same way.
        all.append(ExtensionHost.placer.line)
        // How Home is arranged, addon rows included, the same on every Harbor (an addon row's name can hold a key, so the plain
        // `set|tvos|` ones leave addon rows out).
        let settings = AppSettings.shared
        all.append(CloudLayout.line(names: {
            CloudLayout.tv(AddonStore.shared.addons.map { addon in
                CloudLayout.Addon(url: addon.transportUrl, manifest: addon.manifest.id, catalogs: (addon.manifest.catalogs ?? []).map { ($0.type, $0.id) })
            })
        }, rows: { _ in
            let numbered = settings[.homeNumberedRows]
            return CloudLayout.Shared(order: settings[.homeRowOrder], hidden: settings[.homeHiddenRows], names: settings[.homeRowNames],
                                      ranked: numbered.filter(\.value).map(\.key), plain: numbered.filter { !$0.value }.map(\.key),
                                      shown: settings[.homeExtraRows])
        }, apply: { rows in
            var numbered = Dictionary(rows.plain.map { ($0, false) }) { a, _ in a }
            for id in rows.ranked { numbered[id] = true }
            if settings[.homeRowOrder] != rows.order { settings[.homeRowOrder] = rows.order }
            if settings[.homeHiddenRows] != rows.hidden { settings[.homeHiddenRows] = rows.hidden }
            if settings[.homeExtraRows] != rows.shown { settings[.homeExtraRows] = rows.shown }
            if settings[.homeRowNames] != rows.names { settings[.homeRowNames] = rows.names }
            if settings[.homeNumberedRows] != numbered { settings[.homeNumberedRows] = numbered }
            // Another Apple TV may still send a row by its old name.
            HomeLayout.adoptOldChoices()
        }, carry: {
            UserDefaults.standard.data(forKey: "home.sharedCarry." + settings.activeProfileID)
                .flatMap { try? JSONDecoder().decode(CloudLayout.Carry.self, from: $0) } ?? CloudLayout.Carry()
        }, keep: { carry in
            if let data = try? JSONEncoder().encode(carry) { UserDefaults.standard.set(data, forKey: "home.sharedCarry." + settings.activeProfileID) }
        }))
        // What the top banner shows, rows the viewer added and a Home built from tiles (`parity/shared/KEYS.md`). They name rows by
        // their shared names, also on this Apple TV, so nothing is lost when an addon is missing here.
        all += HomeLink.lines
        return all
    }

    /// Tracker and Stremio sign-ins. A sign-out never spreads (`away`), and an older pair never replaces a newer one.
    private static func sessionLines(_ sealed: (String, @escaping () -> LinkLine.Values?, @escaping (LinkLine.Values) -> Void) -> LinkLine) -> [LinkLine] {
        func session(_ key: String, _ read: @escaping () -> LinkValue?, _ adopt: @escaping (LinkValue) -> Void) -> LinkLine {
            var line = sealed(key, { read().map { [key: $0] } ?? [:] }, { changes in
                if let value = changes[key], !value.isNull { adopt(value) }
            })
            line.away = { _ in true }
            return line
        }
        func ms(_ date: Date) -> LinkValue { .number((date.timeIntervalSince1970 * 1000).rounded()) }
        return [
            session("key|trakt", {
                guard let s = TraktAPI.session else { return nil }
                var out: [String: LinkValue] = ["accessToken": .string(s.accessToken), "refreshToken": .string(s.refreshToken),
                                                "createdAt": .number(s.createdAt), "expiresIn": .number(s.expiresIn)]
                if let name = s.username { out["username"] = .string(name) }
                return .object(out)
            }, { value in
                // Harbor's own Trakt app only: this app has no place for the viewer's own.
                guard value["own"]?.bool != true, let access = value["accessToken"]?.token, let refresh = value["refreshToken"]?.token,
                      let created = value["createdAt"]?.number, let lasts = value["expiresIn"]?.number, created > 0, lasts > 0 else { return }
                if let held = TraktAPI.session, held.accessToken == access || held.createdAt > created { return }
                TraktAPI.store(TraktSession(accessToken: access, refreshToken: refresh, createdAt: created, expiresIn: lasts, username: value["username"]?.text(100)))
            }),
            session("key|simkl", {
                SimklAPI.session.map { s in .object(s.username.map { ["accessToken": .string(s.accessToken), "username": .string($0)] } ?? ["accessToken": .string(s.accessToken)]) }
            }, { value in
                guard value["own"]?.bool != true, let access = value["accessToken"]?.token, SimklAPI.session?.accessToken != access else { return }
                SimklAPI.store(SimklSession(accessToken: access, username: value["username"]?.text(100)))
            }),
            session("key|anilist", {
                AniListAPI.session.map { s in .object(["accessToken": .string(s.accessToken), "userId": .number(Double(s.userID)), "userName": .string(s.username), "expiresAt": ms(s.expiresAt)]) }
            }, { value in
                guard let access = value["accessToken"]?.token, AniListAPI.session?.accessToken != access, let id = value["userId"]?.number, id > 0, id < 1e12,
                      let ends = value["expiresAt"]?.moment, ends > Date() else { return }
                AniListAPI.store(AniListSession(accessToken: access, userID: Int(id), username: value["userName"]?.text(100) ?? "AniList", expiresAt: ends))
            }),
            session("key|mal", {
                guard let s = MALAPI.session else { return nil }
                var out: [String: LinkValue] = ["accessToken": .string(s.accessToken), "refreshToken": .string(s.refreshToken), "expiresAt": ms(s.expiresAt), "userName": .string(s.username)]
                if s.ownApp { out["own"] = .bool(true); out["clientId"] = .string(s.clientID) }
                return .object(out)
            }, { value in
                guard let access = value["accessToken"]?.token, let refresh = value["refreshToken"]?.token, let ends = value["expiresAt"]?.moment else { return }
                let own = value["own"]?.bool == true
                let client = own ? (value["clientId"]?.token ?? "") : MALAPI.harborClientID
                guard !own || client == MALAPI.ownClientID else { return }
                if let held = MALAPI.session, held.accessToken == access || held.expiresAt > ends { return }
                MALAPI.store(MALSession(accessToken: access, refreshToken: refresh, expiresAt: ends, username: value["userName"]?.text(100) ?? "MyAnimeList", clientID: client, ownApp: own))
            }),
            session("key|stremio", { StremioAccount.shared.sharedSession }, { StremioAccount.shared.adoptShared($0) }),
        ]
    }

    /// The same server on two devices, whatever each calls it.
    private static func serverName(_ server: OwnServer) -> String {
        let address = OwnServerSecrets.read(server.id)?.feed ?? server.base
        return stamp(Data([server.kind.rawValue, address, server.usesKey ? "" : server.username ?? ""].joined(separator: "\n").utf8))
    }

    private static func webAddress(_ value: LinkValue?) -> String? {
        guard let text = value?.text(2000), let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.host?.isEmpty == false else { return nil }
        return text
    }
}
