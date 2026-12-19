import Foundation

/// One row of the user's addon priority list (upstream `streamPriority`).
struct StreamPriorityEntry: Codable, Hashable, Sendable {
    /// Manifest id, lower-cased, or "host:<host>" for an addon without one. See `StreamPriorityEntry.key(for:)`.
    var key: String
    var name: String

    static func key(for addon: InstalledAddon) -> String {
        let id = addon.manifest.id.trimmingCharacters(in: .whitespaces).lowercased()
        if !id.isEmpty { return id }
        let components = URLComponents(string: addon.transportUrl)
        let host = [components?.host, components?.port.map(String.init)].compactMap { $0 }.joined(separator: ":")
        return "host:\(host.isEmpty ? addon.transportUrl : host)"
    }
}

/// A saved stream filter (upstream `CustomStreamFilter`). Empty lists and nil limits match everything.
struct StreamCustomFilter: Codable, Hashable, Identifiable, Sendable {
    var id: String = UUID().uuidString.lowercased()
    var name: String
    var resolution: [StreamResolution] = []
    var source: [StreamSourceKind] = []
    var codec: [StreamVideoCodec] = []
    var audio: [StreamAudioCodec] = []
    var requireHDR = false
    var cachedOnly = false
    var minSeeders: Int?
    var maxSizeGB: Double?

    var isEmpty: Bool {
        resolution.isEmpty && source.isEmpty && codec.isEmpty && audio.isEmpty && !requireHDR && !cachedOnly
            && (minSeeders ?? 0) <= 0 && (maxSizeGB ?? 0) <= 0
    }

    func matches(_ facts: ParsedStreamFacts) -> Bool {
        if !resolution.isEmpty && !resolution.contains(facts.resolution) { return false }
        if !source.isEmpty && !source.contains(facts.source) { return false }
        if !codec.isEmpty && !codec.contains(facts.videoCodec) { return false }
        if !audio.isEmpty && !audio.contains(facts.audio.codec) && facts.audio.carrier.map(audio.contains) != true { return false }
        if requireHDR && facts.hdr == nil { return false }
        if cachedOnly && !facts.cached.values.contains(true) { return false }
        if let minSeeders, minSeeders > 0, (facts.seeders ?? -1) < minSeeders { return false }
        if let maxSizeGB, maxSizeGB > 0, let size = facts.size, Double(size) > maxSizeGB * 1_073_741_824 { return false }
        return true
    }

    /// "4K +1 / REMUX / HDR / Cached / <= 60 GB"
    var summary: String {
        if isEmpty { return "Any" }
        func multi(_ values: [String]) -> String? {
            guard let first = values.first else { return nil }
            return values.count == 1 ? first : "\(first) +\(values.count - 1)"
        }
        var parts = [multi(resolution.map(\.rawValue)), multi(source.map(\.rawValue)), multi(codec.map(\.rawValue)),
                     multi(audio.map(\.rawValue))].compactMap { $0 }
        if requireHDR { parts.append("HDR") }
        if cachedOnly { parts.append("Cached") }
        if let minSeeders, minSeeders > 0 { parts.append("\(minSeeders)+ seeds") }
        if let maxSizeGB, maxSizeGB > 0 { parts.append("<= \(maxSizeGB.formatted()) GB") }
        return parts.joined(separator: " / ")
    }
}

enum StreamFilterLevel: String, Codable, CaseIterable, Sendable {
    /// Title, year, season and episode must match.
    case strict
    /// Only fakes, stubs, trailers and placeholders are dropped.
    case balanced
    /// Show everything addons return.
    case off
}

enum StreamSortMode: String, Codable, CaseIterable, Sendable {
    /// Harbor's score decides.
    case harbor
    /// Addons in the user's order, each in the order it answered.
    case addon
}

enum StreamTransportMode: String, Codable, CaseIterable, Sendable {
    case both
    /// Direct links and debrid only.
    case addons
    /// Bare torrents only.
    case p2p
}

/// What happens to whole-season torrents when a single episode is asked for.
enum StreamSeasonPackMode: String, Codable, CaseIterable, Sendable {
    /// Listed and picked like any other stream.
    case allow
    /// Listed after single episodes, and Play picks a single episode when one is as ready to play.
    case preferEpisodes
    /// Left out of the list.
    case hide
}

extension SettingKey where Value == StreamSeasonPackMode {
    static let streamSeasonPacks = SettingKey("streams.seasonPacks", default: StreamSeasonPackMode.allow)
}

extension SettingKey where Value == String {
    /// Lowest resolution listed, as a `StreamResolution` raw value ("720p"); empty = no minimum.
    static let streamMinQuality = SettingKey("streams.minQuality", default: "")
    /// Highest resolution listed, as a `StreamResolution` raw value ("1080p"); empty = no limit.
    static let streamMaxQuality = SettingKey("streams.maxQuality", default: "")
    static let debridRealDebridKey = SettingKey("debrid.rdKey", default: "")
    static let debridTorBoxKey = SettingKey("debrid.tbKey", default: "")
    static let debridAllDebridKey = SettingKey("debrid.adKey", default: "")
    static let debridPremiumizeKey = SettingKey("debrid.pmKey", default: "")
    static let debridDebridLinkKey = SettingKey("debrid.dlKey", default: "")
    /// Base URL of a Stremio streaming server on the user's network ("http://192.168.1.10:11470"); empty = none.
    static let streamRemoteServerURL = SettingKey("streams.remoteServerUrl", default: "")
    /// Id of the `streamCustomFilters` entry in force; empty = none.
    static let streamActiveFilterID = SettingKey("streams.activeFilterId", default: "")
}

extension SettingKey where Value == StreamFilterLevel {
    static let streamFilterLevel = SettingKey("streams.filterLevel", default: StreamFilterLevel.strict)
}

extension SettingKey where Value == StreamSortMode {
    static let streamSort = SettingKey("streams.sort", default: StreamSortMode.addon)
}

extension SettingKey where Value == StreamTransportMode {
    static let streamMode = SettingKey("streams.mode", default: StreamTransportMode.both)
}

extension SettingKey where Value == Bool {
    /// Hide streams that name other languages only (streams naming none are kept).
    static let streamRequirePreferredLanguage = SettingKey("streams.requirePreferredLanguage", default: false)
    /// Never play or list bare torrents, even through a remote streaming server.
    static let streamTorrentsDisabled = SettingKey("streams.torrentsDisabled", default: false)
    /// Hide streams that do not start instantly (torrents no debrid service holds).
    static let streamCachedOnly = SettingKey("streams.cachedOnly", default: false)
    /// Leave out films recorded or copied in a cinema (CAM, telesync, telecine, screener).
    static let streamHideCinemaRecordings = SettingKey("streams.hideCinemaRecordings", default: true)
    /// HDR counts in a stream's favour when Harbor ranks by quality.
    static let streamPreferHDR = SettingKey("streams.preferHDR", default: true)
}

extension SettingKey where Value == Int {
    /// Ceiling for one addon's answer, 8…120 seconds.
    static let streamAddonTimeoutSec = SettingKey("streams.addonTimeoutSec", default: 30)
}

extension SettingKey where Value == Double {
    /// Connection speed budget; 0 = no limit. Streams whose bitrate exceeds it are scored down.
    static let streamBandwidthMbps = SettingKey("streams.bandwidthMbps", default: 0.0)
    /// Largest file listed, in GB; 0 = no limit.
    static let streamMaxSizeGB = SettingKey("streams.maxSizeGB", default: 0.0)
}

extension SettingKey where Value == [StreamPriorityEntry] {
    static let streamPriority = SettingKey("streams.priority", default: [StreamPriorityEntry]())
}

extension SettingKey where Value == [StreamCustomFilter] {
    static let streamCustomFilters = SettingKey("streams.customFilters", default: [StreamCustomFilter]())
}

extension DebridService {
    var keySetting: SettingKey<String> {
        switch self {
        case .realDebrid: return .debridRealDebridKey
        case .torBox: return .debridTorBoxKey
        case .allDebrid: return .debridAllDebridKey
        case .premiumize: return .debridPremiumizeKey
        case .debridLink: return .debridDebridLinkKey
        }
    }
}

/// The stream settings as they were when a request started, so one collection is ranked consistently.
struct StreamPreferences: Sendable {
    var filterLevel: StreamFilterLevel = .strict
    var sort: StreamSortMode = .addon
    var mode: StreamTransportMode = .both
    /// Language names ("English"), best first.
    var preferredLanguages: [String] = []
    var requirePreferredLanguage = false
    /// Streams sharper or rougher than these are hidden; nil = no bound.
    var minResolution: StreamResolution?
    var maxResolution: StreamResolution?
    /// Only streams that start instantly (direct links and debrid-cached torrents).
    var cachedOnly = false
    var hideCinemaRecordings = true
    var preferHDR = true
    /// Bytes; nil = no limit.
    var maxSize: Int64?
    var seasonPacks: StreamSeasonPackMode = .allow
    var priority: [StreamPriorityEntry] = []
    var addonTimeout: TimeInterval = 30
    var bandwidthMbps: Double?
    var activeFilter: StreamCustomFilter?
    /// Configured debrid keys, in upstream's order (RD, TorBox, AllDebrid, Premiumize, Debrid-Link).
    var debridKeys: [DebridService: String] = [:]
    var remoteServerURL: String?
    var torrentsDisabled = false
    /// "Play torrents on this Apple TV", and whether the address notice was agreed to.
    var torrentEngine = false
    var torrentNoticeShown = false

    var activeDebrids: [DebridService] { DebridService.allCases.filter { debridKeys[$0] != nil } }
    var debridClients: [DebridClient] { activeDebrids.compactMap { service in debridKeys[service].map { DebridClient(service: service, apiKey: $0) } } }
    /// A bare torrent can be played through the remote streaming server.
    var canStreamTorrents: Bool { !torrentsDisabled && (remoteServerURL != nil || (torrentEngine && torrentNoticeShown)) }
    /// A bare torrent can be played on this Apple TV, after the address notice.
    var canRunTorrents: Bool { torrentEngine && !torrentsDisabled }

    static func current(_ settings: AppSettings = .shared) -> StreamPreferences {
        var p = StreamPreferences()
        p.filterLevel = settings[.streamFilterLevel]
        p.sort = settings[.streamSort]
        p.mode = settings[.streamMode]
        var names: [String] = []
        for code in settings[.audioLanguages] {
            if let name = StreamParserLanguages.name(forCode: code), !names.contains(name) { names.append(name) }
        }
        p.preferredLanguages = names
        p.requirePreferredLanguage = settings[.streamRequirePreferredLanguage]
        p.minResolution = StreamResolution(rawValue: settings[.streamMinQuality])
        p.maxResolution = StreamResolution(rawValue: settings[.streamMaxQuality])
        // A ceiling below the floor would hide everything; the floor wins.
        if let low = p.minResolution, let high = p.maxResolution, low.rank > high.rank { p.maxResolution = nil }
        p.cachedOnly = settings[.streamCachedOnly]
        p.hideCinemaRecordings = settings[.streamHideCinemaRecordings]
        p.preferHDR = settings[.streamPreferHDR]
        let largest = settings[.streamMaxSizeGB]
        p.maxSize = largest > 0 ? Int64(largest * 1_073_741_824) : nil
        p.seasonPacks = settings[.streamSeasonPacks]
        p.priority = settings[.streamPriority]
        p.addonTimeout = TimeInterval(max(8, min(120, settings[.streamAddonTimeoutSec])))
        let bandwidth = settings[.streamBandwidthMbps]
        p.bandwidthMbps = bandwidth > 0 ? bandwidth : nil
        let activeID = settings[.streamActiveFilterID]
        if !activeID.isEmpty, let filter = settings[.streamCustomFilters].first(where: { $0.id == activeID }), !filter.isEmpty {
            p.activeFilter = filter
        }
        for service in DebridService.allCases {
            let key = settings[service.keySetting].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { p.debridKeys[service] = key }
        }
        #if DEBUG
        if let keys = DebridTransport.pretendKeys { p.debridKeys = keys }
        #endif
        var server = settings[.streamRemoteServerURL].trimmingCharacters(in: .whitespacesAndNewlines)
        while server.hasSuffix("/") { server.removeLast() }
        p.remoteServerURL = server.isEmpty ? nil : server
        p.torrentsDisabled = settings[.streamTorrentsDisabled]
        p.torrentEngine = settings[.torrentEngine]
        p.torrentNoticeShown = settings[.torrentNoticeShown]
        return p
    }
}
