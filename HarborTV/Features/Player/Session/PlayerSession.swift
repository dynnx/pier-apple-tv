import Foundation
import Observation
import UIKit

/// Why playback cannot continue, as shown on the error screen.
struct PlayerFailure: Equatable {
    var title: String
    var detail: String?
    /// True when other streams may exist for this title, so "Try another stream" is worth offering.
    var canTryAnotherStream: Bool
    /// The video in YouTube's own app, when that is where this came from.
    var youtubeID: String? = nil
}

/// The card offering the next episode near the end.
struct PlayerUpNext: Equatable {
    var request: PlaybackRequest
    /// Seconds until it plays by itself; nil when autoplay is off or was cancelled.
    var secondsLeft: Int?
    /// Many episodes went by without a touch of the remote: the card asks and waits.
    var asksStillWatching = false
}

enum PlayerSleepOption: Hashable {
    case off
    case minutes(Int)
    /// Stop when this episode or film ends instead of playing the next one.
    case endOfItem
    /// Play one more episode, then stop.
    case endOfNextItem

    static let minuteChoices = [15, 30, 45, 60, 90, 120, 180, 240, 360]
    static let customMinutes = 5...1440
}

/// One playback: owns the engine for a `PlaybackRequest` and everything that happens around it
/// (resume, track defaults, skip segments, progress, recovery, Up Next, stream switching).
@Observable
@MainActor
final class PlayerSession {
    enum Phase: Equatable { case opening, playing, failed(PlayerFailure) }

    let request: PlaybackRequest
    var engine: (any PlayerEngine)?
    var phase: Phase = .opening
    /// True while a failed or stalled stream is being reopened.
    var isReconnecting = false
    var skipSegments: [SkipSegment] = []
    var activeSkip: SkipSegment?
    /// While true the skip button is highlighted and Select skips.
    var skipPromptArmed = false
    var upNext: PlayerUpNext?
    var nextRequest: PlaybackRequest?
    var alternatives: [StreamChoice] = []
    var alternativesLoading = false
    var subtitleOffers: [SubtitleOffer] = []
    var subtitleOffersLoading = false
    /// URL of the external subtitle being downloaded.
    var loadingSubtitleURL: String?
    var liveChannels: [PlayerLiveChannel] = []
    /// Id of the stream, episode or channel being resolved after the viewer picked it.
    var busyChoiceID: String?
    /// A short message shown for a few seconds ("Skipped intro").
    var notice: String?
    var subtitleStyle: PlayerSubtitleStyle
    var subtitleDelay = 0.0
    let soundSync = SubtitleSoundSync()
    var aspect: PlayerAspectMode
    var deinterlace = false
    var hdrMode: PlayerHDRMode
    /// True when HDR is passed through to the display for this engine.
    var hdrOutputActive = false
    var speed: Double
    var sleepOption: PlayerSleepOption = .off
    var sleepDeadline: Date?
    var showStats = false
    var muted = false
    var audioDelay = 0.0
    var soundProfile: PlayerSoundProfile
    /// Picture dials and smart picture (PlayerSession+Picture.swift).
    var picture: PlayerPicture
    var smartPicture: PlayerSmartPicture
    /// The Anime4K mode picked while this video plays; nil follows the settings.
    var anime4KPicked: PlayerAnime4K?
    @ObservationIgnored var appliedPicture: PlayerPictureOrders?
    @ObservationIgnored var pictureGuard = PlayerPictureGuard()
    /// Episodes that started by themselves since the viewer last touched the remote.
    var autoAdvances = 0
    // Switching away from a source that stopped sending (PlayerSession+Stall.swift)
    @ObservationIgnored var stallSwitching = false
    @ObservationIgnored var stallGaveUp = false
    /// Start and end of the repeated stretch, in seconds. mpv loops once both are set.
    var abLoopA: Double?
    var abLoopB: Double?
    /// The temporary speed while Play/Pause is held; nil otherwise.
    var boostSpeed: Double?

    /// Channel up (+1) or down (-1) for live playback. When nil the session asks `PlayerLiveHooks`.
    @ObservationIgnored var onChannelStep: ((Int) -> Void)?
    @ObservationIgnored var onClose: () -> Void = { PlayerPresenter.shared.dismiss() }
    @ObservationIgnored var onReplace: (PlaybackRequest) -> Void = { PlayerPresenter.shared.replace(with: $0) }

    @ObservationIgnored let placeholderState = PlayerEngineState()
    /// Scrub-bar thumbnails (PlayerSeekPreview.swift).
    @ObservationIgnored let seekPreviews = PlayerSeekPreviewModel()
    @ObservationIgnored var didStart = false
    @ObservationIgnored var stopped = false
    @ObservationIgnored var hasStarted = false
    @ObservationIgnored var everPlayed = false
    @ObservationIgnored var announcedStart = false
    @ObservationIgnored var generation = 0
    @ObservationIgnored var openedAt = Date()
    @ObservationIgnored var startedAt: Date?
    @ObservationIgnored var pendingStart: Double?
    @ObservationIgnored var lastGoodPosition = 0.0
    @ObservationIgnored var lastReport = Date.distantPast
    @ObservationIgnored var lastPaused = false
    @ObservationIgnored var bufferingSince: Date?
    @ObservationIgnored var endHandled = false
    @ObservationIgnored var retriedSameURL = false
    @ObservationIgnored var midRetries = 0
    @ObservationIgnored var liveRetries = 0
    @ObservationIgnored var failingOver = false
    @ObservationIgnored var resumeAfterBackground = false
    /// Where a torrent plays from after the app slept, when that is not `request.url` any more.
    @ObservationIgnored var movedURL: URL?
    @ObservationIgnored var matchedDisplayFor: String?
    @ObservationIgnored var tickTask: Task<Void, Never>?
    @ObservationIgnored var retryTask: Task<Void, Never>?
    @ObservationIgnored var noticeTask: Task<Void, Never>?
    @ObservationIgnored var nextTask: Task<Void, Never>?
    @ObservationIgnored var alternativesTask: Task<[StreamChoice], Never>?
    @ObservationIgnored var observers: [NSObjectProtocol] = []
    // Track state (PlayerSession+Tracks.swift)
    @ObservationIgnored var manualAudio: PlayerTrackKey?
    @ObservationIgnored var manualSubtitle: PlayerSubtitleChoice?
    /// The second subtitle (PlayerSession+SecondSubtitle.swift); nil follows the setting.
    @ObservationIgnored var secondSubtitleChoice: PlayerSecondSubtitle?
    @ObservationIgnored var secondSubtitleSettled = false
    @ObservationIgnored var pendingSecondSubtitleURL: String?
    @ObservationIgnored var controlsCoverSubtitles = false
    @ObservationIgnored var wantsExternalSubtitle = false
    @ObservationIgnored var fileLoaded = false
    @ObservationIgnored var styledForSubtitleID: Int?
    // Skip and Up Next state (PlayerSession+UpNext.swift)
    @ObservationIgnored var skipSegmentsRequested = false
    @ObservationIgnored var autoSkipped: Set<SkipSegment> = []
    @ObservationIgnored var skipArmedUntil = Date.distantPast
    @ObservationIgnored var upNextCancelled = false

    /// Stream failover survives the move from one request to the next, so a run of dead streams stops after five.
    private static var failover: (key: String, attempts: Int, tried: Set<String>)?

    init(request: PlaybackRequest) {
        self.request = request
        let settings = AppSettings.shared
        subtitleStyle = settings[.playerSubtitleStyle]
        aspect = settings[.playerAspectMode]
        hdrMode = settings[.playerHDRMode]
        speed = request.kind == .video ? settings[.playerDefaultSpeed] : 1
        soundProfile = settings[.playerSoundProfile]
        picture = settings[.playerPicture]
        smartPicture = settings[.playerSmartPicture]
        takeCarry()
    }

    var state: PlayerEngineState { engine?.state ?? placeholderState }
    var isLive: Bool { request.kind == .live }
    var reportsProgress: Bool { request.kind == .video }
    var isSeekable: Bool { !isLive && state.duration > 0 }
    var hasEpisodes: Bool { request.kind == .video && request.episode != nil && request.episodes.count > 1 }

    // MARK: Lifecycle

    func start() {
        guard !didStart else { return }
        didStart = true
        TogetherPlayerLink.attach(self)
        TorrentEngine.shared.playerOpened(request)
        PlaybackMonitor.shared.attach(self)
        startEngine(at: nil, resolveResume: true)
        loadSubtitleOffers()
        observeAppLifecycle()
        updateScreenAwake()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                self.tick()
                self.updateScreenAwake()
            }
        }
    }

    func startEngine(at position: Double?, resolveResume: Bool) {
        guard let engine = PlayerEngineFactory.make() else {
            phase = .failed(PlayerFailure(title: "The player is unavailable", detail: "This build does not include the playback engine.", canTryAnotherStream: false))
            return
        }
        let settings = AppSettings.shared
        hdrOutputActive = hdrMode == .auto && PlayerDisplay.supportsHDR
        var config = PlayerEngineConfig()
        config.hardwareDecoding = settings[.playerHardwareDecoding]
        config.hdrOutput = hdrOutputActive
        config.audioPassthrough = settings[.playerAudioPassthrough]
        config.stereoDownmix = settings[.playerStereoDownmix]
        config.quality = settings[.playerVideoQuality]
        config.buffer = settings[.playerBufferSize]
        config.toneMapping = settings[.playerToneMapping]
        engine.onEvent = { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        self.engine = engine
        engine.start(config)
        engine.applySubtitleStyle(drawnSubtitleStyle, styledTrack: false)
        engine.setAspect(aspect)
        if deinterlace { engine.setDeinterlace(true) }
        if speed != 1 { engine.setSpeed(speed) }
        applySecondSubtitlePlacement()
        applySound()
        appliedPicture = nil
        refreshPicture()
        if subtitleDelay != 0 { engine.setSubtitleDelay(subtitleDelay) }
        if abLoopA != nil || abLoopB != nil { engine.setABLoop(a: abLoopA, b: abLoopB) }

        generation += 1
        let generation = generation
        phase = .opening
        openedAt = Date()
        Task { [weak self, request] in
            var start = position
            if resolveResume {
                start = request.startAt
                if start == nil, request.kind == .video, settings[.playerResume] {
                    start = await PlayerHooks.resumePosition(request)
                }
            }
            guard let self, self.generation == generation, !self.stopped else { return }
            self.open(at: start)
        }
    }

    /// Loads the request into the current engine, from `position` when given.
    func open(at position: Double?) {
        guard let engine, !stopped else { return }
        phase = .opening
        hasStarted = false
        fileLoaded = false
        secondSubtitleSettled = false
        pendingSecondSubtitleURL = nil
        stallGaveUp = false
        endHandled = false
        bufferingSince = nil
        openedAt = Date()
        // A few seconds in is not worth resuming (use-resume-autosave.ts MIN_POSITION_SEC).
        pendingStart = position.flatMap { $0 >= 5 ? $0 : nil }
        var options = PlayerLoadOptions(url: movedURL ?? request.url, headers: request.headers, startAt: pendingStart, isLive: isLive)
        options.highBitrate = PlayerSession.isHighBitrate(request)
        options.audioURL = request.audioURL
        options.parts = request.parts
        PlayerRecordingHooks.willOpen(self)
        engine.load(options)
    }

    /// 4K and remux sources start with a bigger cache (startup-profile.ts).
    private static func isHighBitrate(_ request: PlaybackRequest) -> Bool {
        let text = [request.sourceLabel, request.title].compactMap { $0 }.joined(separator: " ")
        return text.range(of: #"(^|[^a-z0-9])(2160p?|4320p?|4k|8k|uhd|remux)([^a-z0-9]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    enum StopReason { case closing, replacing }

    /// Reports the final position and frees the engine. Safe to call more than once.
    func stop(_ reason: StopReason = .closing) {
        guard !stopped else { return }
        report()
        stopped = true
        saveCarry(reason)
        if announcedStart {
            PlayerHooks.playbackStopped(request, state.position, state.duration)
        }
        tickTask?.cancel()
        ScreenAwake.hold(ObjectIdentifier(self), while: false)
        retryTask?.cancel()
        nextTask?.cancel()
        noticeTask?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        PlayerRecordingHooks.closed(self)
        seekPreviews.discard()
        engine?.shutdown()
        engine = nil
        TorrentEngine.shared.playerClosed(request)
        PlayerPiP.shared.sessionStopped(self)
        PlaybackMonitor.shared.sessionStopped(self, replacing: reason == .replacing)
        soundSync.stop()
        // Another request is about to play: leaving the display mode alone avoids a second HDMI resync.
        if reason == .closing, matchedDisplayFor != nil { PlayerDisplay.reset() }
    }

    func close() {
        stop(.closing)
        onClose()
    }

    func replace(with next: PlaybackRequest) {
        stop(.replacing)
        onReplace(next)
    }

    /// Tears the engine down and starts a fresh one at the current position (for options libmpv only reads at start).
    func restartEngine() {
        let position = isLive ? nil : (lastGoodPosition > 0 ? lastGoodPosition : pendingStart)
        engine?.shutdown()
        engine = nil
        matchedDisplayFor = nil
        startEngine(at: position, resolveResume: false)
    }

    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let engine = self.engine else { return }
                // The picture-in-picture window keeps playing over the Home Screen and other apps.
                if PlayerPiP.shared.carriesInBackground(self) { return }
                self.resumeAfterBackground = !engine.state.paused
                engine.setPaused(true)
                self.report()
                engine.setVideoSuspended(true)
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let engine = self.engine else { return }
                if PlayerPiP.shared.consumeBackgroundPass(self) { return }
                engine.setVideoSuspended(false)
                if self.isLive {
                    // A paused live stream is stale; rejoin at the live edge.
                    if case .failed = self.phase { return }
                    self.open(at: nil)
                } else if TorrentEngine.shared.serves(self.request) {
                    self.wakeTorrent(resume: self.resumeAfterBackground)
                } else if self.resumeAfterBackground {
                    engine.setPaused(false)
                }
            }
        })
    }

    private func wakeTorrent(resume: Bool) {
        Task { [weak self] in
            guard let request = self?.request else { return }
            let address = await TorrentEngine.shared.addressAfterSleep(request)
            guard let self, !self.stopped else { return }
            if let address {
                self.movedURL = address
                if case .failed = self.phase { return }
                self.open(at: self.lastGoodPosition > 0 ? self.lastGoodPosition : self.pendingStart)
            }
            self.engine?.setPaused(!resume)
        }
    }

    // MARK: Engine events

    private func handle(_ event: PlayerEngineEvent) {
        guard !stopped else { return }
        switch event {
        case .fileLoaded:
            fileLoaded = true
            applyInitialTracks()
        case .playbackRestart:
            if !hasStarted {
                hasStarted = true
                everPlayed = true
                isReconnecting = false
                startedAt = Date()
                phase = .playing
                PlayerSession.failover = nil
                if !isLive { engine?.applySteadyBuffer() }
                if !announcedStart {
                    announcedStart = true
                    PlayerHooks.playbackStarted(request)
                }
            } else {
                // A seek settled.
                report()
            }
        case .ended(let reason, let message):
            switch reason {
            case .error: recover(message)
            case .eof:
                if isLive { recover(nil) } else { handleEnd() }
            default: break
            }
        case .subtitleAddFailed(let url):
            if loadingSubtitleURL == url { loadingSubtitleURL = nil }
            show(notice: "That subtitle could not be loaded.")
        case .engineFailed(let message):
            phase = .failed(PlayerFailure(title: "The player could not start", detail: message, canTryAnotherStream: false))
        }
    }

    // MARK: Heartbeat

    /// Loading and buffering count as watching; a paused video and the error screen may go to the screen saver.
    private func updateScreenAwake() {
        guard !stopped else { return }
        let watching = switch phase {
        case .opening: true
        case .playing: !state.paused
        case .failed: false
        }
        ScreenAwake.hold(ObjectIdentifier(self), while: watching)
    }

    private func tick() {
        guard !stopped, let engine else { return }
        let state = engine.state
        let now = Date()
        if let deadline = sleepDeadline, now >= deadline {
            // The sleep timer pauses and leaves the player open, so the position is still there in the morning.
            setSleep(.off)
            if !state.paused {
                engine.setPaused(true)
                show(notice: "Sleep timer: paused")
            }
        }
        switch phase {
        case .failed:
            return
        case .opening:
            let waited = now.timeIntervalSince(openedAt)
            // A torrent first has to find people who share it.
            let isTorrent = TorrentEngine.shared.serves(request)
            let stallWait = isTorrent ? 0 : AppSettings.shared[.playerStallWait]
            if waited >= (isTorrent ? 90 : 45) {
                // Nothing after 45 s is a dead source, not a slow one (NEVER_STARTED_CEILING_MS).
                if isLive || everPlayed { recover("The stream did not start.") } else { startupTimedOut() }
            } else if !isLive, !everPlayed, !failingOver, stallWait > 0, waited >= Double(min(120, max(5, stallWait))),
                      AppSettings.shared[.playerAutoNextStream] {
                failOver(message: "The stream did not start in time.", manual: false)
            }
        case .playing:
            if state.position > 0 { lastGoodPosition = state.position }
            if let startedAt {
                let stable = now.timeIntervalSince(startedAt)
                if stable >= 10 { liveRetries = 0 }
                if stable >= 60 { midRetries = 0 }
            }
            if state.pausedForCache, !state.paused {
                if let since = bufferingSince {
                    // A live channel that froze comes back by opening it again, not by waiting.
                    if now.timeIntervalSince(since) >= (isLive ? 12 : TorrentEngine.shared.serves(request) ? 120 : 45) {
                        bufferingSince = nil
                        recover("The stream stopped sending data.")
                        return
                    }
                    switchAfterStallIfNeeded(since: since, now: now)
                } else {
                    bufferingSince = now
                }
            } else {
                bufferingSince = nil
                stallGaveUp = false
            }
            if !isLive {
                if state.eofReached, !endHandled {
                    handleEnd()
                    return
                }
                if !state.eofReached { endHandled = false }
            }
            if state.paused != lastPaused {
                lastPaused = state.paused
                if state.paused { report() }
            } else if !state.paused, now.timeIntervalSince(lastReport) >= 4 {
                report()
            }
            followSubtitleTrack(state)
            followSecondSubtitle(state)
            followPicture(state, now: now)
            matchDisplay(state)
            if request.kind == .video {
                loadSkipSegmentsIfNeeded(state)
                updateSkip(state, now: now)
                resolveNextIfNeeded(state)
                updateUpNext(state)
            }
        }
    }

    private func matchDisplay(_ state: PlayerEngineState) {
        guard AppSettings.shared[.playerMatchDisplay], let video = state.video, state.fps > 10,
              let startedAt, Date().timeIntervalSince(startedAt) >= 1.5 else { return }
        let key = "\(video.width)x\(video.height)-\(video.gamma)"
        guard key != matchedDisplayFor else { return }
        matchedDisplayFor = key
        PlayerDisplay.match(video: video, fps: state.fps, hdrOutput: hdrOutputActive)
    }

    // MARK: Progress

    /// Tells the library where playback is. `finished` once the watched threshold is passed.
    func report(forceFinished: Bool = false) {
        guard reportsProgress, everPlayed, !stopped else { return }
        let duration = state.duration
        let position = max(state.position, forceFinished ? duration : 0)
        guard duration > 0, position >= 5 else { return }
        let finished = forceFinished || position / duration >= PlayerSettingsOptions.watchedRatio(for: request)
        PlayerHooks.reportProgress(request, position, duration, finished)
        lastReport = Date()
    }

    // MARK: Recovery

    /// Harbor's retry policy: live streams reconnect, a stream that never started is retried once and then
    /// replaced by the next one, and a stream that dies mid-way is reopened where it stopped.
    func recover(_ message: String?) {
        guard !stopped, !failingOver else { return }
        if case .failed = phase { return }
        if isLive {
            let limit = everPlayed ? 2 : 1
            guard liveRetries < limit else {
                fail(title: "This channel is not responding", detail: message, canTryAnother: false)
                return
            }
            liveRetries += 1
            reopen(after: liveRetries > 1 ? 4 : 1, at: nil)
        } else if everPlayed, request.kind == .trailer, request.youtubeID != nil {
            // YouTube stopped giving the file. Asking again gets the same answer.
            fail(title: "YouTube only gives the first part", detail: "The rest plays in YouTube's own app.", canTryAnother: false)
        } else if everPlayed {
            guard midRetries < 2 else {
                fail(title: "Playback stopped", detail: message, canTryAnother: true)
                return
            }
            midRetries += 1
            reopen(after: 1.5, at: lastGoodPosition)
        } else if !retriedSameURL {
            retriedSameURL = true
            reopen(after: 1.5, at: pendingStart)
        } else if AppSettings.shared[.playerAutoNextStream] {
            failOver(message: message, manual: false)
        } else {
            fail(title: "This stream could not be played", detail: message, canTryAnother: true)
        }
    }

    private func startupTimedOut() {
        let message = "The stream did not start."
        if AppSettings.shared[.playerAutoNextStream], !failingOver {
            failOver(message: message, manual: false)
        } else if !failingOver {
            fail(title: "This stream could not be played", detail: message, canTryAnother: true)
        }
    }

    private func reopen(after delay: Double, at position: Double?) {
        isReconnecting = true
        phase = .opening
        openedAt = Date().addingTimeInterval(delay)
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, !self.stopped else { return }
            self.open(at: position)
        }
    }

    func fail(title: String, detail: String?, canTryAnother: Bool) {
        isReconnecting = false
        failingOver = false
        retryTask?.cancel()
        engine?.setPaused(true)
        let offer = canTryAnother && request.kind == .video && request.item != nil
        let video = request.youtubeSource
        let reason = video == nil || everPlayed ? PlayerSession.readable(detail) : "This link didn't work. The video plays in YouTube's own app."
        phase = .failed(PlayerFailure(title: title, detail: reason, canTryAnotherStream: offer, youtubeID: video))
    }

    /// The first line of mpv's error text, which is the part a viewer can act on.
    private static func readable(_ detail: String?) -> String? {
        guard let detail else { return nil }
        let lines = detail.split(separator: "\n").map(String.init)
        if let http = lines.first(where: { $0.contains("HTTP error") }) { return http }
        return lines.last ?? detail
    }

    /// Error screen: try the same stream again from where it stopped.
    func retry() {
        retriedSameURL = false
        midRetries = 0
        liveRetries = 0
        isReconnecting = true
        if engine == nil {
            startEngine(at: lastGoodPosition > 0 ? lastGoodPosition : pendingStart, resolveResume: false)
        } else {
            open(at: isLive ? nil : (lastGoodPosition > 0 ? lastGoodPosition : pendingStart))
        }
    }

    /// Error screen: move to the next stream that has not been tried.
    func tryAnotherStream() {
        failOver(message: nil, manual: true)
    }

    private func failOver(message: String?, manual: Bool) {
        guard !failingOver, !stopped else { return }
        failingOver = true
        isReconnecting = true
        phase = .opening
        openedAt = Date()
        Task { [weak self] in
            guard let self else { return }
            let key = self.request.streamID ?? self.request.url.absoluteString
            var record = PlayerSession.failover.flatMap { $0.key == key ? $0 : nil } ?? (key: key, attempts: 0, tried: [])
            let choices = await self.loadAlternatives()
            if let current = choices.first(where: \.isCurrent) { record.tried.insert(current.id) }
            // MAX_AUTORETRY_ATTEMPTS: a run of dead streams ends after five.
            while !self.stopped, manual || record.attempts < 5,
                  let choice = choices.first(where: { !$0.isCurrent && !record.tried.contains($0.id) }) {
                record.attempts += 1
                record.tried.insert(choice.id)
                PlayerSession.failover = record
                self.show(notice: "Trying \(choice.title)")
                if var next = try? await choice.resolve() {
                    guard !self.stopped else { return }
                    next.startAt = self.lastGoodPosition >= 5 ? self.lastGoodPosition : (self.pendingStart ?? self.request.startAt)
                    self.replace(with: next)
                    return
                }
            }
            guard !self.stopped else { return }
            self.failingOver = false
            self.fail(title: choices.count > 1 ? "None of the streams could be played" : "This stream could not be played",
                      detail: message, canTryAnother: false)
        }
    }

    // MARK: End of file

    private func handleEnd() {
        guard !endHandled, !stopped else { return }
        endHandled = true
        let duration = state.duration
        let position = max(state.position, lastGoodPosition)
        // An end well short of the runtime is a truncated stream, not the credits (playback-end.ts).
        if duration > 0, position / duration < 0.85 {
            endHandled = false
            recover("The stream ended early.")
            return
        }
        report(forceFinished: true)
        if sleepOption == .endOfItem {
            // Sleep at the end: stay on the last frame, paused, with nothing queued behind it.
            setSleep(.off)
            upNext = nil
            upNextCancelled = true
            engine?.setPaused(true)
            show(notice: "Sleep timer: paused")
            return
        }
        guard request.kind == .video, request.episode != nil else {
            close()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if self.nextTask == nil { self.resolveNext() }
            await self.nextTask?.value
            guard !self.stopped else { return }
            guard let next = self.nextRequest else {
                self.close()
                return
            }
            if self.upNextCancelled {
                // The viewer dismissed the card: the episode ends here.
                self.close()
            } else if AppSettings.shared[.playerAutoplayNext], !self.asksStillWatching {
                self.advanceAutomatically(to: next)
            } else {
                self.upNext = PlayerUpNext(request: next, secondsLeft: nil,
                                           asksStillWatching: AppSettings.shared[.playerAutoplayNext] && self.asksStillWatching)
            }
        }
    }

    // MARK: Streams, episodes, channels

    @discardableResult
    func loadAlternatives() async -> [StreamChoice] {
        if let alternativesTask { return await alternativesTask.value }
        alternativesLoading = true
        let task = Task { [request] in await PlayerHooks.alternativeStreams(request) }
        alternativesTask = task
        let choices = await task.value
        alternatives = choices
        alternativesLoading = false
        return choices
    }

    func switchStream(_ choice: StreamChoice) {
        guard busyChoiceID == nil, !choice.isCurrent else { return }
        busyChoiceID = choice.id
        Task { [weak self] in
            let resolved = try? await (choice.resolveByHand ?? choice.resolve)()
            guard let self, !self.stopped else { return }
            self.busyChoiceID = nil
            guard var next = resolved else {
                self.show(notice: "That stream could not be opened.")
                return
            }
            if !self.isLive { next.startAt = self.lastGoodPosition >= 5 ? self.lastGoodPosition : self.request.startAt }
            self.replace(with: next)
        }
    }

    func playEpisode(_ episode: Episode) {
        guard busyChoiceID == nil, episode.id != request.episode?.id else { return }
        busyChoiceID = episode.id
        Task { [weak self, request] in
            let next = await PlayerHooks.requestForEpisode(request, episode)
            guard let self, !self.stopped else { return }
            self.busyChoiceID = nil
            if let next { self.replace(with: next) } else { self.show(notice: "No stream was found for that episode.") }
        }
    }

    /// Live: the next (+1) or previous (-1) channel.
    func stepChannel(_ delta: Int) {
        guard isLive else { return }
        if let onChannelStep {
            onChannelStep(delta)
            return
        }
        guard busyChoiceID == nil else { return }
        busyChoiceID = "channel-step"
        Task { [weak self, request] in
            let next = await (delta > 0 ? PlayerLiveHooks.nextChannel : PlayerLiveHooks.previousChannel)(request)
            guard let self, !self.stopped else { return }
            self.busyChoiceID = nil
            if let next { self.replace(with: next) }
        }
    }

    func loadLiveChannels() {
        guard isLive, liveChannels.isEmpty else { return }
        Task { [weak self, request] in
            let channels = await PlayerLiveHooks.channelList(request)
            self?.liveChannels = channels
        }
    }

    func playChannel(_ channel: PlayerLiveChannel) {
        guard busyChoiceID == nil, !channel.isCurrent else { return }
        busyChoiceID = channel.id
        Task { [weak self] in
            let next = try? await channel.resolve()
            guard let self, !self.stopped else { return }
            self.busyChoiceID = nil
            if let next { self.replace(with: next) } else { self.show(notice: "That channel could not be opened.") }
        }
    }

    // MARK: Notices and sleep

    func show(notice text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func setSleep(_ option: PlayerSleepOption) {
        sleepOption = option
        if case .minutes(let minutes) = option {
            sleepDeadline = Date().addingTimeInterval(Double(minutes) * 60)
        } else {
            sleepDeadline = nil
        }
    }

    /// "23 min left" for a running timer, "<1 min left" in its last minute.
    func sleepRemainingLabel(at date: Date) -> String? {
        guard let deadline = sleepDeadline else { return nil }
        let seconds = deadline.timeIntervalSince(date)
        return seconds < 60 ? "<1 min left" : "\(Int((seconds / 60).rounded(.up))) min left"
    }
}

// MARK: - Seams for other features

/// A channel in the live player's channel list.
struct PlayerLiveChannel: Identifiable {
    var id: String
    var name: String
    var number: Int?
    var logo: URL?
    /// The programme on air, when a guide is available.
    var nowPlaying: String?
    var isCurrent = false
    var resolve: () async throws -> PlaybackRequest
}

/// Live TV's seams: the IPTV feature installs these so the player can zap without knowing about playlists.
enum PlayerLiveHooks {
    static var nextChannel: (PlaybackRequest) async -> PlaybackRequest? = { _ in nil }
    static var previousChannel: (PlaybackRequest) async -> PlaybackRequest? = { _ in nil }
    static var channelList: (PlaybackRequest) async -> [PlayerLiveChannel] = { _ in [] }
}

/// Library lookups the player needs beyond `PlayerHooks`.
enum PlayerLibraryHooks {
    /// Whether an episode of the show being played is already watched (ticks in the episode list).
    static var isEpisodeWatched: (PlaybackRequest, Episode) -> Bool = { _, _ in false }
}
