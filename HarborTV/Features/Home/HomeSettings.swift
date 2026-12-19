import Foundation

extension SettingKey where Value == Bool {
    /// "Classic Stremio" Home: Continue Watching followed by every installed addon catalog, nothing else.
    static let homeClassicMode = SettingKey("home.classicMode", default: false)
    /// The quiet "New for you" row: episodes that came out of shows being watched. tvOS lets no app send a notification.
    static let homeNewEpisodes = SettingKey("home.newEpisodes", default: true)
    /// Keep addon catalogs whose name duplicates one of Harbor's own rows.
    static let homeShowAllAddonRows = SettingKey("home.showAllAddonRows", default: false)
    /// The first-run "add a TMDB key / sign in" banner was dismissed.
    static let homeSetupBannerDismissed = SettingKey("home.setupBannerDismissed", default: false)
}

extension SettingKey where Value == [String] {
    /// Row ids in the order the viewer arranged them. Rows it does not name follow in their default order.
    static let homeRowOrder = SettingKey("home.rowOrder", default: [])
    /// Row ids hidden from Home (rails plus the fixed ids in `HomeRowID`).
    static let homeHiddenRows = SettingKey("home.hiddenRows", default: [])
    /// "tt…:season:episode" keys dismissed from the New episodes row.
    static let homeDismissedEpisodes = SettingKey("home.dismissedEpisodes", default: [])
    /// Extra rows (Airing Today, the anime rows) the viewer switched on.
    static let homeExtraRows = SettingKey("home.extraRows", default: [])
}

extension SettingKey where Value == [String: String] {
    /// Row id to the viewer's own name for it.
    static let homeRowNames = SettingKey("home.rowNames", default: [:])
}

extension SettingKey where Value == [String: Bool] {
    /// Row id to whether it is a numbered Top 10. Rows it does not name keep Harbor's choice.
    static let homeNumberedRows = SettingKey("home.numberedRows", default: [:])
}

/// Ids of the Home rows that are not catalog rails.
enum HomeRowID {
    static let continueWatching = "cw"
    /// The name every Harbor gives this row, so hiding it on one hides it on all.
    static let continueReading = "home-manga"
    static let top10 = "top10"
    static let newEpisodes = "new-episodes"
    /// The next episodes of followed shows. Studio only.
    static let comingUp = "coming-up"
    static let newChapters = "new-chapters"
    /// "Your games", also by the name every Harbor gives it.
    static let sports = "home-sports"
    /// A streaming service's row ("svc-netflix"). Studio shows them all as tabs of one "Streaming" row.
    static func isService(_ id: String) -> Bool { id.hasPrefix("svc-") }
    /// What this app called its rows before, to the shared names.
    static let renamed = ["reading": continueReading, "sports": sports]
    /// Harbor's own rows in the order they lead Home in Studio, where they can be moved like any other.
    static let own = [continueReading, newEpisodes, comingUp, sports, newChapters]
    /// One of those, or a row the viewer added: not a list of titles, so it has no numbers and feeds no banner.
    static func isOwn(_ id: String) -> Bool { own.contains(id) || HomeSources.isSource(id) }
    static let top10Today = "tmdb-top10-today"
    static let airingToday = "tmdb-airing-today"
    static let animeRows = ["a-tmdb-crunchyroll", "a-tmdb-netflix", "a-tmdb-manga", "a-tmdb-long"]
    /// Rows that wait in Customize Home until the viewer switches them on.
    static let extras: Set<String> = Set([airingToday] + animeRows)
}

/// The viewer's arrangement of Home: order and hidden rows, stored per profile.
enum HomeLayout {
    static var order: [String] {
        get { AppSettings.shared[.homeRowOrder] }
        set { AppSettings.shared[.homeRowOrder] = newValue }
    }

    static var hidden: Set<String> {
        Set(AppSettings.shared[.homeHiddenRows]).union(HomeRowID.extras.subtracting(AppSettings.shared[.homeExtraRows]))
    }

    static func isHidden(_ id: String) -> Bool {
        HomeRowID.extras.contains(id) ? !AppSettings.shared[.homeExtraRows].contains(id) : AppSettings.shared[.homeHiddenRows].contains(id)
    }

    static func name(_ id: String) -> String? { AppSettings.shared[.homeRowNames][id] }

    /// An empty name brings Harbor's own back.
    static func rename(_ id: String, to name: String) {
        var names = AppSettings.shared[.homeRowNames]
        names[id] = name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        AppSettings.shared[.homeRowNames] = names
    }

    static func numbered(_ id: String) -> Bool? { AppSettings.shared[.homeNumberedRows][id] }

    static func setNumbered(_ id: String, _ on: Bool) {
        var rows = AppSettings.shared[.homeNumberedRows]
        rows[id] = on
        AppSettings.shared[.homeNumberedRows] = rows
    }

    static func setHidden(_ id: String, _ hide: Bool) {
        if HomeRowID.extras.contains(id) {
            AppSettings.shared[.homeExtraRows] = AppSettings.shared[.homeExtraRows].filter { $0 != id } + (hide ? [] : [id])
            return
        }
        var list = AppSettings.shared[.homeHiddenRows].filter { $0 != id }
        if hide { list.append(id) }
        AppSettings.shared[.homeHiddenRows] = list
    }

    /// `ids` in the saved order. Of the ids it does not name, the ones that lead Home by default lead here too, and the
    /// rest follow at the end.
    static func arranged(_ ids: [String]) -> [String] {
        let saved = order
        guard !saved.isEmpty else { return ids }
        let live = Set(ids)
        var out = saved.filter { live.contains($0) }
        let placed = Set(out)
        let leading = Array(ids.prefix { !placed.contains($0) })
        out.append(contentsOf: ids.dropFirst(leading.count).filter { !placed.contains($0) })
        return leading.count == ids.count ? ids : leading + out
    }

    /// The whole of Studio's Home: Harbor's own rows among the catalog `rows`. Own rows the saved order names go where it says;
    /// the others stay next to the own row they follow by default, or at the top.
    static func page(own: [String], rows: [String]) -> [String] {
        var out = arranged(rows)
        let saved = order, live = Set(own)
        for (index, id) in saved.enumerated().reversed() where live.contains(id) && !out.contains(id) {
            if let next = saved[(index + 1)...].first(where: out.contains), let at = out.firstIndex(of: next) {
                out.insert(id, at: at)
            } else if let before = saved[..<index].last(where: out.contains), let at = out.firstIndex(of: before) {
                out.insert(id, at: at + 1)
            } else {
                out.insert(id, at: 0)
            }
        }
        for (index, id) in own.enumerated() where !out.contains(id) {
            let before = own[..<index].last.flatMap { out.firstIndex(of: $0) }
            out.insert(id, at: before.map { $0 + 1 } ?? 0)
        }
        return out
    }

    /// Choices made under the names and switches this app had before the rows were shared keep counting.
    static func adoptOldChoices() {
        let settings = AppSettings.shared, names = HomeRowID.renamed
        func renamed(_ ids: [String]) -> [String] {
            var seen = Set<String>()
            return ids.map { names[$0] ?? $0 }.filter { seen.insert($0).inserted }
        }
        if settings[.homeHiddenRows].contains(where: { names[$0] != nil }) { settings[.homeHiddenRows] = renamed(settings[.homeHiddenRows]) }
        if settings[.homeRowOrder].contains(where: { names[$0] != nil }) { settings[.homeRowOrder] = renamed(settings[.homeRowOrder]) }
        for (old, now) in names {
            guard let name = settings[.homeRowNames][old] else { continue }
            settings[.homeRowNames][old] = nil
            if settings[.homeRowNames][now] == nil { settings[.homeRowNames][now] = name }
        }
        // "New for you" had a switch of its own.
        if !settings[.homeNewEpisodes] {
            setHidden(HomeRowID.newEpisodes, true)
            setHidden(HomeRowID.comingUp, true)
            settings[.homeNewEpisodes] = true
        }
    }

    /// Moves `id` to `index` within `ids`, which are in the order shown, and saves the whole order.
    /// Ids saved earlier that are not live right now (another mode's rows, a disabled addon) keep their place at the end.
    static func move(_ id: String, to index: Int, among ids: [String]) {
        var list = ids
        guard let from = list.firstIndex(of: id) else { return }
        list.remove(at: from)
        list.insert(id, at: min(max(0, index), list.count))
        save(list)
    }

    /// Saves the whole order shown.
    static func save(_ ids: [String]) {
        let live = Set(ids)
        order = ids + order.filter { !live.contains($0) }
    }

    static func reset() {
        AppSettings.shared.reset(.homeRowOrder)
        AppSettings.shared.reset(.homeHiddenRows)
        AppSettings.shared.reset(.homeExtraRows)
        AppSettings.shared.reset(.homeRowNames)
        AppSettings.shared.reset(.homeNumberedRows)
        AppSettings.shared.reset(.homeHeroSource)
    }
}
