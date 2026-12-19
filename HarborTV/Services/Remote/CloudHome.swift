import Foundation

extension CloudSync {
    static let shared = CloudSync(TVCloudHome.shared)
}

/// What the Harbor account keeps in sync on this Apple TV. How it is done is in `CloudSync`.
@MainActor
final class TVCloudHome: CloudHome {
    static let shared = TVCloudHome()
    private var settings: AppSettings { .shared }

    let ages = [3, 5, 7, 9, 12]
    let firstCanBeKid = true
    var asksWho: Bool {
        get { settings[.askWhoAtLaunch] }
        set { settings[.askWhoAtLaunch] = newValue }
    }
    var firstID: String { settings.profiles.contains { $0.id == "default" } ? "default" : settings.profiles[0].id }
    var activeID: String { settings.activeProfileID }
    var isSettling: Bool { RemoteSync.shared.isSettling }
    var profiles: [CloudProfile] {
        settings.profiles.map {
            CloudProfile(id: $0.id, name: $0.name, color: abs($0.colorIndex) % CloudProfile.colors.count, avatar: $0.avatar, age: $0.isKid ? settings.value(.kidsAgeBand, of: $0.id) : nil)
        }
    }

    /// It starts like any new profile here, not with the settings of whoever is watching.
    func add(_ profile: CloudProfile) -> String? {
        var made = settings.addProfile(name: profile.name, isKid: profile.age != nil, avatar: profile.avatar)
        made.colorIndex = profile.color
        settings.updateProfile(made)
        if let age = profile.age { settings.set(.kidsAgeBand, age, of: made.id) }
        return made.id
    }
    func update(_ profile: CloudProfile) {
        guard var held = settings.profiles.first(where: { $0.id == profile.id }) else { return }
        (held.name, held.colorIndex, held.avatar, held.isKid) = (profile.name, profile.color, profile.avatar, profile.age != nil)
        settings.updateProfile(held)
        if let age = profile.age, settings.value(.kidsAgeBand, of: held.id) != age { settings.set(.kidsAgeBand, age, of: held.id) }
    }
    func remove(_ id: String) { settings.deleteProfile(id: id) }

    func openChoices() -> (book: LinkBook, table: LinkTable, allowed: (String) -> Bool)? {
        guard !ParentalGate.isActive, !isSettling else { return nil }
        if !ThemeStore.followsOthersWasSet { ThemeStore.shared.followsOthers = true }
        let held = RemoteSync.shared.openForCloud()
        return (held.book, held.table, { _ in true })
    }
    func closeChoices(news: Bool) { RemoteSync.shared.closeForCloud() }
    /// Never for a kids profile.
    func openSealed() -> (book: LinkBook, table: LinkTable)? {
        guard !ParentalGate.isActive, !isSettling else { return nil }
        return RemoteSync.shared.openSealedForCloud()
    }
    /// Nobody can tell which titles suit a child.
    func openLibrary() -> (any LibraryShelf)? { ParentalGate.isActive || isSettling ? nil : MangaShelf.shared }
    func closeSealed(news: Bool) { RemoteSync.shared.closeForCloud() }
}

/// Settings only Harbor for Apple TV has, as `set|tvos|<name>`. This is the whole list: a key, a login, an address or
/// something that depends on the television (picture, sound, connection speed) must never be added. What both the Apple TV
/// and the iPhone know is in `LinkSyncTable`.
@MainActor
enum CloudSettings {
    static var lines: [LinkLine] {
        [
            setting(.accentID), setting(.reduceMotion), setting(.pureBlack), setting(.hiddenRooms), setting(.startRoom),
            setting(.region) { $0.count == 2 }, setting(.metadataLanguage) { $0.count <= 12 },
            // Home
            setting(.homeClassicMode), setting(.homeNewEpisodes), setting(.homeShowAllAddonRows),
            rows(.homeRowOrder), rows(.homeHiddenRows), rows(.homeExtraRows), rows(.homeRowNames), rows(.homeNumberedRows),
            setting(.calendarWeekStartsMonday),
            setting(.festiveTheme), setting(.festiveSnow), setting(.festiveHome), setting(.spooktoberHome),
            // The player
            setting(.playMode), setting(.playAutoCountdownSec) { (0...120).contains($0) },
            setting(.playerResume), setting(.playerForcedSubsWhenNativeAudio), setting(.playerPreferSDH), setting(.playerAutoNextStream),
            setting(.playerShowClock), setting(.playerSubtitlesAboveControls), setting(.playerShowSkipButton),
            setting(.playerSeekStep) { (1...600).contains($0) }, setting(.playerSeekBackStep) { (0...600).contains($0) },
            setting(.playerSkipButtonSeconds) { (0...600).contains($0) }, setting(.playerStillWatchingAfter) { (0...100).contains($0) },
            setting(.playerSleepCustomMinutes) { (1...1440).contains($0) },
            setting(.playerWatchedThreshold) { (1...100).contains($0) }, setting(.playerAnimeWatchedThreshold) { (1...100).contains($0) },
            setting(.playerNextEpisodeLead) { (-1...3600).contains($0) }, setting(.playerStallWait) { (0...600).contains($0) },
            setting(.playerStallSwitchWait) { (0...600).contains($0) }, setting(.playerDefaultSpeed) { (0.25...4).contains($0) },
            setting(.playerSubtitleDelayStep) { (0.01...10).contains($0) },
            setting(.playerSubtitleStyle), setting(.playerAspectMode), setting(.playerSeekPreviews),
            setting(.playerSecondSubtitlePlacement), setting(.playerSecondSubtitleLanguage),
            // Sources
            setting(.streamSeasonPacks), setting(.streamActiveFilterID), setting(.streamFilterLevel), setting(.streamSort), setting(.streamMode),
            setting(.streamRequirePreferredLanguage), setting(.streamTorrentsDisabled), setting(.streamCachedOnly), setting(.streamHideCinemaRecordings),
            setting(.streamPreferHDR), setting(.streamAddonTimeoutSec) { (1...300).contains($0) }, setting(.streamMaxSizeGB) { (0...1000).contains($0) },
            setting(.streamCustomFilters) { $0.count <= 50 },
            setting(.subtitlesUseAddons), setting(.subtitlesUseOpenSubtitles), setting(.subtitlesUseWyzie),
            setting(.skipUseAniSkip), setting(.skipUseIntroDBApp), setting(.skipUseSkipDB), setting(.skipUseTheIntroDB),
            setting(.trackerWatchedPercent) { (1...100).contains($0) },
            // Titles and anime
            setting(.metadataTranslateTitles), setting(.metadataTranslateDescriptions), setting(.metadataRatedPosters), setting(.metadataImageLanguages),
            setting(.streamingServicesEnabled),
            setting(.animeFavoriteGenres), setting(.animeExcludeOrigins), setting(.animeHideWatchedPicks), setting(.aniListOnHome),
            // Subling
            setting(.sublingOn), setting(.sublingTranslation), setting(.sublingReadings), setting(.sublingUnderlines), setting(.sublingTarget),
            setting(.sublingNative), setting(.sublingMeanings),
            setting(.sportsShowsOdds), setting(.sportsShowsMarketOdds),
            // Manga
            setting(.mangaUsesMangaDex), setting(.mangaNewestFirst), setting(.mangaReaderMode), setting(.mangaAutoLayout), setting(.mangaSmartSpreads),
            setting(.mangaSingleCover), setting(.mangaCropMargins), setting(.mangaPageGap), setting(.mangaDim), setting(.mangaWarmth),
            setting(.mangaScrollSpeed), setting(.mangaBackground), setting(.mangaInvert), setting(.mangaNightOnly),
            setting(.mangaNightStart) { (0...24).contains($0) }, setting(.mangaNightEnd) { (0...24).contains($0) },
        ]
    }

    private static func line<V: Codable>(_ key: SettingKey<V>, read: @escaping (V) -> V, join: @escaping (V, V) -> V, fits: @escaping (V) -> Bool) -> LinkLine {
        .one("set|tvos|" + key.name, start: LinkValue(key.defaultValue) ?? .null, read: { LinkValue(read(AppSettings.shared[key])) }, write: { value in
            guard let new = value.isNull ? key.defaultValue : value.decoded(V.self), fits(new) else { return }
            let held = AppSettings.shared[key], joined = join(new, held)
            if LinkValue(joined) != LinkValue(held) { AppSettings.shared[key] = joined }
        })
    }
    private static func setting<V: Codable>(_ key: SettingKey<V>, fits: @escaping (V) -> Bool = { _ in true }) -> LinkLine {
        line(key, read: { $0 }, join: { new, _ in new }, fits: fits)
    }
    /// How Home is arranged, without the rows of addons: their names hold the addon's address, and that can hold a key.
    private static func rows(_ key: SettingKey<[String]>) -> LinkLine {
        line(key, read: { $0.filter(CloudRows.isShared) }, join: CloudRows.joined, fits: { $0.count <= 500 })
    }
    private static func rows<V: Codable>(_ key: SettingKey<[String: V]>) -> LinkLine {
        line(key, read: { $0.filter { CloudRows.isShared($0.key) } }, join: CloudRows.joined, fits: { $0.count <= 500 })
    }
}
