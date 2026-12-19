import SwiftUI

extension Route {
    static func videoSiteChannel(_ site: String, _ item: ForeignSiteItem) -> Route { Route(id: "video-site-channel:\(site):\(item.url)") { VideoSiteListView(site: site, item: item) } }
    static func videoSiteVideo(_ site: String, _ item: ForeignSiteItem) -> Route { Route(id: "video-site-video:\(site):\(item.url)") { VideoSiteVideoView(site: site, item: item) } }
    static func videoSiteItem(_ site: String, _ item: ForeignSiteItem) -> Route {
        switch item.kind {
        case .video: return .videoSiteVideo(site, item)
        case .channel, .playlist: return .videoSiteChannel(site, item)
        default: return .webLink(item.name, "Pier can't show this kind of page. Scan this with your phone to open it there.", url: item.url)
        }
    }
}

/// A list from a site that grows as the viewer reaches its end.
@MainActor @Observable
final class VideoSiteFeed {
    enum Phase: Equatable { case loading, ready, failed(String) }
    private(set) var page = ForeignSitePage()
    private(set) var phase = Phase.loading
    private(set) var isPaging = false
    /// Why the next part didn't come.
    private(set) var stopped: String?
    private var loaded: String?

    /// `key` names what is asked for. Coming back to the screen doesn't ask again.
    func load(_ key: String, _ work: () async throws -> ForeignSitePage) async {
        guard loaded != key else { return }
        (loaded, page, phase, stopped, isPaging) = (nil, ForeignSitePage(), .loading, nil, false)
        do {
            let found = try await work()
            guard !Task.isCancelled else { return }
            (page, phase, loaded) = (found, .ready, key)
        } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
    }
    func more(_ runner: ForeignSiteRunner) {
        guard !isPaging, stopped == nil, let pager = page.pager else { return }
        isPaging = true
        Task {
            let next: Result<ForeignSitePage, Error>
            do { next = .success(try await runner.next(pager)) } catch { next = .failure(error) }
            guard page.pager == pager else { return }       // something else was loaded meanwhile
            isPaging = false
            switch next {
            case .success(let found): page.add(found)
            case .failure(let error): stopped = error.localizedDescription
            }
        }
    }
}

/// Video sites made for the Grayjay app. The room is only in the sidebar once one is added.
struct VideoSitesRoomView: View {
    @State private var settings = AppSettings.shared
    @State private var feed = VideoSiteFeed()
    @State private var abilities: ForeignSiteAbilities?
    @State private var typed = ""
    @State private var query = ""
    @State private var wantsChannels = false
    @State private var attempt = 0
    @Environment(\.navigate) private var navigate

    private struct Ask: Hashable { var site: ForeignSite?, query: String, channels: Bool, attempt: Int }

    var body: some View {
        let sites = VideoSites.usable, site = sites.first { $0.id == settings[.videoSite] } ?? sites.first
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                RoomTitle(title: "Video sites", subtitle: "What anyone can see without an account. Pier can't sign in to a site, or do its \"are you a person\" checks.")
                if let site {
                    chips(sites, site)
                    if abilities?.search == true || abilities?.channels == true { search(site) }
                    VideoSiteFeedView(site: site, feed: feed, empty: query.isEmpty ? (abilities?.home == false ? "This site has no front page. Search it instead." : "The site has nothing to show here.") : "Nothing found.") { attempt += 1 }
                } else {
                    StatusView(symbol: "play.rectangle.on.rectangle", title: "No video sites", message: "Choose one from the community list.", actionTitle: "Add a site") { navigate(.communityAddons(.sites)) }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task(id: Ask(site: site, query: query, channels: wantsChannels, attempt: attempt)) { await load(site) }
    }

    private func load(_ site: ForeignSite?) async {
        guard let site else { return }
        let runner = VideoSites.runner(site), query = query, channels = wantsChannels
        await feed.load("\(site.id)|\(site.version)|\(site.settings.hashValue)|\(query)|\(channels)|\(attempt)") {
            let can = try await runner.abilities()
            if !Task.isCancelled { abilities = can }
            if query.isEmpty { return can.home ? try await runner.home() : ForeignSitePage() }
            return channels || !can.search ? try await runner.channels(query) : try await runner.search(query)
        }
    }

    private func chips(_ sites: [ForeignSite], _ site: ForeignSite) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                ForEach(sites) { one in
                    Chip(title: one.name, selected: one.id == site.id) {
                        guard one.id != site.id else { return }
                        (typed, query, wantsChannels, abilities) = ("", "", false, nil)
                        settings[.videoSite] = one.id
                    }
                }
                Chip(title: "Site settings", symbol: "gearshape") { navigate(.videoSiteSettings(site.id)) }
                Chip(title: "Add a site", symbol: "plus") { navigate(.communityAddons(.sites)) }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 14)
        }
        .scrollClipDisabled()
        .padding(.vertical, -14)
        .focusSection()
    }

    private func search(_ site: ForeignSite) -> some View {
        HStack(spacing: 20) {
            TextField("Search \(site.name)", text: $typed).autocorrectionDisabled().onSubmit { query = typed.trimmingCharacters(in: .whitespacesAndNewlines) }
            if !query.isEmpty {
                if abilities?.search == true, abilities?.channels == true {
                    Chip(title: "Videos", selected: !wantsChannels) { wantsChannels = false }
                    Chip(title: "Channels", selected: wantsChannels) { wantsChannels = true }
                }
                Button("Clear") { (typed, query, wantsChannels) = ("", "", false) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .frame(maxWidth: 1500, alignment: .leading)
        .focusSection()
    }
}

/// The cards of a feed, or why there are none.
struct VideoSiteFeedView: View {
    let site: ForeignSite
    let feed: VideoSiteFeed
    var empty = "The site has nothing to show here."
    let retry: () -> Void
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        switch feed.phase {
        case .loading: RowSkeleton(style: .landscape)
        case .failed(let reason): StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: reason, actionTitle: "Try again", action: retry)
        case .ready:
            if feed.page.items.isEmpty { StatusView(symbol: "play.rectangle", title: empty) } else {
                BookGrid(items: feed.page.items, width: Metrics.landscapeSize.width, onEnd: { feed.more(VideoSites.runner(site)) }) { item in
                    VideoSiteCard(item: item) { navigate(.videoSiteItem(site.id, item)) }
                }
                if feed.isPaging { ProgressView().frame(maxWidth: .infinity).padding(30) }
                if let stopped = feed.stopped {
                    HStack(spacing: 24) {
                        Text(stopped).font(.harborLabel).foregroundStyle(theme.inkMuted)
                        Button("Load again", action: retry).buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
            }
        }
    }
}

extension ForeignSiteItem {
    private static func short(_ n: Int) -> String { n.formatted(.number.notation(.compactName)) }
    var facts: [String] {
        switch kind {
        case .channel: return [followers.map { Self.short($0) + " followers" }].compactMap { $0 }
        case .playlist: return [person?.name, count.map { LiveFormat.count($0, "video") }].compactMap { $0 }
        case .video:
            return [person?.name, views.flatMap { $0 > 0 ? Self.short($0) + (isLive ? " watching" : " views") : nil }, isLive ? nil : date.map { LiveFormat.ago($0) }].compactMap { $0 }
        case .locked: return ["For members of the site"]
        default: return ["Opens on your phone"]
        }
    }
    var badge: String? {
        switch kind {
        case .video: return isLive ? (Studio.on ? "Live" : "LIVE") : duration.map { DetailFormat.clock($0) }
        case .playlist: return "Playlist"
        case .post, .article: return "Post"
        default: return nil
        }
    }
}

struct VideoSiteCard: View {
    let item: ForeignSiteItem
    let action: () -> Void
    private let size = Metrics.landscapeSize
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                ZStack {
                    if item.kind == .channel {
                        theme.surface
                        picture("person.fill").frame(width: 150, height: 150).clipShape(Circle())
                    } else { picture(item.opens ? "play.rectangle" : "doc.text") }
                    CardMarks(progress: nil, watched: false, badge: item.badge, rating: nil)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            .accessibilityLabel([item.name, item.badge, item.facts.first].compactMap { $0 }.joined(separator: ", "))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.harborCaption).foregroundStyle(focused || Studio.on ? theme.ink : theme.inkMuted).lineLimit(2, reservesSpace: true)
                Text(item.facts.joined(separator: " · ").nilIfEmpty ?? " ").font(.harborTiny).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle).lineLimit(1)
            }
            .frame(width: size.width, alignment: .leading)
        }
    }

    private func picture(_ symbol: String) -> some View {
        RemoteImage(url: item.picture.flatMap { URL(string: $0) }, maxPixel: 800) { ArtPlaceholder(symbol: symbol) }
    }
}
