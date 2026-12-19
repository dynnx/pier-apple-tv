import SwiftUI
import UIKit

/// Cache sizes, read off the main thread.
struct SettingsCacheSizes: Equatable, Sendable {
    var images: Int64 = 0
    var data: Int64 = 0
    var http: Int64 = 0

    /// `ImageLoader` keeps artwork bytes in a URLCache at this path; opening it by path reaches the same store.
    static var imageCache: URLCache { URLCache(memoryCapacity: 0, diskCapacity: 600 * 1024 * 1024, diskPath: "harbor-images") }

    static func measure() async -> SettingsCacheSizes {
        await Task.detached(priority: .utility) {
            SettingsCacheSizes(images: Int64(imageCache.currentDiskUsage) + Int64(URLCache.shared.currentDiskUsage),
                               data: DiskCache.data.sizeInBytes, http: DiskCache.http.sizeInBytes)
        }.value
    }
}

/// Storage, reset, onboarding replay and diagnostics.
struct SettingsAdvancedSection: View {
    @Environment(\.theme) private var theme
    @State private var sizes: SettingsCacheSizes?
    @State private var note: SettingsCheckOutcome?
    @State private var confirmData = false
    @State private var confirmReset = false
    @State private var replaying = false
    private var settings: AppSettings { .shared }

    var body: some View {
        SettingsStack {
            SettingsHeading("Storage")
            SettingsActionRow(symbol: "photo.stack", title: "Clear image cache", detail: "Posters and backdrops are downloaded again as you browse",
                              value: sizes.map { SettingsFormat.bytes($0.images) } ?? "Measuring…") { clearImages() }
            SettingsActionRow(symbol: "internaldrive", title: "Clear data cache",
                              detail: "Catalog answers, TV guide, playlists and library copies. Everything is fetched again.",
                              value: sizes.map { SettingsFormat.bytes($0.data + $0.http) } ?? "Measuring…") { confirmData = true }
            if let note { SettingsOutcomeLine(outcome: note) }
            SettingsNote("Apple TV may empty these caches on its own when storage runs low. Nothing in them is the only copy of anything.")

            SettingsHeading("Backup")
            SettingsLinkRow(symbol: "externaldrive", title: "Backup and restore", detail: "Keep a copy of your settings, lists and profiles on your phone", value: "") {
                Route(id: "settings-backup") { SettingsBackupScreen() }
            }

            SettingsHeading("Setup")
            SettingsActionRow(symbol: "sparkles", title: "Replay the welcome setup", detail: "Walk through sign-in, keys and theme again") {
                replaying = true
            }
            Button { confirmReset = true } label: {
                ListRowLabel(symbol: "arrow.counterclockwise", title: "Reset settings for \(settings.activeProfile.name)",
                             detail: "Preferences go back to their defaults. Sign-ins, API keys, addons, servers, playlists and favorites stay.")
            }
            .buttonStyle(ListRowButtonStyle())

            SettingsHeading("Diagnostics")
            SettingsInfoRow(symbol: "app.badge", title: "Pier", value: "\(SettingsAppInfo.version) (\(SettingsAppInfo.build))")
            SettingsInfoRow(symbol: "appletv", title: "System", value: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
            SettingsInfoRow(symbol: "person.2", title: "Profiles", value: "\(settings.profiles.count)")
            SettingsInfoRow(symbol: "puzzlepiece.extension", title: "Addons",
                            value: "\(AddonStore.shared.enabledAddons.count) on of \(AddonStore.shared.addons.count)")
            SettingsInfoRow(symbol: "checkmark.shield", title: "Connected", detail: connected.isEmpty ? nil : connected.joined(separator: ", "),
                            value: connected.isEmpty ? "Nothing yet" : "\(connected.count)")
            SettingsInfoRow(symbol: "paintpalette", title: "Theme", value: HarborTheme.named(settings[.themeID]).name)
        }
        .task { sizes = await SettingsCacheSizes.measure() }
        .alert("Clear the data cache?", isPresented: $confirmData) {
            Button("Clear", role: .destructive) { clearData() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Rows may take a moment to fill the next time you open them.")
        }
        .alert("Reset settings for \(settings.activeProfile.name)?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { resetProfile() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Preferences return to their defaults. Sign-ins, API keys, addons, servers, playlists and favorites are kept.")
        }
        .fullScreenCover(isPresented: $replaying) {
            OnboardingView(finish: { replaying = false })
                .settingsCoverChrome(.current)
        }
    }

    private var connected: [String] {
        var names: [String] = []
        if StremioAccount.shared.isSignedIn { names.append("Stremio") }
        if settings[.tmdbKey].nilIfEmpty != nil { names.append("TMDB") }
        names += DebridAccounts.shared.configured.map(\.name)
        if TraktService.shared.isConnected { names.append("Trakt") }
        if SimklService.shared.isConnected { names.append("Simkl") }
        names += MediaServerStore.shared.connections.map { $0.provider.displayName }
        return names
    }

    private func clearImages() {
        note = nil
        Task {
            await Task.detached(priority: .utility) {
                SettingsCacheSizes.imageCache.removeAllCachedResponses()
                URLCache.shared.removeAllCachedResponses()
            }.value
            sizes = await SettingsCacheSizes.measure()
            note = .ok("Image cache cleared.")
        }
    }

    private func clearData() {
        note = nil
        Task {
            await Task.detached(priority: .utility) {
                DiskCache.http.removeAll()
                // These two can be the only copy: read manga chapters, and the library of someone who is not signed in.
                DiskCache.data.removeAll { $0.hasSuffix("-manga-read") || $0.hasSuffix("-manga-library") || $0.hasSuffix("-stremio-library.json") }
            }.value
            sizes = await SettingsCacheSizes.measure()
            note = .ok("Data cache cleared.")
            NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
            NotificationCenter.default.post(name: .harborLibraryChanged, object: nil)
        }
    }

    private func resetProfile() {
        SettingsReset.resetActiveProfile()
        note = .ok("Settings were reset. Rooms that are already open pick up the rest the next time Pier starts.")
    }
}

/// Puts a profile's preferences back to their defaults while keeping what would be painful to redo.
@MainActor
enum SettingsReset {
    /// Stored names that hold sign-ins, keys, addons and servers rather than preferences.
    private static let keptPrefixes = ["stremio.", "trakt.session", "simkl.session", "anilist.session", "anilist.clientId",
                                       "mal.session", "mal.clientId", "letterboxd.", "parental.", "kids.", "appearance.customThemes", "mediaServer.", "keys.", "debrid.", "addons.",
                                       "streams.remoteServerUrl", "iptv.", "live.", "manga.", "sports.",
                                       "subling.local.", "subling.sync."]

    static func resetActiveProfile() {
        let settings = AppSettings.shared
        // Keys this feature knows by type are reset through AppSettings, so open screens update at once.
        settings.reset(.themeID); settings.reset(.reduceMotion); settings.reset(.hiddenRooms); settings.reset(.showAdult)
        settings.reset(.region); settings.reset(.metadataLanguage); settings.reset(.audioLanguages); settings.reset(.subtitleLanguages)
        settings.reset(.metadataTranslateTitles); settings.reset(.metadataTranslateDescriptions); settings.reset(.metadataRatedPosters)
        settings.reset(.streamFilterLevel); settings.reset(.streamSort); settings.reset(.streamMode)
        settings.reset(.streamRequirePreferredLanguage); settings.reset(.streamTorrentsDisabled); settings.reset(.torrentEngine); settings.reset(.torrentCacheMB); settings.reset(.torrentNoticeShown); settings.reset(.streamAddonTimeoutSec)
        settings.reset(.streamBandwidthMbps); settings.reset(.streamPriority); settings.reset(.streamCustomFilters)
        settings.reset(.streamActiveFilterID)
        settings.reset(.traktScrobbleEnabled); settings.reset(.simklScrobbleEnabled); settings.reset(.trackerWatchedPercent)
        settings.reset(.subtitlesUseOpenSubtitles); settings.reset(.subtitlesUseAddons); settings.reset(.subtitlesUseWyzie)
        settings.reset(.skipUseAniSkip); settings.reset(.skipUseTheIntroDB); settings.reset(.skipUseSkipDB); settings.reset(.skipUseIntroDBApp)

        // Everything else in the profile's namespace belongs to other features: remove the stored values directly.
        let defaults = UserDefaults.standard
        let prefix = "harbor.p.\(settings.activeProfileID)."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            let name = String(key.dropFirst(prefix.count))
            if keptPrefixes.contains(where: { name.hasPrefix($0) }) { continue }
            defaults.removeObject(forKey: key)
        }
        NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
    }
}
