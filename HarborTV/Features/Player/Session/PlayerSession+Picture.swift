import Foundation

extension SettingKey where Value == PlayerPicture {
    static let playerPicture = SettingKey("player.picture", default: PlayerPicture())
}

extension SettingKey where Value == PlayerSmartPicture {
    static let playerSmartPicture = SettingKey("player.smartPicture", default: PlayerSmartPicture.off)
}

extension PlayerSession {
    private var isAnime: Bool { request.item.map { $0.type == .anime || $0.isAnimeID } ?? false }

    /// The kinds of video that smart picture was too much for since the app started, and the level that was fine.
    private static var smartCeilings: [String: PlayerSmartPicture] = [:]

    private func smartCase(_ video: PlayerVideoParams) -> String {
        "\(isAnime ? "anime" : "film"):\(PlayerPictureTier(width: video.width, height: video.height).rawValue)"
    }

    var smartPictureRest: String? {
        PlayerSmartPlan.restReason(isLive: isLive, quality: AppSettings.shared[.playerVideoQuality],
                                   inPictureInPicture: (engine as? MPVEngine)?.isFrameOutput ?? false)
    }

    /// The level at work now, which can be lower than the chosen one.
    var smartPictureLevel: PlayerSmartPicture {
        guard smartPicture != .off, smartPictureRest == nil, let video = state.video else { return .off }
        guard let ceiling = PlayerSession.smartCeilings[smartCase(video)] else { return smartPicture }
        let order = PlayerSmartPicture.allCases
        return (order.firstIndex(of: ceiling) ?? 0) < (order.firstIndex(of: smartPicture) ?? 0) ? ceiling : smartPicture
    }

    // MARK: Anime4K

    /// How much of Anime4K each kind of video still played smoothly with, since the app started.
    private static var anime4KCeilings: [String: PlayerAnime4K.Strength] = [:]

    /// A mode picked in the player counts for this video whatever the settings say.
    var anime4K: PlayerAnime4K {
        if let anime4KPicked { return anime4KPicked }
        let settings = AppSettings.shared
        return isAnime || !settings[.playerAnime4KAnimeOnly] ? settings[.playerAnime4K] : .off
    }
    var anime4KRest: String? {
        PlayerAnime4K.restReason(isLive: isLive, video: state.video, inPictureInPicture: (engine as? MPVEngine)?.isFrameOutput ?? false)
    }
    /// What runs now.
    var anime4KStrength: PlayerAnime4K.Strength {
        guard anime4K != .off, anime4KRest == nil, let video = state.video else { return .none }
        return PlayerSession.anime4KCeilings[smartCase(video)] ?? .full
    }

    /// Picking a mode is also a fresh try for a video it was turned down for.
    func setAnime4K(_ mode: PlayerAnime4K) {
        if let video = state.video { PlayerSession.anime4KCeilings[smartCase(video)] = nil }
        anime4KPicked = mode
        AppSettings.shared[.playerAnime4K] = mode
        refreshPicture()
    }

    /// Tells the engine about the dials and smart picture, when anything changed.
    func refreshPicture() {
        guard let engine = engine as? MPVEngine else { return }
        var orders = state.video.map {
            PlayerSmartPlan.orders(smartPictureLevel, dials: picture, video: $0, isAnime: isAnime, quality: AppSettings.shared[.playerVideoQuality])
        } ?? PlayerPictureOrders(picture: picture)
        orders.shaders = anime4K.files(anime4KStrength).compactMap(PlayerAnime4K.path)
        // Anime4K sharpens by itself; only what the viewer asked for comes on top.
        if !orders.shaders.isEmpty { orders.picture.sharpness = picture.sharpness }
        guard orders != appliedPicture else { return }
        // A new engine starts out neutral.
        if appliedPicture != nil || orders != PlayerPictureOrders() { engine.applyPicture(orders) }
        appliedPicture = orders
        pictureGuard.reset()
    }

    /// Heartbeat: keeps the picture in step with the video, and turns smart picture down when frames come too late.
    func followPicture(_ state: PlayerEngineState, now: Date) {
        refreshPicture()
        let level = smartPictureLevel, strength = anime4KStrength
        guard level != .off || strength != .none, let video = state.video, pictureGuard.check(state, now: now) else { return }
        // The heavier of the two goes first.
        if strength != .none {
            PlayerSession.anime4KCeilings[smartCase(video)] = strength.weaker
            show(notice: strength.weaker == .none ? "Anime4K is off for this video, so it plays smoothly"
                : "Anime4K turned down, so the video plays smoothly")
            refreshPicture()
            return
        }
        PlayerSession.smartCeilings[smartCase(video)] = level.weaker
        show(notice: level.weaker == .off ? "Smart picture is off for this video, so it plays smoothly"
            : "Smart picture turned down, so the video plays smoothly")
        refreshPicture()
    }

    func setPicture(_ picture: PlayerPicture) {
        self.picture = picture
        AppSettings.shared[.playerPicture] = picture
        refreshPicture()
    }

    func stepPicture(_ dial: PlayerPictureDial, _ direction: Int) {
        var next = picture
        let value = next[keyPath: dial.keyPath] + Double(direction) * dial.step
        next[keyPath: dial.keyPath] = min(dial.range.upperBound, max(dial.range.lowerBound, (value * 100).rounded() / 100))
        setPicture(next)
    }

    /// Choosing a level is also a fresh try for a video it was turned down for.
    func setSmartPicture(_ level: PlayerSmartPicture) {
        if let video = state.video { PlayerSession.smartCeilings[smartCase(video)] = nil }
        smartPicture = level
        AppSettings.shared[.playerSmartPicture] = level
        refreshPicture()
    }
}
