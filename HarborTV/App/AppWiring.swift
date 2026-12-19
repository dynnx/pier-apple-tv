import SwiftUI

/// Connects the features to the app's seams at launch: rooms, shared destinations, gates and player hooks.
@MainActor
enum AppWiring {
    static func install() {
        rooms()
        destinations()
        gates()
        playback()
    }

    private static func rooms() {
        RoomRegistry.register(.search) { SearchRoomView() }
        RoomRegistry.register(.home) { HomeRoomView() }
        RoomRegistry.register(.discover) { DiscoverRoomView() }
        RoomRegistry.register(.movies) { MoviesRoomView() }
        RoomRegistry.register(.shows) { ShowsRoomView() }
        RoomRegistry.register(.collections) { CollectionsRoomView() }
        RoomRegistry.register(.anime) { AnimeRoomView() }
        RoomRegistry.register(.live) { LiveRoomView() }
        RoomRegistry.register(.sports) { SportsRoomView() }
        RoomRegistry.register(.manga) { MangaRoomView() }
        RoomRegistry.register(.books) { BooksRoomView() }
        RoomRegistry.register(.videos) { VideoSitesRoomView() }
        RoomRegistry.register(.kids) { KidsRoomView() }
        RoomRegistry.register(.calendar) { CalendarRoomView() }
        RoomRegistry.register(.library) { LibraryRoomView() }
        RoomRegistry.register(.addons) { AddonsRoomView() }
        RoomRegistry.register(.settings) { SettingsRoomView() }
        SettingsRegistry.register(id: "together", title: "Watch Together", symbol: "person.2.fill", order: 260) { TogetherSettingsSection() }
        SettingsRegistry.register(id: "remote", title: "iPhone Remote", symbol: "iphone.gen3.radiowaves.left.and.right", order: 265) { RemoteSettingsSection() }
        SettingsRegistry.register(id: "player", title: "Player", symbol: "play.rectangle.fill", order: 210) { PlayerSettingsSection() }
        SettingsRegistry.register(id: "subling", title: "Subling", symbol: "character.book.closed.fill", order: 225) { SublingSettingsSection() }
        SettingsRegistry.register(id: "live", title: "Live TV", symbol: "antenna.radiowaves.left.and.right", order: 240) { LiveSettingsSection() }
        SettingsRegistry.register(id: "home", title: "Home", symbol: "house.fill", order: 320) { HomeCustomizeView(inSettings: true) }
        SettingsRegistry.register(id: "year", title: "Your year", symbol: "sparkles.rectangle.stack.fill", order: 270) { YearInReviewSection() }
    }

    private static func destinations() {
        Destinations.detail = { item in
            if item.type == .anime || item.isAnimeID { return AnyView(AnimeDetailView(item: item)) }
            return AnyView(TitleDetailView(item: item))
        }
        Destinations.person = { id, name in AnyView(PersonView(personID: id, name: name)) }
        Destinations.streams = { item, episode, episodes in
            AnyView(StreamPickerView(item: item, episode: episode, episodes: episodes))
        }
        Destinations.genre = { type, id, name in AnyView(GenrePageView(mediaType: type, genreID: id, name: name)) }
        Destinations.service = { id in AnyView(ServicePageView(serviceID: id)) }
        Destinations.collection = { id, name in AnyView(CollectionPageView(tmdbID: id, name: name)) }
        Destinations.settings = { section in AnyView(SettingsSectionView(section: section)) }
        Destinations.addon = { url in AnyView(AddonDetailView(manifestURL: url)) }
        DeepLinks.handlers.append(AddonDeepLink.handle)
        DeepLinks.handlers.append { url in MainActor.assumeIsolated { TogetherStore.shared.handleDeepLink(url) } }
    }

    private static func gates() {
        AppGates.onboarding = { finish in AnyView(OnboardingView(finish: finish)) }
        AppGates.profilePicker = { finish in AnyView(ProfilePickerView(finish: finish)) }
        AppGates.playerPresentation = { root in AnyView(root.harborPlayerPresentation()) }
        AppGates.roomAllowed = { ParentalGate.allows(room: $0) }
        AppGates.landingRoom = { StartRoom.current }
    }

    private static func playback() {
        FocusKeeper.shared.start()
        TorrentEngine.cleanUpAtLaunch()
        PlaybackCoordinator.install()
        SublingPlayback.install()
        PlayerLibraryHooks.isEpisodeWatched = PlaybackCoordinator.isEpisodeWatched
        LivePlaybackCoordinator.install()
        LiveSetupHooks.phonePanel = {
            AnyView(PhoneLinkPanel(title: "Add it from your phone", message: "Scan to paste a playlist link or Xtream login on your phone."))
        }
        // Episodes of a playlist's own series are resolved by Live TV; everything else goes to the stream addons.
        let nextEpisode = PlayerHooks.nextEpisode
        PlayerHooks.nextEpisode = { request in
            if await MainActor.run(body: { LiveVODPlayback.handles(request) }) {
                return await MainActor.run { LiveVODPlayback.nextEpisode(after: request) }
            }
            return await nextEpisode(request)
        }
        let requestForEpisode = PlayerHooks.requestForEpisode
        PlayerHooks.requestForEpisode = { request, episode in
            if await MainActor.run(body: { LiveVODPlayback.handles(request) }) {
                return await MainActor.run { LiveVODPlayback.request(for: episode, of: request) }
            }
            return await requestForEpisode(request, episode)
        }
        AudiobookPlayer.install()
        TrackerLibrary.shared.install()
        ForeignAddons.install()
        phoneLink()
        RemoteServer.shared.install()
        RemoteSync.shared.install()
        CloudSync.shared.appDidBecomeActive()
        Task {
            await AniListLibrary.shared.refreshIfStale()
            await MangaExtensions.checkForUpdates()
            await ForeignAddons.checkForUpdates()
            await VideoSites.checkForUpdates()
        }
        #if DEBUG
        // `-debugCloudTest YES` runs the checks of the Harbor account against the pretend GitHub of `-debugGitHub`.
        if UserDefaults.standard.bool(forKey: "debugCloudTest") { Task { await CloudSelfTest.run() } }
        // `-debugUpdateTest YES` checks version order and the update channels (no network).
        if UserDefaults.standard.bool(forKey: "debugUpdateTest") { Task { await UpdateSelfTest.run() } }
        // `-debugTopBarTest YES` checks the styles of the menu across the top.
        if UserDefaults.standard.bool(forKey: "debugTopBarTest") { Task { @MainActor in TopBarSelfTest.run() } }
        // `-debugHomeTest YES` checks Home's banner, added sources and tiles.
        if UserDefaults.standard.bool(forKey: "debugHomeTest") { Task { @MainActor in HomeSelfTest.run() } }
        // Development aid: `HARBOR_TEST_URL=<video url>` in the environment opens the player on launch, under the name in `HARBOR_TEST_TITLE`.
        if let raw = ProcessInfo.processInfo.environment["HARBOR_TEST_URL"], let url = URL(string: raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                // `HARBOR_TEST_LIVE=1`: as a live channel. `HARBOR_MADE=<language>`: with Subling on, learning that
                // language, and subtitles made from the sound (SublingPlayback reads it).
                let environment = ProcessInfo.processInfo.environment
                PlayerPresenter.shared.play(PlaybackRequest(kind: environment["HARBOR_TEST_LIVE"] != nil ? .live : .video, url: url, title: environment["HARBOR_TEST_TITLE"] ?? "Playback test",
                                                            startAt: environment["HARBOR_TEST_START"].flatMap(Double.init)))
            }
        }
        // `HARBOR_TEST_YOUTUBE=<video id>` plays that YouTube video the way a trailer plays.
        if let id = ProcessInfo.processInfo.environment["HARBOR_TEST_YOUTUBE"] {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                do { try await PlayActions.playYouTube(id, title: "Trailer test") } catch { print("[Trailer] failed: \(error)") }
            }
        }
        // `HARBOR_TEST_M3U=<playlist url>` adds a Live TV playlist once.
        if let m3u = ProcessInfo.processInfo.environment["HARBOR_TEST_M3U"], IPTVStore.shared.playlists.isEmpty {
            _ = IPTVStore.shared.addPlaylist(.m3u(name: "Test playlist", url: m3u))
        }
        // `HARBOR_TEST_ADDON=<manifest url>` installs that addon.
        if let manifest = ProcessInfo.processInfo.environment["HARBOR_TEST_ADDON"] {
            Task { _ = try? await AddonStore.shared.install(manifestURL: manifest) }
        }
        // `HARBOR_TEST_SEANIME=<address of its code>` installs that Seanime torrent extension.
        if let address = ProcessInfo.processInfo.environment["HARBOR_TEST_SEANIME"], let url = URL(string: address) {
            Task {
                do {
                    let code = String(decoding: try await URLSession.shared.data(from: url).0, as: UTF8.self)
                    let entry = ForeignEntry(format: "seanime-torrent", id: "test-torrents", name: "Test Seanime", version: "1", code: code,
                                             codeLanguage: "javascript", lang: [], types: [], animeOnly: true, nsfw: false, fields: [])
                    try await ForeignAddons.add(entry, from: nil)
                    print("[Debug] Seanime extension added")
                } catch { print("[Debug] Seanime extension failed: \(error.localizedDescription)") }
            }
        }
        PlayerDebugRoutes.run()
        ReadingDebug.run()
        TorrentEngine.selfCheck()
        SportsDebugRoutes.run()
        LiveDebug.install()
        // `HARBOR_OPEN_ROOM=<room id>` opens that room on launch.
        if let room = ProcessInfo.processInfo.environment["HARBOR_OPEN_ROOM"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NotificationCenter.default.post(name: .harborOpenRoom, object: room)
            }
        }
        #endif
    }

    /// What the phone companion page can do on this TV.
    private static func phoneLink() {
        PhoneLinkHandlers.installAddon = { link in
            do {
                let addon = try await AddonStore.shared.install(manifestURL: link)
                return .success("Installed \(addon.manifest.name)", title: addon.manifest.name, imageURL: addon.manifest.logo)
            } catch {
                return .failure(error.localizedDescription)
            }
        }
        PhoneLinkHandlers.installMangaExtension = { link in
            guard !MangaExtensions.isBlocked else { return .failure("Extensions are off in a kid profile.") }
            guard await ExtensionInbox.shared.offer(link) else { return .failure("That isn't a web address.") }
            return .success("Your TV has the link. Open Addons, then Extensions on the TV to look at it.")
        }
        PhoneLinkHandlers.setKey = { name, value in
            guard let key = PhoneLinkKey(rawValue: name) else { return .failure("Unknown key.") }
            let settings = AppSettings.shared
            switch key {
            case .tmdb: settings[.tmdbKey] = value
            case .rpdb: settings[.rpdbKey] = value
            case .omdb: settings[.omdbKey] = value
            case .fanart: settings[.fanartKey] = value
            case .mdblist: settings[.mdblistKey] = value
            case .realDebrid: DebridAccounts.shared.setKey(value, for: .realDebrid)
            case .torBox: DebridAccounts.shared.setKey(value, for: .torBox)
            case .allDebrid: DebridAccounts.shared.setKey(value, for: .allDebrid)
            case .premiumize: DebridAccounts.shared.setKey(value, for: .premiumize)
            case .debridLink: DebridAccounts.shared.setKey(value, for: .debridLink)
            }
            NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
            return .success(value.isEmpty ? "Removed the \(key.label) key" : "Saved the \(key.label) key")
        }
        PhoneLinkHandlers.addPlaylist = { playlist in
            switch playlist.source {
            case .m3u(let url, let epgURL):
                _ = IPTVStore.shared.addPlaylist(.m3u(name: playlist.name, url: url, epgURL: epgURL))
            case .xtream(let server, let username, let password):
                _ = IPTVStore.shared.addPlaylist(.xtream(name: playlist.name, server: server, username: username, password: password))
            }
            return .success("Added \(playlist.name)", title: playlist.name)
        }
    }
}
