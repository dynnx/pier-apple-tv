import Foundation

/// Identifies an embedded track across reloads of the same file, where mpv's ids may be reassigned.
struct PlayerTrackKey: Hashable {
    var lang: String
    var title: String

    init(_ track: PlayerTrack) {
        lang = PlayerLanguage.normalize(track.lang)
        title = (track.title ?? "").lowercased()
    }

    func find(in tracks: [PlayerTrack], kind: PlayerTrack.Kind) -> PlayerTrack? {
        let candidates = tracks.filter { $0.kind == kind && !$0.isExternal }
        return candidates.first { PlayerTrackKey($0) == self } ?? candidates.first { PlayerLanguage.normalize($0.lang) == lang }
    }
}

/// What the viewer chose for subtitles during this session.
enum PlayerSubtitleChoice: Hashable {
    case off
    case embedded(PlayerTrackKey)
    case external(SubtitleOffer)
}

extension PlayerSession {
    // MARK: Preferences

    private var showPrefs: PlayerShowPrefs? {
        guard let id = request.item?.id else { return nil }
        return AppSettings.shared[.playerShowPrefs].last { $0.id == id }
    }

    private func remember(_ change: (inout PlayerShowPrefs) -> Void) {
        guard request.kind == .video, let id = request.item?.id else { return }
        var all = AppSettings.shared[.playerShowPrefs]
        var prefs = all.last { $0.id == id } ?? PlayerShowPrefs(id: id)
        change(&prefs)
        all.removeAll { $0.id == id }
        all.append(prefs)
        if all.count > 40 { all.removeFirst(all.count - 40) }
        AppSettings.shared[.playerShowPrefs] = all
    }

    private var audioLanguages: [String] {
        let base = AppSettings.shared[.audioLanguages]
        guard let own = showPrefs?.audioLang else { return base }
        return [own] + base.filter { PlayerLanguage.normalize($0) != own }
    }

    var subtitleLanguages: [String] {
        let base = AppSettings.shared[.subtitleLanguages]
        guard let own = showPrefs?.subtitleLang else { return base }
        return [own] + base.filter { PlayerLanguage.normalize($0) != own }
    }

    private var subtitlesOff: Bool {
        showPrefs?.subtitlesOff ?? AppSettings.shared[.playerSubtitlesOffByDefault]
    }

    // MARK: Defaults when a file opens

    func applyInitialTracks() {
        guard let engine else { return }
        let tracks = engine.state.tracks
        var audio = tracks.first { $0.kind == .audio && $0.isSelected }
        if let wanted = manualAudio?.find(in: tracks, kind: .audio) ?? PlayerTrackSelection.audio(tracks, languages: audioLanguages) {
            if !wanted.isSelected { engine.selectAudio(wanted.id) }
            audio = wanted
        }
        guard request.kind == .video || request.kind == .live else { return }

        switch manualSubtitle {
        case .off:
            engine.selectSubtitle(nil)
        case .embedded(let key):
            if let track = key.find(in: tracks, kind: .sub) { activate(track) }
        case .external(let offer):
            add(offer)
        case nil:
            let settings = AppSettings.shared
            let options = PlayerTrackSelection.SubtitleOptions(
                languages: subtitleLanguages, offByDefault: subtitlesOff,
                forcedWhenNativeAudio: settings[.playerForcedSubsWhenNativeAudio], preferSDH: settings[.playerPreferSDH])
            if let track = PlayerTrackSelection.subtitle(tracks, audio: audio, options: options) {
                activate(track)
            } else if !subtitlesOff, request.kind == .video {
                let nativeAudio = audio.map { PlayerLanguage.score(PlayerTrackSelection.audioLanguage($0), preferred: subtitleLanguages) >= 0 } ?? false
                // Nothing suitable in the file: fall back to the best subtitle the addons and providers offer.
                wantsExternalSubtitle = !(settings[.playerForcedSubsWhenNativeAudio] && nativeAudio)
                autoloadExternalSubtitle()
            }
        }
    }

    private func activate(_ track: PlayerTrack) {
        engine?.selectSubtitle(track.id)
        styledForSubtitleID = track.id
        engine?.applySubtitleStyle(drawnSubtitleStyle, styledTrack: track.isStyledSubtitle)
    }

    private func add(_ offer: SubtitleOffer) {
        if let existing = state.subtitleTracks.first(where: { $0.isExternal && $0.externalFilename == offer.url }) {
            activate(existing)
            return
        }
        loadingSubtitleURL = offer.url
        let language = PlayerLanguage.normalize(offer.lang)
        engine?.addSubtitle(url: offer.url, title: PlayerSession.title(of: offer), lang: language.isEmpty ? nil : language, select: true)
    }

    /// Loads a subtitle for Subling without making it the viewer's choice for the show.
    func showForSubling(_ offer: SubtitleOffer) { add(offer) }

    static func title(of offer: SubtitleOffer) -> String {
        if let label = offer.label, !label.isEmpty { return label }
        return PlayerLanguage.name(offer.lang)
    }

    func loadSubtitleOffers() {
        guard request.kind == .video else { return }
        subtitleOffers = request.externalSubtitles
        subtitleOffersLoading = true
        Task { [weak self, request] in
            let found = await PlayerHooks.externalSubtitles(request)
            guard let self, !self.stopped else { return }
            var seen = Set(self.subtitleOffers.map(\.url))
            self.subtitleOffers += found.filter { seen.insert($0.url).inserted }
            self.subtitleOffersLoading = false
            self.autoloadExternalSubtitle()
        }
    }

    private func autoloadExternalSubtitle() {
        guard wantsExternalSubtitle, fileLoaded, manualSubtitle == nil, !subtitleOffersLoading || !subtitleOffers.isEmpty,
              let offer = PlayerTrackSelection.externalSubtitle(subtitleOffers, languages: subtitleLanguages) else { return }
        wantsExternalSubtitle = false
        add(offer)
    }

    /// Heartbeat: keeps the style in step with the selected track and notices finished subtitle downloads.
    func followSubtitleTrack(_ state: PlayerEngineState) {
        if let url = loadingSubtitleURL, state.subtitleTracks.contains(where: { $0.externalFilename == url }) {
            loadingSubtitleURL = nil
        }
        guard state.subtitleID != styledForSubtitleID else { return }
        styledForSubtitleID = state.subtitleID
        let track = state.subtitleTracks.first { $0.id == state.subtitleID }
        engine?.applySubtitleStyle(drawnSubtitleStyle, styledTrack: track?.isStyledSubtitle ?? false)
    }

    // MARK: Viewer choices

    func selectAudio(_ track: PlayerTrack) {
        engine?.selectAudio(track.id)
        manualAudio = PlayerTrackKey(track)
        let language = PlayerTrackSelection.audioLanguage(track)
        if !language.isEmpty { remember { $0.audioLang = language } }
    }

    /// Selects an embedded or already loaded subtitle track; nil turns subtitles off.
    func selectSubtitle(_ track: PlayerTrack?) {
        wantsExternalSubtitle = false
        loadingSubtitleURL = nil
        guard let track else {
            engine?.selectSubtitle(nil)
            manualSubtitle = .off
            remember { $0.subtitlesOff = true }
            return
        }
        activate(track)
        if track.isExternal, let offer = subtitleOffers.first(where: { $0.url == track.externalFilename }) {
            manualSubtitle = .external(offer)
        } else {
            manualSubtitle = .embedded(PlayerTrackKey(track))
        }
        let language = PlayerLanguage.normalize(track.lang)
        remember {
            $0.subtitlesOff = false
            if !language.isEmpty, language != "und" { $0.subtitleLang = language }
        }
    }

    /// Downloads and shows a subtitle from an addon or provider.
    func selectSubtitle(offer: SubtitleOffer) {
        wantsExternalSubtitle = false
        manualSubtitle = .external(offer)
        // Before the file is open mpv cannot take a subtitle; the choice is applied as soon as it loads.
        if fileLoaded { add(offer) }
        let language = PlayerLanguage.normalize(offer.lang)
        remember {
            $0.subtitlesOff = false
            if !language.isEmpty { $0.subtitleLang = language }
        }
    }

    /// Shows a second subtitle track with the first one; nil turns it off. A reload clears it, and
    /// `followSecondSubtitle` then puts the viewer's choice back.
    func selectSecondarySubtitle(_ track: PlayerTrack?) {
        engine?.selectSecondarySubtitle(track?.id)
        secondSubtitleSettled = true
        pendingSecondSubtitleURL = nil
        secondSubtitleChoice = track.map { $0.isExternal ? .language(PlayerLanguage.normalize($0.lang)) : .embedded(PlayerTrackKey($0)) } ?? .off
    }

    /// The offer whose subtitle is on screen now, if any.
    var activeSubtitleOfferURL: String? {
        guard let id = state.subtitleID else { return nil }
        return state.subtitleTracks.first { $0.id == id && $0.isExternal }?.externalFilename
    }

    func adjustSubtitleDelay(by seconds: Double) {
        subtitleDelay = abs(subtitleDelay + seconds) < 0.001 ? 0 : ((subtitleDelay + seconds) * 1000).rounded() / 1000
        engine?.setSubtitleDelay(subtitleDelay)
    }

    /// Finds the subtitle delay by listening to the film.
    func toggleSoundSync() {
        if soundSync.isOn { return soundSync.stop() }
        guard state.subtitleID != nil else { return show(notice: "Turn subtitles on first.") }
        let track = state.audioTracks.first { $0.id == state.audioID } ?? state.audioTracks.first(where: \.isSelected), delay = subtitleDelay
        var source = MadeSound.Source(url: request.audioURL ?? movedURL ?? request.url, headers: request.headers)
        if request.audioURL == nil { source.track = track?.ffIndex }
        source.language = track?.lang
        soundSync.start(source, language: track?.lang, sample: { [weak self] in
            // A delay changed by hand meanwhile makes the measured lines worthless.
            guard let self, self.engine != nil, abs(self.subtitleDelay - delay) < 0.001 else { return nil }
            return (self.state.subtitleText, self.state.position)
        }, done: { [weak self] shift, message in
            if let shift { self?.adjustSubtitleDelay(by: (shift * 100).rounded() / 100) }
            self?.show(notice: message)
        })
    }

    func resetSubtitleDelay() {
        subtitleDelay = 0
        engine?.setSubtitleDelay(0)
    }

    func updateSubtitleStyle(_ change: (inout PlayerSubtitleStyle) -> Void) {
        change(&subtitleStyle)
        AppSettings.shared[.playerSubtitleStyle] = subtitleStyle
        let track = state.subtitleTracks.first { $0.id == state.subtitleID }
        engine?.applySubtitleStyle(drawnSubtitleStyle, styledTrack: track?.isStyledSubtitle ?? false)
        applySecondSubtitlePlacement()
    }

    /// The style as drawn now: lifted while the controls cover the bottom of the picture.
    var drawnSubtitleStyle: PlayerSubtitleStyle {
        guard controlsCoverSubtitles, AppSettings.shared[.playerSubtitlesAboveControls] else { return subtitleStyle }
        var lifted = subtitleStyle
        lifted.marginY = max(lifted.marginY, 27)
        return lifted
    }

    func setControlsUp(_ up: Bool) {
        guard controlsCoverSubtitles != up else { return }
        controlsCoverSubtitles = up
        guard AppSettings.shared[.playerSubtitlesAboveControls], let engine else { return }
        let track = state.subtitleTracks.first { $0.id == state.subtitleID }
        engine.applySubtitleStyle(drawnSubtitleStyle, styledTrack: track?.isStyledSubtitle ?? false)
        applySecondSubtitlePlacement()
    }

    /// One step up or down Harbor's subtitle size ladder.
    func stepSubtitleSize(_ direction: Int) {
        let sizes = PlayerSettingsOptions.subtitleSizes
        let current = sizes.enumerated().min { abs($0.element - subtitleStyle.fontSize) < abs($1.element - subtitleStyle.fontSize) }?.offset ?? 3
        let next = min(sizes.count - 1, max(0, current + direction))
        updateSubtitleStyle { $0.fontSize = sizes[next] }
    }

    // MARK: Picture, speed

    func setSpeed(_ value: Double) {
        speed = value
        // While Play/Pause is held the boost owns the engine's speed; the new value applies on release.
        if boostSpeed == nil { engine?.setSpeed(value) }
    }

    /// One small step between the ready-made speeds.
    func nudgeSpeed(_ direction: Int) {
        setSpeed(min(3, max(0.25, ((speed + Double(direction) * 0.05) * 100).rounded() / 100)))
    }

    /// Hold-to-speed: plays at the `playerHoldSpeed` setting until `endSpeedBoost()`. False when there is
    /// nothing to speed up (the setting is off, live TV, paused, still loading).
    func beginSpeedBoost() -> Bool {
        let hold = AppSettings.shared[.playerHoldSpeed]
        guard hold > 0, !isLive, phase == .playing, let engine, !state.paused, !state.eofReached else { return false }
        boostSpeed = hold
        engine.setSpeed(hold)
        return true
    }

    func endSpeedBoost() {
        guard boostSpeed != nil else { return }
        boostSpeed = nil
        engine?.setSpeed(speed)
    }

    // MARK: A/B loop

    var abLoopLabel: String {
        switch (abLoopA, abLoopB) {
        case (let a?, let b?): return "\(PlayerTimeFormat.clock(a)) – \(PlayerTimeFormat.clock(b))"
        case (let a?, nil): return "From \(PlayerTimeFormat.clock(a)), end not set"
        default: return "Off"
        }
    }

    /// Marks the current position as the start of the repeated stretch.
    func setLoopStart() {
        guard isSeekable else { return }
        let position = state.position
        abLoopA = position
        // An end at or before the new start would not be a loop.
        if let end = abLoopB, end <= position + 0.5 { abLoopB = nil }
        engine?.setABLoop(a: abLoopA, b: abLoopB)
        show(notice: abLoopB == nil ? "Loop start set. Now set the end." : "Looping \(abLoopLabel)")
    }

    /// Marks the current position as the end; playback then repeats from the start point.
    func setLoopEnd() {
        guard isSeekable else { return }
        guard let start = abLoopA else {
            show(notice: "Set the loop start first.")
            return
        }
        let position = state.position
        guard position > start + 0.5 else {
            show(notice: "Move forward to set the loop end.")
            return
        }
        abLoopB = position
        engine?.setABLoop(a: abLoopA, b: abLoopB)
        show(notice: "Looping \(abLoopLabel)")
    }

    func clearLoop() {
        guard abLoopA != nil || abLoopB != nil else { return }
        abLoopA = nil
        abLoopB = nil
        engine?.setABLoop(a: nil, b: nil)
        show(notice: "Loop cleared")
    }

    func setAspect(_ mode: PlayerAspectMode) {
        aspect = mode
        AppSettings.shared[.playerAspectMode] = mode
        engine?.setAspect(mode)
    }

    func setDeinterlace(_ on: Bool) {
        deinterlace = on
        engine?.setDeinterlace(on)
    }

    /// libmpv reads its HDR output mode once at start, so changing it reopens the stream at the same position.
    func setHDRMode(_ mode: PlayerHDRMode) {
        guard mode != hdrMode else { return }
        hdrMode = mode
        AppSettings.shared[.playerHDRMode] = mode
        restartEngine()
    }

    // MARK: Transport

    func togglePause() {
        guard let engine else { return }
        if state.eofReached, !isLive {
            engine.seek(to: 0, exact: false)
            engine.setPaused(false)
            return
        }
        engine.setPaused(!state.paused)
    }

    func setPaused(_ paused: Bool) { engine?.setPaused(paused) }

    func seek(to seconds: Double) {
        guard isSeekable else { return }
        let target = min(max(0, seconds), max(0, state.duration - 1))
        engine?.seek(to: target, exact: true)
    }

    func seek(by seconds: Double) {
        guard isSeekable else { return }
        seek(to: state.position + seconds)
    }
}
