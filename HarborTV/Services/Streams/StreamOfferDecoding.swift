import Foundation

extension StreamOffer {
    /// Builds an offer from loosely typed JSON. Addons disagree on types (a `fileIdx` as a string, a
    /// `videoSize` as a float, `fileName` for `filename`), and one odd stream must not sink the whole answer.
    init?(json: JSONValue) {
        guard let object = json.object else { return nil }
        func text(_ key: String) -> String? {
            if case .string(let s)? = object[key] { return s.isEmpty ? nil : s }
            return nil
        }
        func headers(_ value: JSONValue?) -> [String: String]? {
            guard let dict = value?.object else { return nil }
            let mapped = dict.compactMapValues { $0.string }
            return mapped.isEmpty ? nil : mapped
        }
        self.init()
        url = text("url")
        infoHash = text("infoHash")?.lowercased()
        fileIdx = object["fileIdx"]?.int
        ytId = text("ytId")
        externalUrl = text("externalUrl")
        name = text("name")
        title = text("title")
        description = text("description")
        sources = object["sources"]?.array?.compactMap { $0.string }
        subtitles = object["subtitles"]?.array?.compactMap { entry in
            guard let url = entry["url"]?.string, !url.isEmpty else { return nil }
            return SubtitleOffer(id: entry["id"]?.string, url: url, lang: entry["lang"]?.string, label: entry["label"]?.string)
        }
        if let hints = object["behaviorHints"]?.object {
            var parsed = Hints()
            parsed.notWebReady = hints["notWebReady"]?.bool
            parsed.bingeGroup = hints["bingeGroup"]?.string
            parsed.filename = (hints["filename"]?.string ?? hints["fileName"]?.string)?.nilIfEmpty
            if let size = hints["videoSize"]?.double, size.isFinite, size > 0, size < 9e18 { parsed.videoSize = Int64(size) }
            parsed.videoHash = hints["videoHash"]?.string
            if let proxy = hints["proxyHeaders"]?.object {
                parsed.proxyHeaders = Hints.ProxyHeaders(request: headers(proxy["request"]), response: headers(proxy["response"]))
            }
            parsed.headers = headers(hints["headers"])
            behaviorHints = parsed
        }
    }
}

// MARK: - YouTube

extension StreamOffer {
    /// The YouTube video this row stands for, when that is all it offers. It opens in YouTube's own app.
    var youtubeVideo: String? {
        guard (url ?? "").isEmpty, infoHash == nil else { return nil }
        return YouTubeStreams.exactID(ytId)
    }

    /// Drops links that are only sound from an add-on's answer. The first makes way for the YouTube video itself
    /// when its id is known and the add-on did not offer it. Next to a YouTube row, web links to the same video
    /// and its channel go too: there is no browser to open them.
    static func withoutSoundOnly(_ offers: [StreamOffer], ids: [String]) -> [StreamOffer] {
        let isVideo = ids.contains { YouTubeStreams.videoID(addonID: $0) != nil }, listed = offers.contains { $0.youtubeVideo != nil }
        var missing = listed ? nil
            : offers.lazy.compactMap { YouTubeStreams.exactID($0.ytId) }.first ?? ids.lazy.compactMap { YouTubeStreams.videoID(addonID: $0) }.first
        return offers.compactMap { offer in
            if isVideo, listed, offer.externalUrl != nil, offer.youtubeVideo == nil, (offer.url ?? "").isEmpty, offer.infoHash == nil { return nil }
            guard let link = offer.url, YouTubeStreams.isSoundOnly(link) else { return offer }
            guard let id = missing else { return nil }
            missing = nil
            var video = StreamOffer()
            video.ytId = id
            video.name = "YouTube"
            return video
        }
    }
}

extension PlaybackRequest {
    /// The YouTube video behind this, for YouTube's own app when the link fails.
    var youtubeSource: String? { youtubeID ?? streamID.flatMap { YouTubeStreams.videoID(addonID: $0) } }
}
