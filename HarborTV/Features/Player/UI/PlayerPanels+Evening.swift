import SwiftUI

// MARK: - Sleep

extension PlayerSleepOption {
    func label(isEpisode: Bool) -> String {
        switch self {
        case .off: return "Off"
        case .minutes(let minutes) where minutes >= 60 && minutes % 60 == 0: return minutes == 60 ? "1 hour" : "\(minutes / 60) hours"
        case .minutes(let minutes): return "\(minutes) minutes"
        case .endOfItem: return isEpisode ? "End of this episode" : "End of this video"
        case .endOfNextItem: return "End of the next episode"
        }
    }
}

struct PlayerSleepPanel: View {
    let session: PlayerSession
    let scope: Namespace.ID

    private var options: [PlayerSleepOption] {
        var list: [PlayerSleepOption] = [.off]
        if !session.isLive { list.append(.endOfItem) }
        if session.request.episode != nil { list.append(.endOfNextItem) }
        return list + PlayerSleepOption.minuteChoices.map { .minutes($0) }
    }

    var body: some View {
        let custom = AppSettings.shared[.playerSleepCustomMinutes]
        ForEach(options, id: \.self) { row($0, title: $0.label(isEpisode: session.request.episode != nil)) }
        PlayerPanelHeader(title: "Your own time")
        PlayerStepperRow(title: "Minutes", value: PlayerSleepOption.minutes(custom).label(isEpisode: false),
                         onMinus: { stepCustom(-5) }, onPlus: { stepCustom(5) })
        if !PlayerSleepOption.minuteChoices.contains(custom) {
            row(.minutes(custom), title: "Start \(custom) minutes")
        } else {
            PlayerPanelNote(text: "Pick another number to start your own timer. This one is in the list above.")
        }
        PlayerPanelNote(text: "Playback pauses when the time is up. The player stays open.")
    }

    /// Every row sits in a timeline so the running one can count down without changing identity (and losing focus).
    private func row(_ option: PlayerSleepOption, title: String) -> some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            let current = session.sleepOption == option
            PlayerPanelRow(title: title, value: current ? remaining(option, at: context.date) : nil,
                           checked: current, preferred: current, scope: scope) {
                session.setSleep(option)
            }
        }
    }

    private func stepCustom(_ minutes: Int) {
        let range = PlayerSleepOption.customMinutes
        AppSettings.shared[.playerSleepCustomMinutes] = min(range.upperBound, max(range.lowerBound, AppSettings.shared[.playerSleepCustomMinutes] + minutes))
    }

    private func remaining(_ option: PlayerSleepOption, at date: Date) -> String? {
        switch option {
        case .off: return nil
        case .minutes: return session.sleepRemainingLabel(at: date)
        case .endOfItem: return "Pauses at the end"
        case .endOfNextItem: return "One more"
        }
    }
}

// MARK: - Sound

/// Volume, sound corrections and timing, under the audio tracks.
struct PlayerSoundRows: View {
    let session: PlayerSession
    let scope: Namespace.ID

    var body: some View {
        let state = session.state
        PlayerPanelHeader(title: "Volume")
        PlayerStepperRow(title: "Volume of this video", value: session.muted ? "Muted" : String(format: "%.0f%%", state.volume),
                         onReset: abs(state.volume - 100) < 0.5 ? nil : { session.resetVolume() },
                         onMinus: { session.stepVolume(-1) }, onPlus: { session.stepVolume(1) })
        PlayerPanelRow(symbol: session.muted ? "speaker.slash" : "speaker.wave.2", title: "Mute", isOn: session.muted, scope: scope) {
            session.setMuted(!session.muted)
        }
        PlayerPanelHeader(title: "Sound")
        ForEach(PlayerSoundProfile.allCases) { profile in
            PlayerPanelRow(title: profile.label, detail: profile.detail, checked: session.soundProfile == profile, scope: scope) {
                session.setSoundProfile(profile)
            }
        }
        if AppSettings.shared[.playerAudioPassthrough] {
            PlayerPanelNote(text: "Dolby passthrough is on. Dolby sound goes to your receiver untouched, so volume and sound changes only work for other formats.")
        }
        PlayerPanelHeader(title: "Timing")
        PlayerStepperRow(title: "Sound delay", value: PlayerTimeFormat.signedSeconds(session.audioDelay),
                         onReset: session.audioDelay == 0 ? nil : { session.resetAudioDelay() },
                         onMinus: { session.stepAudioDelay(-1) }, onPlus: { session.stepAudioDelay(1) })
    }
}

// MARK: - Picture

extension PlayerSession {
    /// "Smart", "Adjusted" or both, for the row that leads to the panel.
    var pictureSummary: String {
        let parts = [anime4KStrength == .none ? nil : "Anime4K", smartPicture == .off ? nil : "Smart", picture.isNeutral ? nil : "Adjusted"].compactMap { $0 }
        return parts.isEmpty ? "Original" : parts.joined(separator: ", ")
    }
}

struct PlayerPicturePanel: View {
    let session: PlayerSession
    let scope: Namespace.ID

    var body: some View {
        let picture = session.picture
        PlayerPanelHeader(title: "Looks")
        ForEach(PlayerPictureLook.all) { look in
            let current = look.picture == picture
            PlayerPanelRow(title: look.name, detail: look.detail, checked: current,
                           preferred: current || (look.id == "original" && !PlayerPictureLook.all.contains { $0.picture == picture }), scope: scope) {
                session.setPicture(look.picture)
            }
        }
        PlayerPanelHeader(title: "Adjust")
        ForEach(PlayerPictureDial.allCases) { dial in
            let value = picture[keyPath: dial.keyPath]
            PlayerStepperRow(title: dial.title, value: dial.label(value),
                             onReset: value == 0 ? nil : { reset(dial) },
                             onMinus: { session.stepPicture(dial, -1) }, onPlus: { session.stepPicture(dial, 1) })
        }
        PlayerPanelHeader(title: "Smart picture")
        ForEach(PlayerSmartPicture.allCases) { level in
            PlayerPanelRow(title: level.label, detail: level.detail, checked: session.smartPicture == level, scope: scope) {
                session.setSmartPicture(level)
            }
        }
        if let note = smartNote { PlayerPanelNote(text: note) }
        PlayerPanelHeader(title: "Anime4K upscaling")
        ForEach(PlayerAnime4K.allCases) { mode in
            PlayerPanelRow(title: mode.label, detail: mode.detail, checked: session.anime4K == mode, scope: scope) {
                session.setAnime4K(mode)
            }
        }
        if let note = anime4KNote { PlayerPanelNote(text: note) }
    }

    private var anime4KNote: String? {
        guard session.anime4K != .off else { return nil }
        if let rest = session.anime4KRest { return rest }
        switch session.anime4KStrength {
        case .full: return "It turns itself down when a video starts to stutter."
        case .light: return "Turned down for this video, because it dropped frames. Choose it again to give it another try."
        case .none: return "Off for this video, because it dropped frames. Choose it again to give it another try."
        }
    }

    private func reset(_ dial: PlayerPictureDial) {
        var next = session.picture
        next[keyPath: dial.keyPath] = 0
        session.setPicture(next)
    }

    private var smartNote: String? {
        guard session.smartPicture != .off else { return "Pier looks at the size and kind of each video and sets sharpness, scaling and smoothing for it." }
        if let rest = session.smartPictureRest { return rest }
        let level = session.smartPictureLevel
        if level != session.smartPicture { return "Turned down to \(level.label) for this video, because it dropped frames. Choose it again to give it another try." }
        if let video = session.state.video, PlayerPictureTier(width: video.width, height: video.height) == .uhd {
            return "This video is 4K already, so there is little left to improve."
        }
        return "It turns itself down when a video starts to stutter."
    }
}
