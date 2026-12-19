import CryptoKit
import Foundation
import Observation

/// One file with everything that would be painful to set up again. Sign-ins, media server tokens, paired phones and PINs are
/// never in it. Addons, API keys and channel lists only when the viewer asks for them, because their addresses often hold a key;
/// those travel and are kept locked with a code that only the TV shows.
struct HarborBackup: Codable {
    static let currentFormat = 1

    struct Person: Codable, Hashable {
        var id: String
        var name: String
        var colorIndex: Int
        var avatar: String
        var isKid: Bool
    }

    var app = "Harbor Apple TV"
    var format = HarborBackup.currentFormat
    var made = Date()
    var people: [Person] = []
    /// Stored name → what UserDefaults holds for it, which is JSON itself.
    var values: [String: String] = [:]
    /// The same for what can hold a key or a login, locked with the code.
    var locked: Data? = nil
    /// Profile id → manga id → chapters read.
    var readChapters: [String: [String: [String]]]? = nil

    /// Names (after the profile) that never leave this Apple TV.
    private static let never = ["stremio.", "trakt.session", "simkl.session", "anilist.session", "mal.session", "mediaServer.", "remote.",
                                "subling.sync", "subling.local", "manga.removals", "manga.pending", "general.onboardingDone", "general.askWhoAtLaunch"]
    /// Names that can hold a login or a key.
    private static let sensitive = ["keys.", "debrid.", "addons.", "iptv.playlists", "iptv.active", "manga.servers", "manga.extensions", "manga.coverHeaders",
                                    "streams.remoteServerUrl", "together.relayURL", "anilist.clientId", "mal.clientId", "metadata.posterBaseURL", "play.sourceMemory"]

    static let listsPrefix = "customLists."

    /// The profile a stored name belongs to ("" for every profile) and the name itself. Nil for anything Harbor does not keep.
    private static func split(_ key: String, people: Set<String>) -> (person: String, name: String)? {
        if key.hasPrefix("harbor.g.") { return ("", String(key.dropFirst(9))) }
        if key.hasPrefix("harbor.p.") {
            let rest = key.dropFirst(9)
            guard let dot = rest.firstIndex(of: "."), people.contains(String(rest[..<dot])) else { return nil }
            return (String(rest[..<dot]), String(rest[rest.index(after: dot)...]))
        }
        if key.hasPrefix(listsPrefix) {
            guard let person = people.first(where: { key == "\(listsPrefix)\($0)-custom-lists.json" }) else { return nil }
            return (person, "lists")
        }
        return nil
    }

    private static func mayLeave(_ name: String, sensitive allowed: Bool) -> Bool {
        !never.contains { name.hasPrefix($0) } && (allowed || !sensitive.contains { name.hasPrefix($0) })
    }

    // MARK: The code

    /// Twelve letters and digits that are hard to mix up, as "K7QM-2XRD-9HTV".
    static func newCode() -> String {
        let signs = Array("23456789ABCDEFGHJKMNPQRSTVWXYZ")
        let picked = (0..<12).map { _ in signs.randomElement()! }
        return stride(from: 0, to: 12, by: 4).map { String(picked[$0..<($0 + 4)]) }.joined(separator: "-")
    }

    private static func lock(_ code: String) -> SymmetricKey {
        let plain = code.uppercased().filter { $0.isLetter || $0.isNumber }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(plain.utf8)), salt: Data("harbor-tv-backup".utf8),
                                      info: Data("1".utf8), outputByteCount: 32)
    }

    /// Opens the locked part into the rest. Throws when the code is not the one the file was made with.
    mutating func unlock(_ code: String) throws {
        guard let locked else { return }
        guard let box = try? AES.GCM.SealedBox(combined: locked), let data = try? AES.GCM.open(box, using: Self.lock(code)),
              let secret = try? JSONDecoder().decode([String: String].self, from: data) else {
            throw Problem(errorDescription: "That is not the code this backup was made with.")
        }
        values.merge(secret) { _, new in new }
        self.locked = nil
    }

    // MARK: Making

    @MainActor
    static func current(code: String?) throws -> HarborBackup {
        let settings = AppSettings.shared
        var backup = HarborBackup()
        backup.people = settings.profiles.map { Person(id: $0.id, name: $0.name, colorIndex: $0.colorIndex, avatar: $0.avatar, isKid: $0.isKid) }
        let people = Set(settings.profiles.map(\.id))
        var secret: [String: String] = [:]
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() {
            guard let (_, name) = split(key, people: people), mayLeave(name, sensitive: true),
                  let data = value as? Data, let text = String(data: data, encoding: .utf8) else { continue }
            if mayLeave(name, sensitive: false) { backup.values[key] = text } else { secret[key] = text }
        }
        if let code, !secret.isEmpty {
            backup.locked = try AES.GCM.seal(JSONEncoder().encode(secret), using: lock(code)).combined
        }
        var read: [String: [String: [String]]] = [:]
        for id in people { read[id] = DiskCache.data.load([String: [String]].self, "\(id)-manga-read") }
        backup.readChapters = read.isEmpty ? nil : read
        return backup
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    // MARK: Reading

    struct Problem: LocalizedError { var errorDescription: String? }

    static func decode(_ data: Data) throws -> HarborBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(HarborBackup.self, from: data), backup.app == HarborBackup().app, !backup.people.isEmpty else {
            throw Problem(errorDescription: "That file is not a backup from Pier on an Apple TV.")
        }
        guard backup.format <= currentFormat else { throw Problem(errorDescription: "That backup is from a newer Pier. Update this one first.") }
        return backup
    }

    var summary: String {
        let names = people.map(\.name).formatted(.list(type: .and))
        return "\(made.formatted(date: .abbreviated, time: .shortened)), \(names)"
    }

    /// tvOS closes an app whose settings pass 1 MB, so a backup that would get near it is refused.
    private static let roomForSettings = 900_000

    /// Puts the backup in place. What it does not hold (sign-ins, PINs, anything newer) stays as it is.
    @MainActor
    func apply() throws {
        let settings = AppSettings.shared, defaults = UserDefaults.standard
        let people = people.filter { !$0.id.isEmpty && $0.id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }.prefix(20)
        let ids = Set(people.map(\.id))
        var accepted: [String: Data] = [:]
        for (key, text) in values {
            guard let (_, name) = Self.split(key, people: ids), Self.mayLeave(name, sensitive: true) else { continue }
            let data = Data(text.utf8)
            guard (try? JSONSerialization.jsonObject(with: data)) != nil else { continue }
            accepted[key] = data
        }
        var size = 0
        for (key, value) in defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:] where accepted[key] == nil {
            size += (value as? Data)?.count ?? 64
        }
        size += accepted.reduce(0) { $0 + $1.value.count }
        guard size < Self.roomForSettings else { throw Problem(errorDescription: "This backup is too big for the room tvOS gives an app.") }

        // A theme from before Studio gets the one-time move again (`adopt`), also when this profile had it already.
        let theme = SettingKey<String>.themeID.name, moved = SettingKey<Bool>.themeStudioMoved.name
        for key in accepted.keys where key.hasPrefix("harbor.p.") && key.hasSuffix("." + theme) {
            let flag = key.dropLast(theme.count) + moved
            if accepted[String(flag)] == nil { defaults.removeObject(forKey: String(flag)) }
        }
        for (key, data) in accepted { defaults.set(data, forKey: key) }
        for (id, marks) in readChapters ?? [:] where ids.contains(id) {
            let file = "\(id)-manga-read"
            let here = DiskCache.data.load([String: [String]].self, file) ?? [:]
            DiskCache.data.save(file, here.merging(marks) { Array(Set($0).union($1)) })
        }
        settings.adopt(people.map { person in
            var profile = settings.profiles.first { $0.id == person.id } ?? Profile(id: person.id, name: person.name)
            profile.name = person.name
            profile.colorIndex = person.colorIndex
            profile.avatar = person.avatar
            profile.isKid = person.isKid
            return profile
        })
        let center = NotificationCenter.default
        for name in [Notification.Name.harborProfileChanged, .harborSourcesChanged, .harborLibraryChanged, .harborThemesChanged] { center.post(name: name, object: nil) }
    }
}

/// What the backup screen and the phone page share while that screen is open.
@MainActor
@Observable
final class BackupDesk {
    static let shared = BackupDesk()

    /// Backups are only handed out and taken in while the viewer has the backup screen open on the TV.
    var isOpen = false { didSet { if !isOpen { waiting = nil } } }
    /// The code that locks addons, keys and channel lists into the next backup. Nil leaves them out, as each time the screen opens.
    var code: String?
    /// A backup from the phone, until the viewer says yes on the TV.
    var waiting: HarborBackup?
}
