import Foundation
import Observation

extension SettingKey where Value == Bool {
    /// Play torrents on this Apple TV when no debrid service or streaming server has them. Not synced.
    static let torrentEngine = SettingKey("streams.torrentEngine", default: true)
    /// Someone read that others in a torrent see their internet address, and chose to play. Not synced.
    static let torrentNoticeShown = SettingKey("streams.torrentNoticeShown", default: false, scope: .global)
}

extension SettingKey where Value == Int {
    /// Storage for what is being watched, in MB. Freed when the player closes. Not synced.
    static let torrentCacheMB = SettingKey("streams.torrentCacheMB", default: 1024, scope: .global)
}

/// Plays torrents on this Apple TV with torrent-kit: the player gets an address on this device, and the pieces it
/// reads are fetched first. A torrent stays open while a player or a prepared request holds it. Then its files are
/// deleted, because an app's storage on an Apple TV is small.
@MainActor
@Observable
final class TorrentEngine {
    static let shared = TorrentEngine()

    nonisolated static let notice = "Other people in a torrent can see your internet address."
    static let cacheChoices = [512, 1024, 2048]

    struct Served: Sendable {
        var url: URL
        var filename: String?
        var filesize: Int64?
        /// Hand it to `hold` with the request that plays this.
        var ticket: UUID
    }

    struct Activity: Equatable, Sendable {
        var people = 0
        /// Bytes per second.
        var speed: Int64 = 0

        var line: String {
            guard people > 0 else { return "Looking for people who share it…" }
            let count = people == 1 ? "1 person" : "\(people) people"
            return speed > 0 ? "\(count), \(StreamFormat.bytes(speed))/s" : "Connected to \(count)"
        }
    }

    private struct Hold { var hash: String; var file: Int }

    /// The torrent being opened for the picker.
    private(set) var opening: String?
    private(set) var activity: [String: Activity] = [:]

    /// Requests and the file behind each.
    @ObservationIgnored private var held: [UUID: Hold] = [:]
    @ObservationIgnored private var playing: Set<UUID> = []
    @ObservationIgnored private var loaded: Set<String> = []
    /// Tells a second try of the same torrent from the one that was cancelled for it.
    @ObservationIgnored private var openingID: UUID?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?

    private init() {}

    /// People and speed, for the picker and the loading screen.
    var openingLine: String? { opening.map { (activity[$0] ?? Activity()).line } }
    func line(for request: PlaybackRequest) -> String? { held[request.id].map { (activity[$0.hash] ?? Activity()).line } }
    func serves(_ request: PlaybackRequest) -> Bool { held[request.id] != nil }

    // MARK: Opening

    func open(hash: String, offer: StreamOffer, hint: StreamEpisodeHint?, seriesRequest: Bool) async throws -> Served {
        #if DEBUG
        print("[Torrent] this Apple TV opens \(hash)")
        #endif
        dropUnplayed()
        let attempt = UUID()
        openingID = attempt
        opening = hash
        loaded.insert(hash)
        watch()
        do {
            // A torrent that is being closed right now would take the engine down with it.
            await closing?.value
            var options = TorrentKit.Options()
            options.maxCacheBytes = Int64(AppSettings.shared[.torrentCacheMB]) << 20
            try await TorrentKit.shared.start(options)
            let torrent = try await TorrentKit.shared.add("magnet:?xt=urn:btih:\(hash)", trackers: StreamResolver.trackers(from: offer.sources),
                                                          fileIdx: offer.fileIdx, filename: offer.behaviorHints?.filename?.nilIfEmpty)
            let index: Int
            switch Self.pick(torrent.files, offer: offer, hint: hint, seriesRequest: seriesRequest) {
            case .success(let found): index = found
            case .failure(.noVideoFile): throw StreamResolveError.torrent(reason: "This torrent has no video file")
            case .failure: throw StreamResolveError.episodeNotFound
            }
            let url = index == torrent.fileIdx ? torrent.streamURL : try await TorrentKit.shared.streamURL(for: torrent.infoHash, fileIdx: index)
            try Task.checkCancellation()
            let file = torrent.files.first { $0.idx == index }
            let ticket = UUID()
            held[ticket] = Hold(hash: hash, file: index)
            if openingID == attempt { opening = nil }
            return Served(url: url, filename: file?.name.split(separator: "/").last.map(String.init), filesize: file?.length, ticket: ticket)
        } catch {
            if openingID == attempt { opening = nil }
            closeUnheld()
            if let failure = error as? TorrentKit.Failure { throw StreamResolveError.torrent(reason: Self.words(for: failure)) }
            throw error
        }
    }

    /// The file that plays, chosen as for debrid services, so a season pack opens the same episode everywhere.
    nonisolated static func pick(_ files: [TorrentKit.File], offer: StreamOffer, hint: StreamEpisodeHint?,
                                 seriesRequest: Bool) -> Result<Int, StreamFilePickFailure> {
        guard files.contains(where: { StreamFilePicker.isServerVideo($0.name) }) else { return .failure(.noVideoFile) }
        let entries = files.map { StreamFilePicker.Entry(id: nil, path: $0.name, size: $0.length) }
        // Their own number is not always the place in the list.
        let position = offer.fileIdx.flatMap { wanted in files.firstIndex { $0.idx == wanted } }
        return StreamFilePicker.pick(entries, fileIdx: position, hint: hint, fileName: offer.behaviorHints?.filename?.nilIfEmpty,
                                     seriesRequest: seriesRequest, isVideo: StreamFilePicker.isServerVideo).map { files[$0].idx }
    }

    nonisolated static func words(for failure: TorrentKit.Failure) -> String {
        switch failure.code {
        case .noPeers, .timedOut: return "Nobody is sharing this torrent right now. Pick one with more seeds."
        case .noSpace: return "There is not enough free storage on this Apple TV for this torrent."
        case .noVideo: return "This torrent has no video file"
        case .badLink, .badRequest: return "This torrent link is broken"
        default: return failure.message
        }
    }

    // MARK: Who uses it

    /// `request` plays what `ticket` opened.
    func hold(_ ticket: UUID, for request: UUID) {
        if let hold = held.removeValue(forKey: ticket) { held[request] = hold }
    }

    func playerOpened(_ request: PlaybackRequest) {
        guard serves(request) else { return }
        playing.insert(request.id)
        watch()
    }

    func playerClosed(_ request: PlaybackRequest) {
        playing.remove(request.id)
        if held.removeValue(forKey: request.id) != nil { closeUnheld() }
        releaseSoon()
    }

    /// The source list or the player closed. What was prepared goes, unless a player takes it meanwhile.
    func releaseSoon() {
        guard !held.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .seconds(15))
            if playing.isEmpty, opening == nil { dropUnplayed() }
        }
    }

    private func dropUnplayed() {
        held = held.filter { playing.contains($0.key) }
        closeUnheld()
    }

    private func closeUnheld() {
        var needed = Set(held.values.map(\.hash))
        if let opening { needed.insert(opening) }
        let done = loaded.subtracting(needed)
        guard !done.isEmpty else { return }
        loaded = needed
        done.forEach { activity[$0] = nil }
        let before = closing
        closing = Task {
            await before?.value
            for hash in done where !loaded.contains(hash) { try? await TorrentKit.shared.remove(hash, deleteFiles: true) }
            if loaded.isEmpty { await TorrentKit.shared.stop() }
        }
    }

    /// tvOS cuts the connections of an app that sleeps. The address to open again, or nil when the player can go on.
    func addressAfterSleep(_ request: PlaybackRequest) async -> URL? {
        guard let hold = held[request.id], let revived = try? await TorrentKit.shared.revive(),
              revived.restarted || revived.portChanged else { return nil }
        return try? await TorrentKit.shared.streamURL(for: hold.hash, fileIdx: hold.file)
    }

    /// Deletes what is left when the app was closed while a torrent played.
    nonisolated static func cleanUpAtLaunch() {
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: URL(filePath: TorrentKit.Options().cacheDir))
        }
    }

    private func watch() {
        guard watcher == nil else { return }
        watcher = Task {
            while opening != nil || !playing.isEmpty {
                for hash in loaded {
                    guard let stats = try? await TorrentKit.shared.stats(hash), loaded.contains(hash) else { continue }
                    let now = Activity(people: stats.peers, speed: stats.downloadSpeed)
                    if activity[hash] != now { activity[hash] = now }
                }
                try? await Task.sleep(for: .seconds(1))
            }
            watcher = nil
        }
    }
}

#if DEBUG
extension TorrentEngine {
    /// `HARBOR_TORRENT_CHECK=1` prints PASS or FAIL for what needs no network.
    static func selfCheck() {
        guard ProcessInfo.processInfo.environment["HARBOR_TORRENT_CHECK"] != nil else { return }
        func check(_ name: String, _ ok: Bool) { print("torrent check \(ok ? "PASS" : "FAIL"): \(name)") }
        let pack = [TorrentKit.File(idx: 4, name: "Show S01/Show.S01E01.mkv", length: 700_000_000),
                    TorrentKit.File(idx: 2, name: "Show S01/Show.S01E02.mkv", length: 600_000_000),
                    TorrentKit.File(idx: 9, name: "Show S01/readme.txt", length: 900)]
        let offer = StreamOffer(infoHash: String(repeating: "a", count: 40))
        func picked(_ files: [TorrentKit.File], _ episode: Int?) -> Int? {
            try? pick(files, offer: offer, hint: episode.map { StreamEpisodeHint(season: 1, episode: $0) }, seriesRequest: episode != nil).get()
        }
        check("season pack opens the episode", picked(pack, 2) == 2)
        let sample = TorrentKit.File(idx: 1, name: "Show S01/Sample/show.s01e01.sample.mkv", length: 60_000_000)
        check("a sample is never the episode", picked([sample] + pack, 1) == 4)
        check("a missing episode is refused", picked(pack, 7) == nil)
        check("a film takes the largest video", picked(pack, nil) == 4)
        check("no video is refused", picked([pack[2]], nil) == nil)
        check("people and speed", Activity(people: 0).line.hasPrefix("Looking") && Activity(people: 1).line == "Connected to 1 person"
            && Activity(people: 12, speed: 3_400_000).line.hasPrefix("12 people, "))
        var p = StreamPreferences()
        let torrent = { (seeders: Int?) in StreamPipeline.playability(offer, seeders: seeders, p).isPlayable }
        p.torrentEngine = true
        check("plays without debrid", torrent(nil) && torrent(5) && !p.canStreamTorrents)
        check("nobody shares it", !torrent(0))
        p.torrentNoticeShown = true
        check("starts by itself after the notice", p.canStreamTorrents)
        p.torrentsDisabled = true
        check("never play torrents wins", !torrent(5) && !p.canStreamTorrents)
        p.torrentsDisabled = false; p.torrentEngine = false
        check("off means off", !torrent(5))
        func ways(_ debrid: Bool, _ server: Bool, _ own: Bool, byHand: Bool) -> [StreamResolver.TorrentWay] {
            StreamResolver.ways(debrid: debrid, server: server, own: own, byHand: byHand)
        }
        check("debrid, then the server", ways(true, true, true, byHand: true) == [.debrid, .server])
        check("server before the own engine", ways(false, true, true, byHand: true) == [.server])
        check("own engine alone", ways(false, false, true, byHand: false) == [.own])
        check("debrid misses, picked by hand", ways(true, false, true, byHand: true) == [.debrid, .own])
        check("debrid misses, picked by the app", ways(true, false, true, byHand: false) == [.debrid])
        check("turned off", ways(false, false, false, byHand: true).isEmpty)
    }
}
#endif
