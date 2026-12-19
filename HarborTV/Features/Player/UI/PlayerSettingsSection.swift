import SwiftUI

/// The player's settings as plain focusable rows, for the Settings room to embed in a scroll view.
struct PlayerSettingsSection: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let settings = AppSettings.shared
        VStack(alignment: .leading, spacing: Studio.on ? 44 : 12) {
            section("Playback") {
                ToggleRow(symbol: "arrow.uturn.forward", title: "Resume where you left off", isOn: settings.binding(.playerResume))
                ToggleRow(symbol: "forward.end", title: "Play the next episode automatically", isOn: settings.binding(.playerAutoplayNext))
                PickerRow(symbol: "rectangle.stack", title: "Up Next card", detail: "How long before the end the next episode is offered",
                          options: PlayerSettingsOptions.nextEpisodeLeads, selection: settings.binding(.playerNextEpisodeLead)) { value in
                    value < 0 ? "Automatic" : (value == 0 ? "Off" : "\(value) s before the end")
                }
                PickerRow(symbol: "person.fill.questionmark", title: "Ask if you are still watching",
                          detail: "After this many episodes in a row without touching the remote",
                          options: PlayerSettingsOptions.stillWatchingCounts, selection: settings.binding(.playerStillWatchingAfter)) { $0 == 0 ? "Never" : "\($0) episodes" }
                PickerRow(symbol: "goforward.10", title: "Seek step", detail: "Seconds a left or right press skips",
                          options: PlayerSettingsOptions.seekSteps, selection: settings.binding(.playerSeekStep)) { "\($0) s" }
                PickerRow(symbol: "gobackward", title: "Seek step back", detail: "If a left press should skip a different distance",
                          options: [0] + PlayerSettingsOptions.seekSteps, selection: settings.binding(.playerSeekBackStep)) { $0 == 0 ? "Same" : "\($0) s" }
                ToggleRow(symbol: "photo.on.rectangle", title: "Seek previews",
                          detail: "Shows a thumbnail of the picture while you scrub. Opens a second, small connection to the stream.",
                          isOn: settings.binding(.playerSeekPreviews))
                PickerRow(symbol: "gauge.with.dots.needle.67percent", title: "Default speed",
                          options: PlayerSettingsOptions.speeds, selection: settings.binding(.playerDefaultSpeed)) { $0 == 1 ? "Normal" : String(format: "%g×", $0) }
                PickerRow(symbol: "forward", title: "Hold Play/Pause to speed up", detail: "Plays faster for as long as the button is held",
                          options: PlayerSettingsOptions.holdSpeeds, selection: settings.binding(.playerHoldSpeed)) { $0 <= 0 ? "Off" : String(format: "%g×", $0) }
                PickerRow(symbol: "checkmark.circle", title: "Mark as watched at",
                          options: PlayerSettingsOptions.watchedThresholds, selection: settings.binding(.playerWatchedThreshold)) { "\($0)%" }
                PickerRow(symbol: "checkmark.circle", title: "Mark anime as watched at", detail: "Anime episodes end with long credits and previews",
                          options: PlayerSettingsOptions.watchedThresholds, selection: settings.binding(.playerAnimeWatchedThreshold)) { "\($0)%" }
                ToggleRow(symbol: "clock", title: "Show the clock in the player", isOn: settings.binding(.playerShowClock))
            }

            section("Streams") {
                ToggleRow(symbol: "arrow.triangle.branch", title: "Try the next stream when one fails",
                          detail: "A stream that cannot be opened is replaced by the next best one", isOn: settings.binding(.playerAutoNextStream))
                PickerRow(symbol: "hourglass", title: "Give up on a slow stream after", detail: "How long a stream may take to start before the next one is tried",
                          options: PlayerSettingsOptions.stallWaits, selection: settings.binding(.playerStallWait)) { $0 == 0 ? "Only when it fails" : "\($0) s" }
                PickerRow(symbol: "arrow.left.arrow.right", title: "Switch when a stream gets stuck after",
                          detail: "When the video you are watching stops loading, another source takes over at the same spot",
                          options: PlayerSettingsOptions.stallSwitchWaits, selection: settings.binding(.playerStallSwitchWait)) { $0 == 0 ? "Never" : "\($0) s" }
                PickerRow(symbol: "internaldrive", title: "Buffer size", detail: "How much video is kept in memory ahead of the playhead",
                          options: PlayerBufferSize.allCases, selection: settings.binding(.playerBufferSize)) { $0.label }
            }

            section("Skipping", footer: SponsorBlock.credit) {
                ToggleRow(symbol: "forward.end.alt", title: "Show the Skip button", detail: "During intros, recaps and credits", isOn: settings.binding(.playerShowSkipButton))
                if settings[.playerShowSkipButton] {
                    PickerRow(symbol: "timer", title: "Skip button stays for",
                              options: PlayerSettingsOptions.skipButtonTimes, selection: settings.binding(.playerSkipButtonSeconds)) { "\($0) s" }
                }
                ToggleRow(symbol: "forward.frame", title: "Skip intros automatically", isOn: settings.binding(.playerAutoSkipIntro))
                ToggleRow(symbol: "forward.frame", title: "Skip recaps automatically", isOn: settings.binding(.playerAutoSkipRecap))
                ToggleRow(symbol: "forward.frame", title: "Skip credits automatically", isOn: settings.binding(.playerAutoSkipCredits))
                ToggleRow(symbol: "forward.frame.fill", title: "Skip sponsors in YouTube videos", detail: SponsorBlock.settingDetail, isOn: settings.binding(.playerSponsorBlock))
            }

            section("Subtitles") {
                ToggleRow(symbol: "captions.bubble", title: "Subtitles off by default", isOn: settings.binding(.playerSubtitlesOffByDefault))
                ToggleRow(symbol: "text.bubble", title: "Forced subtitles only when I understand the audio",
                          detail: "When the audio is in one of your subtitle languages, show just the foreign-language lines",
                          isOn: settings.binding(.playerForcedSubsWhenNativeAudio))
                ToggleRow(symbol: "ear", title: "Prefer subtitles for the deaf and hard of hearing", isOn: settings.binding(.playerPreferSDH))
                ToggleRow(symbol: "ear.badge.checkmark", title: "Hide sound descriptions", detail: "Removes [door slams] and speaker names from SDH subtitles",
                          isOn: style(\.hideSDH))
                PickerRow(symbol: "textformat.size", title: "Subtitle size",
                          options: PlayerSettingsOptions.subtitleSizes, selection: style(\.fontSize)) { String(format: "%.0f%%", $0 / 32 * 100) }
                PickerRow(symbol: "paintbrush", title: "Subtitle style", options: ["custom"] + PlayerSubtitlePreset.all.map(\.id), selection: preset) { id in
                    PlayerSubtitlePreset.all.first { $0.id == id }?.name ?? "Custom"
                }
                PickerRow(symbol: "paintpalette", title: "Subtitle colour",
                          options: PlayerSettingsOptions.subtitleColors.map { $0.hex }, selection: style(\.fontColor)) { hex in
                    PlayerSettingsOptions.subtitleColors.first { $0.hex.caseInsensitiveCompare(hex) == .orderedSame }?.name ?? "Custom"
                }
                ToggleRow(symbol: "bold", title: "Bold subtitles", isOn: style(\.bold))
                PickerRow(symbol: "square.dashed", title: "Subtitle outline", detail: "Thickness of the edge around each letter",
                          options: PlayerSettingsOptions.subtitleBorderSizes, selection: style(\.borderSize)) { $0 <= 0 ? "None" : String(format: "%g", $0) }
                PickerRow(symbol: "arrow.up.and.down", title: "Subtitle position", detail: "How far above the bottom edge subtitles sit",
                          options: PlayerSettingsOptions.subtitleMargins, selection: style(\.marginY)) { String(format: "%g%% from the bottom", $0) }
                ToggleRow(symbol: "arrow.up.to.line", title: "Move subtitles above the controls", detail: "Lifts them while the player's controls are on screen",
                          isOn: settings.binding(.playerSubtitlesAboveControls))
                PickerRow(symbol: "wand.and.stars", title: "Styled (ASS) subtitles",
                          options: PlayerSubtitleStyle.ASSOverride.allCases, selection: style(\.assOverride)) { $0.label }
                PickerRow(symbol: "slider.horizontal.below.rectangle", title: "Subtitle delay step", detail: "How far one press moves the subtitles in the player",
                          options: PlayerSettingsOptions.subtitleDelaySteps, selection: settings.binding(.playerSubtitleDelayStep)) { String(format: "%g s", $0) }
                PickerRow(symbol: "text.line.first.and.arrowtriangle.forward", title: "Second subtitle", detail: "Shows another language along with the first one",
                          options: [""] + SettingsLocaleData.languages.map(\.id), selection: settings.binding(.playerSecondSubtitleLanguage)) { code in
                    code.isEmpty ? "Off" : PlayerLanguage.name(code)
                }
                PickerRow(symbol: "rectangle.topthird.inset.filled", title: "Second subtitle sits",
                          options: PlayerSecondSubtitlePlacement.allCases, selection: settings.binding(.playerSecondSubtitlePlacement)) { $0.label }
            }

            section("Video") {
                ToggleRow(symbol: "cpu", title: "Hardware decoding", detail: "Turn off only if a video shows artefacts", isOn: settings.binding(.playerHardwareDecoding))
                PickerRow(symbol: "sun.max", title: "HDR", detail: PlayerDisplay.supportsHDR ? "This display supports HDR" : "This display is showing SDR",
                          options: PlayerHDRMode.allCases, selection: settings.binding(.playerHDRMode)) { $0.label }
                PickerRow(symbol: "circle.lefthalf.filled", title: "HDR on a normal screen", detail: "How bright highlights are fitted into SDR. Applies from the next video.",
                          options: PlayerToneMapping.allCases, selection: settings.binding(.playerToneMapping)) { $0.label }
                ToggleRow(symbol: "tv", title: "Match frame rate and dynamic range",
                          detail: "Needs Match Content turned on in the Apple TV's Video and Audio settings", isOn: settings.binding(.playerMatchDisplay))
                PickerRow(symbol: "aspectratio", title: "Default picture fit", detail: "How video fills the screen when playback starts",
                          options: PlayerAspectMode.allCases, selection: settings.binding(.playerAspectMode)) { $0.label }
                PickerRow(symbol: "sparkles.tv", title: "Scaling quality", detail: "Performance helps older Apple TVs with 4K video",
                          options: PlayerVideoQuality.allCases, selection: settings.binding(.playerVideoQuality)) { $0.label }
                PickerRow(symbol: "wand.and.stars.inverse", title: "Smart picture", detail: "Sharper, smoother video. It rests for live TV and turns itself down if a video stutters.",
                          options: PlayerSmartPicture.allCases, selection: settings.binding(.playerSmartPicture)) { $0.label }
                PickerRow(symbol: "wand.and.rays", title: "Anime4K upscaling", detail: "Cleans up and enlarges anime while it plays. It turns itself down if a video stutters.",
                          options: PlayerAnime4K.allCases, selection: settings.binding(.playerAnime4K)) { $0.label }
                if settings[.playerAnime4K] != .off {
                    ToggleRow(symbol: "film", title: "Anime4K for anime only", detail: "Other videos play without it, unless you choose it in the player",
                              isOn: settings.binding(.playerAnime4KAnimeOnly))
                }
                PickerRow(symbol: "slider.horizontal.3", title: "Picture look", detail: "Fine tune it in the player, under Video",
                          options: ["custom"] + PlayerPictureLook.all.map(\.id), selection: look) { id in
                    PlayerPictureLook.all.first { $0.id == id }?.name ?? "Custom"
                }
            }

            section("Audio") {
                PickerRow(symbol: "waveform", title: "Sound", options: PlayerSoundProfile.allCases, selection: settings.binding(.playerSoundProfile)) { $0.label }
                ToggleRow(symbol: "hifispeaker.2", title: "Dolby passthrough",
                          detail: "Send Dolby Digital to the receiver undecoded when the output accepts it", isOn: settings.binding(.playerAudioPassthrough))
                ToggleRow(symbol: "speaker.wave.2", title: "Downmix to stereo", detail: "For TVs and headphones without surround sound",
                          isOn: settings.binding(.playerStereoDownmix))
            }
        }
    }

    /// A titled card of rows in Studio; a title and its rows, one after the other, in the classic look.
    @ViewBuilder
    private func section<Rows: View>(_ title: String, footer: String? = nil, @ViewBuilder rows: @escaping () -> Rows) -> some View {
        if Studio.on {
            StudioGroup(title, footer: footer, rows: rows)
        } else {
            Text(title).font(.harborRowTitle).foregroundStyle(theme.ink).padding(.top, 26).padding(.bottom, 4)
            rows()
            if let footer {
                Text(footer).font(.harborCaption).foregroundStyle(theme.inkSubtle).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 28)
            }
        }
    }

    private func style<Value>(_ keyPath: WritableKeyPath<PlayerSubtitleStyle, Value>) -> Binding<Value> {
        Binding(
            get: { AppSettings.shared[.playerSubtitleStyle][keyPath: keyPath] },
            set: { value in
                var style = AppSettings.shared[.playerSubtitleStyle]
                style[keyPath: keyPath] = value
                AppSettings.shared[.playerSubtitleStyle] = style
            })
    }

    private var look: Binding<String> {
        Binding(
            get: { PlayerPictureLook.all.first { $0.picture == AppSettings.shared[.playerPicture] }?.id ?? "custom" },
            set: { id in
                if let look = PlayerPictureLook.all.first(where: { $0.id == id }) { AppSettings.shared[.playerPicture] = look.picture }
            })
    }

    /// The preset matching the saved style, or "custom".
    private var preset: Binding<String> {
        Binding(
            get: {
                let style = AppSettings.shared[.playerSubtitleStyle]
                return PlayerSubtitlePreset.all.first { preset in
                    var probe = style
                    preset.apply(&probe)
                    return probe == style
                }?.id ?? "custom"
            },
            set: { id in
                guard let preset = PlayerSubtitlePreset.all.first(where: { $0.id == id }) else { return }
                var style = AppSettings.shared[.playerSubtitleStyle]
                preset.apply(&style)
                AppSettings.shared[.playerSubtitleStyle] = style
            })
    }
}
