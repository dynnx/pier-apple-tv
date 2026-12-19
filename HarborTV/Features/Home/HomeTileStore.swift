import Foundation

extension SettingKey where Value == String {
    /// The viewer's own Home: `HomeTiles.value` as JSON text, as it was saved or as it came from another device.
    static let homeTiles = SettingKey("home.tiles", default: "")
}

extension SettingKey where Value == Bool {
    /// Home shows the tiles instead of the normal rows. Switching it off keeps them.
    static let homeTilesOn = SettingKey("home.tilesOn", default: false)
}

/// Where the viewer's own Home is kept, per profile.
enum HomeTileStore {
    static var isOn: Bool {
        get { AppSettings.shared[.homeTilesOn] }
        set { if newValue != isOn { AppSettings.shared[.homeTilesOn] = newValue } }
    }

    static var tiles: [HomeTile] {
        get { HomeTiles.read(saved) }
        set { save(joined(HomeTiles.value(newValue))) }
    }

    /// Children, the Classic Stremio Home and the old look have the normal one.
    static var isAllowed: Bool { Studio.on && !AppSettings.shared[.homeClassicMode] && !ParentalGate.isActive }
    static var isShown: Bool { isOn && isAllowed }
    /// A banner shows the featured picks, so Home has to find them.
    static var needsPicks: Bool { tiles.contains { $0.kind == .banner && ($0.source == HomeTiles.mix || $0.source == HomeTiles.picks) } }

    private static var saved: LinkValue? { LinkValue(data: Data(AppSettings.shared[.homeTiles].utf8)) }

    /// Kinds of tiles only a newer app knows stay behind the tile they followed, so an edit here doesn't delete them there.
    private static func joined(_ value: LinkValue) -> LinkValue {
        guard var list = value.array, !list.isEmpty else { return value }
        var before: String?
        for raw in saved?.array ?? [] {
            guard let id = raw["id"]?.string, let kind = raw["kind"]?.string else { continue }
            if HomeTile.Kind(rawValue: kind) == nil, !list.contains(where: { $0["id"]?.string == id }) {
                let at = before.flatMap { before in list.firstIndex { $0["id"]?.string == before } }.map { $0 + 1 }
                list.insert(raw, at: at ?? (before == nil ? 0 : list.count))
            }
            before = id
        }
        return .array(list)
    }

    private static func save(_ value: LinkValue) {
        let text = value.array?.isEmpty == false ? String(decoding: value.data, as: UTF8.self) : ""
        if AppSettings.shared[.homeTiles] != text { AppSettings.shared[.homeTiles] = text }
    }

    // MARK: Sync

    static var syncValue: LinkValue { saved ?? .null }

    /// Kept as it came, so a tile this version doesn't know is still there for the others.
    static func applySynced(_ value: LinkValue) {
        guard value.isNull || value.array != nil else { return }
        save(value)
    }
}
