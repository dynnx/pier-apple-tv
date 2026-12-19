import Foundation

/// The episode a request is for, used to find its file inside a season pack.
struct StreamEpisodeHint: Hashable, Sendable {
    var season: Int
    var episode: Int
}

enum StreamFilePickFailure: String, Error, Sendable {
    case noVideoFile = "no-video-file"
    /// A series torrent whose files do not name the requested episode: playing a guess would play the wrong one.
    case episodeUnconfirmed = "episode-unconfirmed"
    case exactFileUnavailable = "exact-file-unavailable"
}

/// Chooses which file of a torrent to play. A port of upstream's `episode-file.ts`, shared by every debrid
/// service and the remote streaming server so they all pick the same file.
enum StreamFilePicker {
    struct Entry: Sendable {
        var id: String?
        /// Path inside the torrent.
        var path: String
        var size: Int64
    }

    private static let videoExtension = StreamRx.i(#"\.(mkv|mp4|avi|mov|m4v|webm|ts|flv|wmv|m2ts|mpg|mpeg|ogv|3gp)(\?|#|$)"#)
    private static let sampleFile = StreamRx.i(#"(^|[/\\._ -])sample([/\\._ -]|$)"#)
    private static let seasonDirectory = StreamRx.i(#"^(?:season|s)[ ._-]*0*(\d{1,3})$"#)
    private static let bareEpisode = StreamRx.i(#"^(?:e|ep|episode)?[ ._-]*0*(\d{1,4})(?=$|[ ._-])"#)
    private static let fileExtension = StreamRx.i(#"\.[a-z0-9]{2,4}$"#)
    private static let explicitEpisodeRx = StreamRx.i(#"(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})(?!\d)"#)
    private static let debridVideoExtensions = [".mkv", ".mp4", ".avi", ".m4v", ".webm", ".ts", ".mov", ".wmv"]
    private static let serverVideoExtension = StreamRx.i(#"\.(mkv|mp4|m4v|avi|mov|webm|ts|wmv|flv|mpg|mpeg|m2ts)$"#)

    /// The video test debrid listings use.
    static func isDebridVideo(_ name: String) -> Bool {
        let lower = name.lowercased()
        return debridVideoExtensions.contains { lower.hasSuffix($0) }
    }
    /// The video test the streaming server's file list uses.
    static func isServerVideo(_ name: String) -> Bool { serverVideoExtension.test(name) }

    private static func segments(_ name: String) -> [String] {
        name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
    }
    private static func baseName(_ name: String) -> String { segments(name).last ?? name }

    static func episodeSpan(ofFile name: String) -> StreamEpisodeSpan? {
        var parts = segments(name)
        let base = parts.popLast() ?? name
        if let span = StreamEpisodeSpan.parse(base) { return span }
        if isRejectedNotation(base) { return nil }
        // "Season 02/07.mkv": the folder carries the season, the file only the number.
        guard let bare = bareEpisode.first(fileExtension.replacing(base)),
              let directory = seasonDirectory.first((parts.last ?? "").trimmingCharacters(in: .whitespaces)),
              let season = directory[1].flatMap({ Int($0) }), let episode = bare[1].flatMap({ Int($0) }),
              season > 0, episode > 0 else { return nil }
        return StreamEpisodeSpan(season: season, episode: episode, episodeEnd: episode)
    }

    private static func episodeRegex(_ hint: StreamEpisodeHint) -> StreamRx {
        let s = String(format: "%02d", hint.season), e = String(format: "%02d", hint.episode)
        return .i("s0*\(hint.season)[^0-9]?e0*\(hint.episode)(?![0-9])|(?<![A-Za-z0-9])\(s)\(e)(?![0-9])|\\b\(hint.season)x0*\(hint.episode)(?![0-9])")
    }

    private static func explicitEpisode(_ name: String) -> (season: Int, episode: Int)? {
        guard let m = explicitEpisodeRx.first(baseName(name)), let season = m[1].flatMap({ Int($0) }),
              let episode = m[2].flatMap({ Int($0) }) else { return nil }
        return (season, episode)
    }

    private static func isRejectedNotation(_ name: String) -> Bool {
        let base = baseName(name)
        if StreamEpisodeSpan.parse(base) != nil { return false }
        if StreamEpisodeSpan.hasRejectedRange(base) { return true }
        return explicitEpisodeRx.all(base).count >= 2
    }

    private static func hasEpisodeEvidence(_ name: String) -> Bool {
        episodeSpan(ofFile: name) != nil || explicitEpisode(name) != nil || isRejectedNotation(name)
    }

    private static func namesOtherEpisode(_ name: String, _ hint: StreamEpisodeHint) -> Bool {
        if let span = episodeSpan(ofFile: name) { return !span.contains(season: hint.season, episode: hint.episode) }
        if isRejectedNotation(name) { return true }
        if let explicit = explicitEpisode(name) { return explicit.season != hint.season || explicit.episode != hint.episode }
        return false
    }

    /// Index of the first video file that is the hinted episode, or nil.
    static func matchEpisode(_ names: [String], _ hint: StreamEpisodeHint) -> Int? {
        let rx = episodeRegex(hint)
        for (index, name) in names.enumerated() where videoExtension.test(name) {
            if let span = episodeSpan(ofFile: name) {
                if span.contains(season: hint.season, episode: hint.episode) { return index }
                continue
            }
            if isRejectedNotation(name) { continue }
            if rx.test(baseName(name)) { return index }
        }
        return nil
    }

    private static func torrentPath(_ name: String) -> String {
        var path = name.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("/") { path.removeFirst() }
        return path
    }

    static func sameFile(_ a: String, _ b: String) -> Bool {
        let x = torrentPath(a), y = torrentPath(b)
        if x.isEmpty || y.isEmpty { return false }
        return x == y || x.hasSuffix("/" + y) || y.hasSuffix("/" + x)
    }

    /// The addon's `fileIdx` counts files in the torrent; a provider may list them in another order. When the
    /// addon also names the file, the name decides, and an ambiguous or missing name yields nil.
    static func providerIndex(_ names: [String], fileIdx: Int?, fileName: String?) -> Int? {
        guard let fileName, !fileName.isEmpty else { return fileIdx }
        var found: Int?
        for (index, name) in names.enumerated() where sameFile(name, fileName) {
            if found != nil { return nil }
            found = index
        }
        return found
    }

    /// - Parameters:
    ///   - seriesRequest: the title is a series, so a file is only acceptable when it is the hinted episode.
    static func pick(_ files: [Entry], fileIdx: Int?, hint: StreamEpisodeHint?, fileName: String?, seriesRequest: Bool,
                     isVideo: (String) -> Bool = StreamFilePicker.isDebridVideo) -> Result<Int, StreamFilePickFailure> {
        if files.isEmpty { return .failure(seriesRequest ? .episodeUnconfirmed : .noVideoFile) }
        guard !seriesRequest || hint != nil else { return .failure(.episodeUnconfirmed) }
        let paths = files.map(\.path)

        let index = providerIndex(paths, fileIdx: fileIdx, fileName: fileName) ?? (hint != nil ? nil : fileIdx)
        let indexed = index.flatMap { files.indices.contains($0) ? $0 : nil }
        if let indexed {
            guard let hint else { return .success(indexed) }
            if isVideo(paths[indexed]) && matchEpisode([paths[indexed]], hint) == 0 { return .success(indexed) }
        }

        // A sample carries the same title and episode number as the real file, so it is only ever the last resort.
        let allVideos = files.indices.filter { isVideo(paths[$0]) }
        let fullVideos = allVideos.filter { !sampleFile.test(paths[$0]) }
        let videos = fullVideos.isEmpty ? allVideos : fullVideos
        let pool = videos.isEmpty ? Array(files.indices) : videos
        guard let hint else {
            // A film: the largest file is the feature; samples and extras are smaller.
            let features = pool.filter { !sampleFile.test(paths[$0]) }
            let ranked = features.isEmpty ? pool : features
            return .success(ranked.max { files[$0].size < files[$1].size } ?? ranked[0])
        }
        if let match = matchEpisode(pool.map { paths[$0] }, hint) { return .success(pool[match]) }

        // No file names the episode. A lone or wholly unnumbered release may still be it, as long as
        // nothing in its name says it is another episode.
        let numbered = videos.filter { hasEpisodeEvidence(paths[$0]) }
        let unnumberedRelease = videos.count == 1 || numbered.isEmpty
        func plausible(_ i: Int) -> Bool {
            unnumberedRelease && isVideo(paths[i]) && !isRejectedNotation(paths[i]) && !namesOtherEpisode(paths[i], hint)
        }
        if let indexed, plausible(indexed) { return .success(indexed) }
        if videos.count == 1, plausible(videos[0]) { return .success(videos[0]) }
        return .failure(.episodeUnconfirmed)
    }
}
