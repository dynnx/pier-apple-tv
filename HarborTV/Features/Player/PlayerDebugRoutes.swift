#if DEBUG
import SwiftUI

/// Development aids that open the player's and the stream picker's screens without a remote.
@MainActor
enum PlayerDebugRoutes {
    private static let environment = ProcessInfo.processInfo.environment
    static func value(_ name: String) -> String? { environment[name]?.nilIfEmpty }

    static func run() {
        // `HARBOR_TEST_SETTINGS=<section id>` opens that settings section.
        if let section = value("HARBOR_TEST_SETTINGS") {
            after(3) { Navigator.current?.push(.settings(section)) }
        }
        // `HARBOR_TEST_PICKER=<imdb id>|<title>|<year>` opens the stream picker (`|<season>:<episode>` after it for an
        // episode, `|auto` at the end as with Play on "Best"); with `HARBOR_TEST_HIDDEN=1` also
        // its list of hidden sources.
        if let picker = value("HARBOR_TEST_PICKER") {
            var parts = picker.components(separatedBy: "|")
            let auto = parts.last == "auto"
            if auto { parts.removeLast() }
            guard parts.count >= 3 else { return }
            let place = parts.count > 3 ? parts[3].split(separator: ":").compactMap { Int($0) } : []
            let item = MediaItem(id: parts[0], type: place.isEmpty ? .movie : .series, title: parts[1], year: Int(parts[2]), imdbID: parts[0].hasPrefix("tt") ? parts[0] : nil)
            let episodes = place.count == 2 ? (1...5).map { Episode(id: parts[0].hasPrefix("tt") ? "\(parts[0]):\(place[0]):\($0)" : "\(parts[0]):\($0)", title: "Episode \($0)", season: place[0], number: $0) } : []
            let episode = place.count == 2 ? episodes.first { $0.number == place[1] } : nil
            after(5) {
                if value("HARBOR_TEST_HIDDEN") == nil {
                    if auto { PlayIntent.requestAutoPlay(item, episode) }
                    Navigator.current?.push(.streams(item, episode: episode, episodes: episodes))
                    return
                }
                let model = StreamPickerModel(item: item, episode: nil, episodes: [], autoPlay: false)
                model.start()
                Navigator.current?.push(Route(id: "hidden") { StreamHiddenView(model: model) })
            }
        }
    }

    /// `HARBOR_PLAYER_DO=<seconds>:<what>=<value>,…`: one step after the other, each after its own wait.
    static func drive(_ controls: PlayerControls) async {
        let session = controls.session
        for step in (value("HARBOR_PLAYER_DO") ?? "").split(separator: ",") {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let wait = Double(parts[0]) else { return }
            guard (try? await Task.sleep(for: .seconds(wait))) != nil else { return }
            let pair = parts[1].split(separator: "=", maxSplits: 1).map(String.init)
            let what = pair[0], to = pair.count > 1 ? pair[1] : ""
            let number = Double(to) ?? 0
            switch what {
            case "panel": if let panel = PlayerPanelKind(rawValue: to) { controls.open(panel) }
            // The name of another Harbor, and the code it shows.
            case "cast":
                for _ in 0..<40 where !HarborCast.shared.peers.contains(where: { $0.name == to }) { try? await Task.sleep(for: .milliseconds(250)) }
                print("[Debug] harbors \(HarborCast.shared.peers.map(\.name))")
                if let peer = HarborCast.shared.peers.first(where: { $0.name == to }) { HarborCast.shared.pick(peer, session.castJob) }
            case "code":
                HarborCast.shared.submit(code: to)
                try? await Task.sleep(for: .seconds(2))
                print("[Debug] cast \(HarborCast.shared.stage) \(HarborCast.shared.problem ?? "")")
            case "back": controls.back()
            case "hide": controls.hide()
            case "look": if let look = PlayerPictureLook.all.first(where: { $0.id == to }) { session.setPicture(look.picture) }
            case "smart": session.setSmartPicture(PlayerSmartPicture(rawValue: to) ?? .off)
            case "anime4k": session.setAnime4K(PlayerAnime4K(rawValue: to) ?? .off)
            case "subtitle": session.selectSubtitle(session.state.subtitleTracks.first { $0.id == Int(number) })
            case "second": session.selectSecondarySubtitle(session.state.subtitleTracks.first { $0.id == Int(number) })
            case "placement": session.setSecondSubtitlePlacement(PlayerSecondSubtitlePlacement(rawValue: to) ?? .top)
            case "sound": session.setSoundProfile(PlayerSoundProfile(rawValue: to) ?? .flat)
            case "volume": session.stepVolume(Int(number))
            case "mute": session.setMuted(number > 0)
            case "speed": session.setSpeed(number)
            case "sleep": session.setSleep(number > 0 ? .minutes(Int(number)) : .endOfItem)
            case "pause": session.setPaused(number > 0)
            case "seek": session.seek(to: number)
            case "stats": session.showStats = number > 0
            default:
                guard let dial = PlayerPictureDial(rawValue: what) else { print("[Debug] unknown step \(what)"); continue }
                var picture = session.picture
                picture[keyPath: dial.keyPath] = number
                session.setPicture(picture)
            }
            print("[Debug] \(parts[1]) at \(session.state.position)")
        }
    }

    private static func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            work()
        }
    }
}
#endif
