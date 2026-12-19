import Foundation

/// Direct video links for a YouTube video, so trailers play in Harbor's own player instead of a phone hand-off.
/// YouTube gives the first part of a file this way and refuses the rest (about a minute in HD), which is enough for a
/// trailer and not for a whole video: those open in YouTube's own app.
/// Asks YouTube's player API as the YouTube iPhone app does; that client gets plain links without a signature to solve.
/// YouTube serves video above 360p without sound, so the best H.264 video and the AAC audio come back as two links,
/// which the player plays together.
enum YouTubeStreams {
    struct Resolved {
        let video: URL
        /// Nil when `video` already carries sound (an HLS manifest or a muxed file).
        let audio: URL?
        let headers: [String: String]
    }

    enum Failure: Error { case refused(String), noStreams }

    private static let clientVersion = "20.10.4"
    private static let userAgent = "com.google.ios.youtube/\(clientVersion) (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"

    /// The id in a watch, short, embed or youtu.be link; a bare 11-character id comes back as is.
    static func videoID(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil { return trimmed }
        guard let components = URLComponents(string: trimmed), let host = components.host?.lowercased() else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        if host.hasSuffix("youtu.be") { return parts.first }
        guard host.hasSuffix("youtube.com") || host.hasSuffix("youtube-nocookie.com") else { return nil }
        if parts.first == "watch" { return components.queryItems?.first { $0.name == "v" }?.value }
        if ["embed", "shorts", "live", "v"].contains(parts.first ?? ""), parts.count > 1 { return parts[1] }
        return nil
    }

    static func resolve(_ id: String) async throws -> Resolved {
        let body: [String: Any] = [
            "context": ["client": [
                "clientName": "IOS", "clientVersion": clientVersion,
                "deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82",
                "hl": Locale.current.language.languageCode?.identifier ?? "en", "gl": Locale.current.region?.identifier ?? "US",
            ]],
            "videoId": id, "contentCheckOk": true, "racyCheckOk": true,
        ]
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.noStreams }

        let status = (root["playabilityStatus"] as? [String: Any])?["status"] as? String ?? ""
        guard status.isEmpty || status == "OK" else { throw Failure.refused(status) }
        let streaming = root["streamingData"] as? [String: Any] ?? [:]
        let headers = ["User-Agent": userAgent]
        // isDrc marks a loudness-compressed copy of the audio; the plain one sounds as mixed.
        let adaptive = (streaming["adaptiveFormats"] as? [[String: Any]] ?? []).filter { $0["url"] is String && $0["isDrc"] as? Bool != true }

        func mime(_ format: [String: Any]) -> String { format["mimeType"] as? String ?? "" }
        func number(_ format: [String: Any], _ key: String) -> Int { (format[key] as? Int) ?? Int(format[key] as? String ?? "") ?? 0 }
        func link(_ format: [String: Any]?) -> URL? { (format?["url"] as? String).flatMap(URL.init(string:)) }

        // The separate links of a live video don't play; its HLS manifest does.
        let hls = (streaming["hlsManifestUrl"] as? String).flatMap(URL.init(string:))
        if (root["videoDetails"] as? [String: Any])?["isLive"] as? Bool == true, let hls {
            return Resolved(video: hls, audio: nil, headers: headers)
        }

        // H.264 decodes in hardware on every Apple TV; VP9 and AV1 do not.
        let video = adaptive
            .filter { mime($0).hasPrefix("video/mp4") && mime($0).contains("avc1") && number($0, "height") <= 1080 }
            .max { (number($0, "height"), number($0, "bitrate")) < (number($1, "height"), number($1, "bitrate")) }
        // Only AAC: YouTube's IAMF sound is audio/mp4 too, and it doesn't play. A dubbed video has one sound per
        // language, its own marked default.
        let sounds = adaptive.filter { mime($0).hasPrefix("audio/mp4") && mime($0).contains("mp4a") }
        let original = sounds.filter { ($0["audioTrack"] as? [String: Any])?["audioIsDefault"] as? Bool ?? true }
        let audio = (original.isEmpty ? sounds : original).max { number($0, "bitrate") < number($1, "bitrate") }
        if let video = link(video), let audio = link(audio) {
            return Resolved(video: video, audio: audio, headers: headers)
        }
        if let hls { return Resolved(video: hls, audio: nil, headers: headers) }
        let muxed = (streaming["formats"] as? [[String: Any]] ?? []).filter { $0["url"] is String }
            .max { number($0, "height") < number($1, "height") }
        if let muxed = link(muxed) { return Resolved(video: muxed, audio: nil, headers: headers) }
        throw Failure.noStreams
    }
}

// MARK: - YouTube add-ons

/// What YouTube add-ons such as YouTubio answer: ids like `yt_id:aqz-KE-bpKQ:1:1`, and googlevideo.com links.
extension YouTubeStreams {
    static func videoID(addonID: String) -> String? {
        let parts = addonID.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1, parts[0] == "yt_id" else { return nil }
        return exactID(parts[1])
    }

    static func exactID(_ text: String?) -> String? {
        guard let text, text.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else { return nil }
        return text
    }

    private static func isGoogleVideo(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "googlevideo.com" || host.hasSuffix(".googlevideo.com")
    }

    /// Sound without a picture. yt-dlp leaves some of it unmarked, so add-ons list it as a video.
    static func isSoundOnly(_ link: String) -> Bool {
        guard let parts = URLComponents(string: link), let url = parts.url, isGoogleVideo(url) else { return false }
        return parts.queryItems?.first { $0.name == "mime" }?.value?.lowercased().hasPrefix("audio/") == true
    }
}
