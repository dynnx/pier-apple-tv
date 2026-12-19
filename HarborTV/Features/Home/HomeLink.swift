import Foundation

/// Home's choices that travel under keys of their own (`parity/shared/KEYS.md`).
@MainActor
enum HomeLink {
    static var lines: [LinkLine] {
        [
            .one("key|home|banner", start: .null, read: { HomeBanner.source.map { .string($0) } ?? .null }, write: { value in
                guard value.isNull || value.string != nil else { return }
                change { HomeBanner.source = value.string }
            }),
            .one("key|home|feed", start: .null, read: { HomeBanner.feed == .trending ? .null : .string(HomeBanner.feed.rawValue) }, write: { value in
                guard let feed = value.isNull ? .trending : value.string.flatMap(HomeBanner.Feed.init) else { return }
                change { HomeBanner.feed = feed }
            }),
            LinkLine(key: HomeSources.family, read: { HomeSources.syncValues }, write: { changes in change { HomeSources.applySynced(changes) } }),
            .one("key|home|tiles", start: .null, read: { HomeTileStore.syncValue }, write: { value in change { HomeTileStore.applySynced(value) } }),
            .one("key|home|tilesOn", start: .null, read: { HomeTileStore.isOn ? .bool(true) : .null }, write: { value in
                guard value.isNull || value.bool != nil else { return }
                change { HomeTileStore.isOn = value.bool ?? false }
            }),
        ]
    }

    private static func change(_ make: () -> Void) {
        make()
        HomeModel.shared.layoutChanged()
    }
}
