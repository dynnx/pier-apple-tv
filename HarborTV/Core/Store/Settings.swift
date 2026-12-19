import Foundation
import Observation
import SwiftUI

/// A typed setting. Features declare their own keys in an extension:
///
///     extension SettingKey where Value == Bool {
///         static let autoplayNext = SettingKey("player.autoplayNext", default: true)
///     }
///
/// and read or write them with `AppSettings.shared[.autoplayNext]`.
struct SettingKey<Value: Codable> {
    enum Scope { case profile, global }
    let name: String
    let defaultValue: Value
    let scope: Scope

    init(_ name: String, default defaultValue: Value, scope: Scope = .profile) {
        self.name = name; self.defaultValue = defaultValue; self.scope = scope
    }
}

/// A user profile. Each one has its own settings, Stremio session, library and watch history.
struct Profile: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    /// Index into `Profile.avatarColors`.
    var colorIndex: Int = 0
    /// SF Symbol name or emoji shown as the avatar.
    var avatar: String = "person.fill"
    var isKid: Bool = false
    /// Four digit PIN; empty means no lock.
    var pin: String = ""

    static let avatarColors: [Color] = [
        Color(red: 0.94, green: 0.50, blue: 0.20), Color(red: 0.36, green: 0.62, blue: 0.96),
        Color(red: 0.48, green: 0.78, blue: 0.46), Color(red: 0.74, green: 0.58, blue: 0.98),
        Color(red: 0.95, green: 0.42, blue: 0.52), Color(red: 0.96, green: 0.80, blue: 0.36),
        Color(red: 0.35, green: 0.80, blue: 0.80), Color(red: 0.72, green: 0.72, blue: 0.76),
    ]
    var color: Color { Profile.avatarColors[abs(colorIndex) % Profile.avatarColors.count] }
}

/// Settings and profiles, stored in UserDefaults. Per-profile keys are namespaced by the active profile id.
/// Observable: SwiftUI views that read a setting re-render when any setting changes.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private(set) var profiles: [Profile]
    private(set) var activeProfileID: String
    /// Bumped on every write and on a profile switch so reads are tracked.
    private var revision = 0

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var cache: [String: Any] = [:]
    @ObservationIgnored private let lock = NSLock()

    private init() {
        let stored = (defaults.data(forKey: "harbor.profiles")).flatMap { try? JSONDecoder().decode([Profile].self, from: $0) } ?? []
        if stored.isEmpty {
            let first = Profile(id: "default", name: "Me")
            profiles = [first]
            activeProfileID = first.id
            persistProfiles()
        } else {
            profiles = stored
            let active = defaults.string(forKey: "harbor.activeProfile") ?? stored[0].id
            activeProfileID = stored.contains { $0.id == active } ? active : stored[0].id
        }
        moveToStudio()
    }

    /// Profiles on the old standard look get Studio once. Who picks Harbor classic afterwards keeps it, and kids never move.
    private func moveToStudio() {
        for profile in profiles where !profile.isKid && !value(.themeStudioMoved, of: profile.id) {
            if value(.themeID, of: profile.id) == HarborTheme.harbor.id { set(.themeID, HarborTheme.studio.id, of: profile.id) }
            set(.themeStudioMoved, true, of: profile.id)
        }
    }

    // MARK: Values

    private func storageKey<V>(_ key: SettingKey<V>) -> String {
        key.scope == .global ? "harbor.g.\(key.name)" : "harbor.p.\(activeProfileID).\(key.name)"
    }

    subscript<V>(key: SettingKey<V>) -> V {
        get {
            _ = revision
            let name = storageKey(key)
            lock.lock(); defer { lock.unlock() }
            if let hit = cache[name] as? V { return hit }
            guard let data = defaults.data(forKey: name),
                  let value = try? JSONDecoder().decode(Box<V>.self, from: data).v else { return key.defaultValue }
            cache[name] = value
            return value
        }
        set {
            let name = storageKey(key)
            lock.lock()
            cache[name] = newValue
            if let data = try? JSONEncoder().encode(Box(v: newValue)) { defaults.set(data, forKey: name) }
            lock.unlock()
            revision &+= 1
        }
    }

    /// A SwiftUI binding to a setting.
    func binding<V>(_ key: SettingKey<V>) -> Binding<V> {
        Binding(get: { self[key] }, set: { self[key] = $0 })
    }

    func reset<V>(_ key: SettingKey<V>) {
        let name = storageKey(key)
        lock.lock()
        cache.removeValue(forKey: name)
        defaults.removeObject(forKey: name)
        lock.unlock()
        revision &+= 1
    }

    private struct Box<V: Codable>: Codable { let v: V }

    /// A setting of any profile, open or not.
    func value<V>(_ key: SettingKey<V>, of profile: String) -> V {
        if profile == activeProfileID { return self[key] }
        return defaults.data(forKey: "harbor.p.\(profile).\(key.name)").flatMap { try? JSONDecoder().decode(Box<V>.self, from: $0).v } ?? key.defaultValue
    }
    func set<V>(_ key: SettingKey<V>, _ value: V, of profile: String) {
        if profile == activeProfileID { self[key] = value } else if let data = try? JSONEncoder().encode(Box(v: value)) { defaults.set(data, forKey: "harbor.p.\(profile).\(key.name)") }
    }

    // MARK: Profiles

    var activeProfile: Profile { profiles.first { $0.id == activeProfileID } ?? profiles[0] }

    func switchProfile(to id: String) {
        guard id != activeProfileID, profiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
        defaults.set(id, forKey: "harbor.activeProfile")
        lock.lock(); cache.removeAll(); lock.unlock()
        revision &+= 1
        NotificationCenter.default.post(name: .harborProfileChanged, object: nil)
    }

    @discardableResult
    func addProfile(name: String, isKid: Bool = false, avatar: String = "person.fill") -> Profile {
        let profile = Profile(id: UUID().uuidString.lowercased(), name: name, colorIndex: profiles.count, avatar: avatar, isKid: isKid)
        profiles.append(profile)
        persistProfiles()
        return profile
    }

    func updateProfile(_ profile: Profile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index] = profile
        persistProfiles()
    }

    func deleteProfile(id: String) {
        guard profiles.count > 1, let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles.remove(at: index)
        let prefix = "harbor.p.\(id)."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) { defaults.removeObject(forKey: key) }
        SublingStorage.forgetSignIn(profile: id)
        persistProfiles()
        if activeProfileID == id { switchProfile(to: profiles[0].id) }
        Task { @MainActor in CloudSync.shared.profileDeleted(id) }
    }

    /// Takes in the profiles of a backup whose values were just written: the same ids are updated, new ones added.
    func adopt(_ incoming: [Profile]) {
        for profile in incoming {
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile } else { profiles.append(profile) }
        }
        persistProfiles()
        lock.lock(); cache.removeAll(); lock.unlock()
        moveToStudio()
        revision &+= 1
    }

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: "harbor.profiles") }
    }

    /// A cache-file name unique to the active profile, for `DiskCache.data`.
    func profileFile(_ name: String) -> String { "\(activeProfileID)-\(name)" }
}

extension Notification.Name {
    /// Posted after the active profile changes; stores reload their per-profile data.
    static let harborProfileChanged = Notification.Name("harbor.profileChanged")
    /// Posted when the Stremio session, the installed addons or an API key changes, so rows refetch.
    static let harborSourcesChanged = Notification.Name("harbor.sourcesChanged")
    /// Posted when library or watch progress changes.
    static let harborLibraryChanged = Notification.Name("harbor.libraryChanged")
}

// MARK: - Core keys shared across features

extension SettingKey where Value == String {
    /// Free TMDB API key (v3) or v4 read token. Empty uses Cinemeta only.
    static let tmdbKey = SettingKey("keys.tmdb", default: "")
    static let rpdbKey = SettingKey("keys.rpdb", default: "")
    static let omdbKey = SettingKey("keys.omdb", default: "")
    static let fanartKey = SettingKey("keys.fanart", default: "")
    static let mdblistKey = SettingKey("keys.mdblist", default: "")
    /// ISO 3166-1 region for theatrical windows and "Watch on" chips.
    static let region = SettingKey("general.region", default: Locale.current.region?.identifier ?? "US")
    /// ISO 639-1 language for metadata.
    static let metadataLanguage = SettingKey("general.metadataLanguage", default: Locale.current.language.languageCode?.identifier ?? "en")
    /// Theme preset id (see `HarborTheme.presets`).
    static let themeID = SettingKey("appearance.theme", default: HarborTheme.studio.id)
    /// The viewer's own accent (see `HarborAccent`); empty uses the theme's.
    static let accentID = SettingKey("appearance.accent", default: "")
}

extension SettingKey where Value == [String] {
    /// Preferred audio languages, best first (ISO 639-1).
    static let audioLanguages = SettingKey("languages.audio", default: [Locale.current.language.languageCode?.identifier ?? "en"])
    /// Preferred subtitle languages, best first (ISO 639-1).
    static let subtitleLanguages = SettingKey("languages.subtitles", default: [Locale.current.language.languageCode?.identifier ?? "en"])
}

extension SettingKey where Value == Bool {
    static let onboardingDone = SettingKey("general.onboardingDone", default: false, scope: .global)
    /// Ask who's watching when Pier opens. This Apple TV's own.
    static let askWhoAtLaunch = SettingKey("general.askWhoAtLaunch", default: true, scope: .global)
    /// Show adult addons and adult catalog content.
    static let showAdult = SettingKey("general.showAdult", default: false)
    static let reduceMotion = SettingKey("appearance.reduceMotion", default: false)
    /// The one-time move from the old standard theme to Studio has happened for this profile.
    static let themeStudioMoved = SettingKey("appearance.themeStudioMoved", default: false)
    /// A black background under any theme, for OLED screens.
    static let pureBlack = SettingKey("appearance.pureBlack", default: false)
}
