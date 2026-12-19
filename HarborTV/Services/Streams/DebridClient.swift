import Foundation

struct DebridAccount: Hashable, Sendable {
    var service: DebridService
    var username: String?
    var email: String?
    var premium: Bool
    var premiumUntil: Date?

    var daysLeft: Int? {
        premiumUntil.map { max(0, Int(($0.timeIntervalSinceNow / 86_400).rounded(.down))) }
    }
}

/// A direct link a debrid service produced for one file of a torrent.
struct DebridLink: Sendable {
    var url: URL
    var filename: String?
    var filesize: Int64?
}

/// What to fetch from a torrent.
struct DebridFileRequest: Sendable {
    var hash: String
    /// The addon's index of the file inside the torrent.
    var fileIdx: Int?
    /// The addon's name for that file.
    var fileName: String?
    var hint: StreamEpisodeHint?
    /// The title is a series: only the hinted episode's file is acceptable.
    var seriesRequest = false

    var magnet: String { "magnet:?xt=urn:btih:\(hash)" }

    func pick(_ files: [StreamFilePicker.Entry]) throws -> Int {
        switch StreamFilePicker.pick(files, fileIdx: fileIdx, hint: hint, fileName: fileName, seriesRequest: seriesRequest) {
        case .success(let index): return index
        case .failure(let failure): throw DebridFailure(failure.rawValue)
        }
    }
}

/// A debrid call that did not produce a link. `code` is upstream's ("not-cached", "unauthorized", "episode-unconfirmed"…).
struct DebridFailure: LocalizedError, Hashable, Sendable {
    var code: String
    var status = 0

    init(_ code: String, status: Int = 0) {
        self.code = code
        self.status = status
    }

    /// The torrent is not on the service yet; another service or stream may still have it.
    var isNotCached: Bool { code == "not-cached" || code == "still-downloading" }
    var isAccountProblem: Bool { ["unauthorized", "not-premium", "traffic-limit"].contains(code) }

    var errorDescription: String? {
        switch code {
        case "unauthorized": return "The API key was rejected"
        case "not-premium": return "The account has no active premium subscription"
        case "rate-limited": return "Too many requests, try again in a moment"
        case "traffic-limit": return "The account's traffic limit is used up"
        case "upstream-unavailable": return "The service is temporarily unavailable"
        case "network-error": return "The service could not be reached"
        case "not-cached", "still-downloading": return "Not cached on the service yet"
        case "magnet-error", "error", "dead", "stalled": return "The service could not load this torrent"
        case "virus": return "The service flagged this torrent as unsafe"
        case "timeout": return "The service took too long to prepare the file"
        case "no-video-file": return "This torrent has no video file"
        case "episode-unconfirmed": return "This torrent does not clearly contain the episode"
        case "link-failure", "no-link": return "The service could not create a download link"
        case "stub-or-error-video": return "The service returned a placeholder instead of the video"
        default: return code.hasPrefix("TorBox: ") ? code : "Debrid error (\(code))"
        }
    }
}

struct DebridResponse: Sendable {
    var status: Int
    var json: JSONValue?
    var isOK: Bool { (200..<300).contains(status) }
    /// Text of an error field in the body, for the services that explain a refusal there.
    func errorText(_ keys: String...) -> String? {
        keys.lazy.compactMap { key -> String? in
            if case .string(let s)? = json?[key] { return s }
            return nil
        }.first
    }
}

enum DebridTransport {
    private static let formAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? value
    }

    static func query(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }

    /// Sends a request and returns the status with whatever JSON came back; services signal errors in both.
    static func call(_ method: String = "GET", _ url: String, headers: [String: String] = [:],
                     form: [(String, String)]? = nil, json: JSONValue? = nil, timeout: TimeInterval = 20) async throws -> DebridResponse {
        #if DEBUG
        let url = pretend(url)
        #endif
        guard let target = URL(string: url) else { throw DebridFailure("network-error") }
        var request = URLRequest(url: target)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let form {
            request.httpBody = Data(query(form).utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else if let json {
            request.httpBody = try? JSONEncoder().encode(json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        do {
            let (data, response) = try await HTTP.session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return DebridResponse(status: status, json: try? JSONDecoder().decode(JSONValue.self, from: data))
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw DebridFailure("network-error")
        }
    }

    #if DEBUG
    /// `PIER_PRETEND_DEBRID=http://127.0.0.1:5091` sends every debrid call to the pretend services on this Mac
    /// (parity/pretend-debrid), never to the real ones. `PIER_PRETEND_KEYS=rd:good1,tb:refused` are the keys then.
    static let pretendBase = ProcessInfo.processInfo.environment["PIER_PRETEND_DEBRID"].flatMap { $0.hasPrefix("http://127.0.0.1:") ? $0 : nil }
    static let pretendKeys: [DebridService: String]? = pretendBase == nil ? nil : ProcessInfo.processInfo.environment["PIER_PRETEND_KEYS"].map { list in
        var keys: [DebridService: String] = [:]
        for part in list.split(separator: ",").map({ $0.split(separator: ":", maxSplits: 1).map(String.init) }) where part.count == 2 {
            if let service = DebridService(rawValue: part[0]) { keys[service] = part[1] }
        }
        return keys
    }

    private static func pretend(_ url: String) -> String {
        guard let pretendBase else { return url }
        for (real, name) in [("https://api.real-debrid.com/rest/1.0", "rd"), ("https://api.torbox.app/v1/api", "tb"), ("https://api.alldebrid.com", "ad"),
                             ("https://www.premiumize.me/api", "pm"), ("https://debrid-link.com/api/v2", "dl")] where url.hasPrefix(real) {
            return "\(pretendBase)/\(name)\(url.dropFirst(real.count))"
        }
        return pretendBase + "/unknown"
    }
    #endif

    static func pause(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    static func date(iso text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

extension DebridService {
    /// Real-Debrid and AllDebrid removed their instant-availability endpoints; the others answer for a batch of hashes.
    var supportsCacheCheck: Bool { self != .realDebrid && self != .allDebrid }
}

/// One debrid account. Stateless: every call carries the key.
struct DebridClient: Sendable {
    let service: DebridService
    let apiKey: String

    func account() async throws -> DebridAccount {
        switch service {
        case .realDebrid: return try await DebridRealDebrid(key: apiKey).account()
        case .allDebrid: return try await DebridAllDebrid(key: apiKey).account()
        case .premiumize: return try await DebridPremiumize(key: apiKey).account()
        case .debridLink: return try await DebridDebridLink(key: apiKey).account()
        case .torBox: return try await DebridTorBox(key: apiKey).account()
        }
    }

    /// The hashes (lower-case) the service can serve instantly. Batches that fail count as not cached.
    func cacheCheck(_ hashes: [String]) async throws -> Set<String> {
        let lower = Array(Set(hashes.map { $0.lowercased() }))
        guard !lower.isEmpty, service.supportsCacheCheck else { return [] }
        let size = service == .debridLink ? 20 : service == .torBox ? 25 : 100
        let batches = stride(from: 0, to: lower.count, by: size).map { Array(lower[$0..<min($0 + size, lower.count)]) }
        return await withTaskGroup(of: Set<String>.self) { group in
            for batch in batches {
                group.addTask {
                    switch service {
                    case .allDebrid: return (try? await DebridAllDebrid(key: apiKey).cached(batch)) ?? []
                    case .premiumize: return (try? await DebridPremiumize(key: apiKey).cached(batch)) ?? []
                    case .debridLink: return (try? await DebridDebridLink(key: apiKey).cached(batch)) ?? []
                    case .torBox: return (try? await DebridTorBox(key: apiKey).cached(batch)) ?? []
                    case .realDebrid: return []
                    }
                }
            }
            var all: Set<String> = []
            for await part in group { all.formUnion(part) }
            return all
        }
    }

    /// Adds the torrent, picks the file and returns a direct link. Throws `DebridFailure("not-cached")` when the
    /// service would have to download it first.
    func link(_ request: DebridFileRequest) async throws -> DebridLink {
        switch service {
        case .realDebrid: return try await DebridRealDebrid(key: apiKey).link(request)
        case .allDebrid: return try await DebridAllDebrid(key: apiKey).link(request)
        case .premiumize: return try await DebridPremiumize(key: apiKey).link(request)
        case .debridLink: return try await DebridDebridLink(key: apiKey).link(request)
        case .torBox: return try await DebridTorBox(key: apiKey).link(request)
        }
    }
}
