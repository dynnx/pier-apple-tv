import SwiftUI

/// The Addons room: discover community addons, browse the directory, manage what is installed.
struct AddonsRoomView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case discover, browse, installed, works
        var id: String { rawValue }
        var title: String {
            switch self {
            case .discover: return "Discover"
            case .browse: return "Browse"
            case .installed: return "Installed"
            case .works: return "What works with Pier"
            }
        }
        var symbol: String {
            switch self {
            case .discover: return "sparkles"
            case .browse: return "square.grid.2x2"
            case .installed: return "checkmark.circle"
            case .works: return "info.circle"
            }
        }
    }

    @State private var pane: Pane = .discover
    @State private var browse = AddonsBrowseState()
    @State private var model = AddonsRoomModel.shared
    @State private var store = AddonStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init() {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                header
                if let notice = model.notice {
                    AddonsNoticeBanner(notice: notice).padding(.horizontal, Metrics.gutter)
                }
                switch pane {
                case .discover:
                    AddonsDiscoverPane(openCategory: { slug in
                        browse.select(category: slug)
                        pane = .browse
                    })
                case .browse:
                    AddonsBrowsePane(state: browse)
                case .installed:
                    AddonsInstalledPane(showDiscover: { pane = .discover })
                case .works:
                    WorksWithPane()
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 90)
        }
        .fullScreenCover(item: $model.pendingInstall) { pending in
            AddonInstallConfirmView(pending: pending) { summary in
                navigate(.addon(summary.manifestURL))
            }
            .environment(\.theme, theme)
        }
    }

    @ViewBuilder
    private var header: some View {
        if Studio.on { studioHeader } else { classicHeader }
    }

    private var studioHeader: some View {
        VStack(alignment: .leading, spacing: 30) {
            StudioPageHeader(title: "Addons", subtitle: "\(store.addons.count) installed · Stremio list by stremio-addons.net") {
                HStack(spacing: 16) {
                    Button { navigate(.ownServers) } label: { Label("Your servers", systemImage: "books.vertical") }
                        .buttonStyle(.studio(size: .small))
                    Button { navigate(.mangaExtensions) } label: { Label("Extensions", systemImage: "puzzlepiece.extension") }
                        .buttonStyle(.studio(size: .small))
                    Button { navigate(AddonURLEntryView.route()) } label: { Label("Add by URL", systemImage: "plus") }
                        .buttonStyle(.studio(.primary, size: .small))
                }
            }
            .focusSection()
            StudioTabs(options: Pane.allCases.map { ($0, $0 == .installed ? "\($0.title) (\(store.addons.count))" : $0.title) }, selection: $pane)
            AddonsAccountStrip().padding(.horizontal, Metrics.gutter).focusSection()
        }
    }

    private var classicHeader: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Addons").font(.harborTitle).foregroundStyle(theme.ink)
                    Text("\(store.addons.count) installed · Stremio list by stremio-addons.net")
                        .font(.harborCaption).foregroundStyle(theme.inkSubtle)
                }
                Spacer(minLength: 20)
                ForEach(Pane.allCases) { option in
                    Chip(title: option == .installed ? "Installed (\(store.addons.count))" : option.title,
                         symbol: option.symbol, selected: pane == option) {
                        pane = option
                    }
                }
                Button {
                    navigate(AddonURLEntryView.route())
                } label: {
                    Label("Add by URL", systemImage: "link.badge.plus")
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .padding(.leading, 12)
                Button { navigate(.mangaExtensions) } label: { Label("Extensions", systemImage: "puzzlepiece.extension") }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                Button { navigate(.ownServers) } label: { Label("Your servers", systemImage: "books.vertical") }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            }
            AddonsAccountStrip()
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

/// Says where addons are saved: the Stremio account when signed in, this Apple TV otherwise.
struct AddonsAccountStrip: View {
    @State private var store = AddonStore.shared
    @State private var model = AddonsRoomModel.shared
    @State private var syncing = false
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let account = StremioAccount.shared
        HStack(spacing: 18) {
            Image(systemName: account.isSignedIn ? (store.lastPushSucceeded ? "arrow.triangle.2.circlepath.circle.fill" : "exclamationmark.icloud.fill") : "icloud.slash")
                .font(.system(size: Studio.on ? 30 : 34, weight: Studio.on ? .regular : .medium))
                .foregroundStyle(account.isSignedIn && store.lastPushSucceeded ? theme.addonSymbolInk : theme.addonHintInk)
            VStack(alignment: .leading, spacing: 4) {
                Text(title(account)).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
                Text(detail(account)).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2)
            }
            Spacer(minLength: 20)
            if account.isSignedIn {
                Button {
                    Task { await sync() }
                } label: {
                    if syncing || store.isSyncing {
                        HStack(spacing: 12) { ProgressView(); Text("Syncing") }
                    } else {
                        Label("Sync from account", systemImage: "arrow.down.circle")
                    }
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .disabled(syncing || store.isSyncing)
            } else {
                Button {
                    navigate(.settings("account"))
                } label: {
                    Label("Sign in to Stremio", systemImage: "person.crop.circle.badge.plus")
                }
                // In Studio "Add by URL" is the page's one white button.
                .buttonStyle(HarborButtonStyle(Studio.on ? .secondary : .primary, compact: true))
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 18)
        .background(theme.addonPanelFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(theme.edgeSoft, lineWidth: Studio.on ? 0 : 1))
    }

    private func title(_ account: StremioAccount) -> String {
        guard account.isSignedIn else { return "Addons are saved on this Apple TV only" }
        if !store.lastPushSucceeded { return "The last change did not reach your Stremio account" }
        return "Synced with your Stremio account"
    }

    private func detail(_ account: StremioAccount) -> String {
        guard account.isSignedIn else {
            return "Sign in and anything you install here saves to your Stremio account, and addons you set up on your phone show up here."
        }
        let who = account.email ?? "your account"
        if !store.lastPushSucceeded { return "Signed in as \(who). Sync again once the connection is back." }
        return "Signed in as \(who). Installs, removals and order follow you to every Stremio app."
    }

    private func sync() async {
        syncing = true
        defer { syncing = false }
        guard let added = await model.syncFromAccount() else { return }
        model.announce(added == 0 ? "Your addons are up to date with your Stremio account."
                       : added == 1 ? "1 addon arrived from your Stremio account."
                       : "\(added) addons arrived from your Stremio account.")
    }
}

struct AddonsNoticeBanner: View {
    let notice: AddonsNotice
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(notice.isError ? theme.danger : theme.addonGoodInk)
            Text(notice.text).foregroundStyle(theme.ink).lineLimit(2)
            Spacer(minLength: 0)
        }
        .font(.harborLabel)
        .padding(.horizontal, 26)
        .padding(.vertical, 16)
        .background(Studio.on ? theme.elevated : (notice.isError ? theme.danger.opacity(0.18) : theme.accentSoft), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .transition(.opacity)
    }
}

// MARK: - Discover

/// Spotlight plus trending, top and new rails from the community directory.
struct AddonsDiscoverPane: View {
    let openCategory: (String) -> Void
    @State private var model = AddonsRoomModel.shared
    @State private var settings = AppSettings.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let showAdult = settings[.showAdult]
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            if !model.hasLoadedDiscover {
                AddonsLoading(title: "Trending now")
                AddonsLoading(title: "Top community addons")
            } else if model.discoverIsEmpty {
                StatusView(symbol: "wifi.exclamationmark", title: "The addon directory is not answering",
                           message: "You can still add an addon with its manifest URL, or manage the ones you have under Installed.",
                           actionTitle: "Try again") {
                    Task { await model.loadDiscover(force: true) }
                }
            } else {
                if let spotlight = model.spotlight {
                    AddonSpotlightCard(addon: spotlight, isTrending: model.spotlightIsTrending)
                        .padding(.horizontal, Metrics.gutter)
                        .focusSection()
                }
                if !model.trending.isEmpty {
                    AddonRail(title: "Trending now", subtitle: "Gaining stars fastest", addons: model.trending, showsRising: true)
                }
                if !model.top.isEmpty {
                    AddonRail(title: "Top community addons", subtitle: "Most starred on stremio-addons.net", addons: model.top)
                }
                CardRow(title: "Browse by category", items: AddonCatalogIndex.featuredCategories, id: \.slug) { category in
                    TileCard(title: category.title, subtitle: category.blurb, symbol: Self.symbol(category.slug),
                             size: CGSize(width: 340, height: 190)) {
                        openCategory(category.slug)
                    }
                }
                if !model.newest.isEmpty {
                    AddonRail(title: "New arrivals", subtitle: "Recently published", addons: model.newest)
                }
            }
        }
        .task(id: showAdult) { await model.loadDiscover() }
    }

    static func symbol(_ slug: String) -> String {
        switch slug {
        case "http+streams": return "play.rectangle.fill"
        case "metadata": return "rectangle.stack.fill"
        case "subtitles": return "captions.bubble.fill"
        case "anime": return "sparkle.tv.fill"
        case "torrents": return "arrow.down.left.arrow.up.right.circle.fill"
        case "live+tv": return "dot.radiowaves.left.and.right"
        default: return "puzzlepiece.extension.fill"
        }
    }
}

/// The featured addon at the top of Discover.
struct AddonSpotlightCard: View {
    let addon: AddonSummary
    let isTrending: Bool
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        Button {
            navigate(.addon(addon.manifestURL))
        } label: {
            ZStack(alignment: .leading) {
                theme.surface
                RemoteImage(url: addon.background, maxPixel: 1920) { Color.clear }
                // Studio shades artwork only; a plain card stays flat.
                if !Studio.on || addon.background != nil {
                    LinearGradient(stops: [
                        .init(color: theme.canvas.opacity(0.96), location: 0),
                        .init(color: theme.canvas.opacity(0.8), location: 0.45),
                        .init(color: theme.canvas.opacity(0.15), location: 1),
                    ], startPoint: .leading, endPoint: .trailing)
                }
                HStack(alignment: .center, spacing: 36) {
                    AddonLogoView(addon: addon, size: 190)
                    VStack(alignment: .leading, spacing: 12) {
                        AddonEyebrow(text: isTrending ? "Trending now" : "Top rated")
                        Text(addon.name).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
                        HStack(spacing: 16) {
                            if let stars = addon.stars { AddonStarsLabel(stars: stars, font: .harborLabel).foregroundStyle(theme.ink) }
                            Text(addon.providesLabels.joined(separator: " · ")).font(.harborLabel).foregroundStyle(theme.inkMuted)
                        }
                        if let description = addon.description {
                            Text(description).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(2).lineSpacing(4)
                        }
                        AddonBadgeRow(addon: addon, showsRising: true).padding(.top, 4)
                    }
                    .frame(maxWidth: 980, alignment: .leading)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 48)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 340)
        }
        .buttonStyle(CardButtonStyle(radius: Studio.on ? Studio.groupRadius : 28, focusScale: 1.02))
    }
}
