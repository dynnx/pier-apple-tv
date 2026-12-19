import Foundation
import Observation
import SwiftUI
import UIKit

/// A theme made in Harbor on a computer, as it travels between the apps: colours, a background picture's dim and
/// whether titles are set in a serif. Everything is checked while decoding, so a value of this type is always usable.
struct PortableTheme: Codable, Identifiable, Equatable {
    struct Colors: Codable, Equatable {
        var canvas, surface, elevated, raised: String
        var ink, inkMuted, inkSubtle: String
        var edge, edgeSoft, accent, danger: String

        fileprivate var all: [String] { [canvas, surface, elevated, raised, ink, inkMuted, inkSubtle, edge, edgeSoft, accent, danger] }
    }
    struct Background: Codable, Equatable { var dim: Double }

    let id: String
    var name: String
    var credit: String?
    var colors: Colors
    var background: Background?
    var serif: Bool

    init(id: String, name: String, credit: String? = nil, colors: Colors, background: Background? = nil, serif: Bool = false) {
        self.id = id; self.name = name; self.credit = credit; self.colors = colors; self.background = background; self.serif = serif
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func bad(_ key: CodingKeys, _ why: String) -> DecodingError { .dataCorruptedError(forKey: key, in: c, debugDescription: why) }
        id = try c.decode(String.self, forKey: .id)
        guard (1...120).contains(id.count), id.hasPrefix("user:") || id == "custom",
              id.allSatisfy({ $0.isLetter || $0.isNumber || ":._-".contains($0) }) else { throw bad(.id, "Not a custom theme") }
        name = String(try c.decode(String.self, forKey: .name).components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespaces).prefix(60))
        guard !name.isEmpty else { throw bad(.name, "No name") }
        credit = (try? c.decodeIfPresent(String.self, forKey: .credit)).flatMap { $0 }.flatMap { String($0.components(separatedBy: .controlCharacters).joined().prefix(80)).nilIfEmpty }
        colors = try c.decode(Colors.self, forKey: .colors)
        guard colors.all.allSatisfy({ ThemeRGBA($0) != nil }) else { throw bad(.colors, "Not a colour") }
        background = (try? c.decodeIfPresent(Background.self, forKey: .background)).flatMap { $0 }.map { Background(dim: $0.dim.isFinite ? min(1, max(0, $0.dim)) : 0.6) }
        serif = (try? c.decodeIfPresent(Bool.self, forKey: .serif)).flatMap { $0 } ?? false
    }
}

/// The custom themes on this Apple TV and the one in use. A theme's CSS, scripts and layout never come along.
/// Themes are shared by every profile; which one is used belongs to the profile.
@MainActor
@Observable
final class ThemeStore {
    static let shared = ThemeStore()
    static let maximumThemes = 40
    static let maximumArtBytes = 600 * 1024

    private(set) var customThemes: [PortableTheme]
    /// Bumped when a picture arrives or goes, so pages redraw.
    private(set) var artRevision = 0

    @ObservationIgnored private let files = DiskCache(name: "themes")
    @ObservationIgnored private var images: [String: UIImage] = [:]

    private init() {
        // One unreadable theme must not take the others with it.
        let stored = AppSettings.shared[.customThemes]
        customThemes = stored.compactMap { try? JSONDecoder().decode(PortableTheme.self, from: $0) }
    }

    /// The id of the theme in use: one of `HarborTheme.presets` or of `customThemes`.
    var activeID: String { AppSettings.shared[.themeID] }

    /// Whether this Apple TV changes its theme when another device does. Off until the viewer turns it on.
    var followsOthers: Bool {
        get { AppSettings.shared[.themeFollowsOthers] }
        set { AppSettings.shared[.themeFollowsOthers] = newValue; changed() }
    }

    /// False until someone chose either way.
    static var followsOthersWasSet: Bool { UserDefaults.standard.object(forKey: "harbor.g." + SettingKey<Bool>.themeFollowsOthers.name) != nil }

    /// Adds or replaces a theme. Without `art` a picture it already has stays, unless the theme has no background any more.
    /// False when there is no room or the picture is no JPEG or PNG (the colours are kept even then).
    @discardableResult
    func save(_ theme: PortableTheme, art: Data? = nil) -> Bool {
        if let index = customThemes.firstIndex(where: { $0.id == theme.id }) {
            customThemes[index] = theme
        } else {
            guard customThemes.count < Self.maximumThemes else { return false }
            customThemes.append(theme)
        }
        persist()
        var pictureOK = true
        if let art { pictureOK = saveArt(art, for: theme.id) } else if theme.background == nil { dropArt(theme.id) }
        changed()
        return pictureOK
    }

    /// The background picture on its own, as the link sends it.
    @discardableResult
    func saveArt(_ data: Data, for id: String) -> Bool {
        guard data.count <= Self.maximumArtBytes, data.starts(with: [0xff, 0xd8, 0xff]) || data.starts(with: [0x89, 0x50, 0x4e, 0x47]),
              Self.picture(data) != nil else { return false }
        files.write(fileName(id), data)
        images[id] = nil
        artRevision &+= 1
        changed()
        return true
    }

    /// The stored picture. tvOS may clear it when storage runs low; nil then, and the link can send it again.
    func art(_ id: String) -> Data? { files.read(fileName(id)) }

    func remove(_ id: String) {
        guard customThemes.contains(where: { $0.id == id }) else { return }
        customThemes.removeAll { $0.id == id }
        persist()
        dropArt(id)
        // The store remembers a removed theme's id for other profiles; `HarborTheme` falls back to Studio for those.
        if activeID == id { AppSettings.shared[.themeID] = HarborTheme.studio.id }
        changed()
    }

    /// Switches to a built-in or custom theme, also by the names other Harbor apps use. An id this app does not know
    /// keeps the current theme.
    @discardableResult
    func use(_ id: String) -> Bool {
        guard let local = localID(id) else { return false }
        // A choice: the one-time move to Studio must not undo it.
        if !AppSettings.shared[.themeStudioMoved] { AppSettings.shared[.themeStudioMoved] = true }
        if activeID != local { AppSettings.shared[.themeID] = local; changed() }
        return true
    }

    private func localID(_ id: String) -> String? {
        if customThemes.contains(where: { $0.id == id }) || HarborTheme.presets.contains(where: { $0.id == id }) { return id }
        switch id {
        case "harbor": return HarborTheme.harbor.id
        case "crunchy": return HarborTheme.crunchy.id
        case "royal": return HarborTheme.royal.id
        case "minui-dark": return HarborTheme.minui.id
        default: return nil
        }
    }

    /// The decoded picture, small enough for an old Apple TV.
    func image(_ id: String) -> UIImage? {
        _ = artRevision
        if let hit = images[id] { return hit }
        guard let data = art(id), let image = Self.picture(data) else { return nil }
        images = [id: image]
        return image
    }

    private static func picture(_ data: Data) -> UIImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as [CFString: Any]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private func fileName(_ id: String) -> String { id + ".art" }

    private func dropArt(_ id: String) {
        files.remove(fileName(id))
        images[id] = nil
        artRevision &+= 1
    }

    private func persist() {
        AppSettings.shared[.customThemes] = customThemes.compactMap { try? JSONEncoder().encode($0) }
    }

    private func changed() { NotificationCenter.default.post(name: .harborThemesChanged, object: nil) }
}

extension Notification.Name {
    /// Posted when a custom theme is added, changed or removed, or another theme is used.
    static let harborThemesChanged = Notification.Name("harbor.themesChanged")
}

extension SettingKey where Value == [Data] {
    /// Each theme as its own JSON.
    static let customThemes = SettingKey("appearance.customThemes", default: [], scope: .global)
}

extension SettingKey where Value == Bool {
    static let themeFollowsOthers = SettingKey("appearance.themeFollowsOthers", default: false, scope: .global)
}

// MARK: - Colours

/// An sRGB colour to calculate with.
struct ThemeRGBA: Equatable {
    var r, g, b, a: Double

    init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }

    /// "#rrggbb" or "#rrggbbaa"; nil for anything else.
    init?(_ hex: String) {
        guard hex.hasPrefix("#"), hex.count == 7 || hex.count == 9, hex.dropFirst().allSatisfy(\.isHexDigit),
              let value = UInt64(hex.dropFirst(), radix: 16) else { return nil }
        let v = hex.count == 7 ? value << 8 | 0xff : value
        func channel(_ shift: UInt64) -> Double { Double((v >> shift) & 0xff) / 255 }
        self.init(r: channel(24), g: channel(16), b: channel(8), a: channel(0))
    }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }

    func mixed(_ other: ThemeRGBA, _ amount: Double) -> ThemeRGBA {
        ThemeRGBA(r: r + (other.r - r) * amount, g: g + (other.g - g) * amount, b: b + (other.b - b) * amount, a: a)
    }

    /// Laid over `base`, so nothing shows through.
    func over(_ base: ThemeRGBA) -> ThemeRGBA {
        var flat = base.mixed(self, a)
        flat.a = 1
        return flat
    }

    var luminance: Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
    /// Black text reads better on it than white text.
    var isLight: Bool { luminance > 0.179 }

    func contrast(_ other: ThemeRGBA) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Moved towards black or white until it can be read on `background`.
    func readable(on background: ThemeRGBA, _ minimum: Double) -> ThemeRGBA {
        let flat = over(background)
        let target = background.isLight ? ThemeRGBA(r: 0, g: 0, b: 0) : ThemeRGBA(r: 1, g: 1, b: 1)
        for step in 0...20 {
            let tried = flat.mixed(target, Double(step) / 20)
            if tried.contrast(background) >= minimum { return tried }
        }
        return target
    }
}

extension HarborTheme {
    /// A custom theme with its colours made safe to read.
    init(_ theme: PortableTheme) {
        func parse(_ hex: String) -> ThemeRGBA { ThemeRGBA(hex) ?? ThemeRGBA(r: 0, g: 0, b: 0) }
        let colors = theme.colors
        let canvas = parse(colors.canvas).over(ThemeRGBA(r: 0, g: 0, b: 0))
        let accent = parse(colors.accent).over(canvas)
        self.init(id: theme.id, name: theme.name, blurb: theme.credit.map { "By \($0)." } ?? "Your own theme.",
                  canvas: canvas.color, surface: parse(colors.surface).over(canvas).color, elevated: parse(colors.elevated).over(canvas).color,
                  raised: parse(colors.raised).over(canvas).color,
                  ink: parse(colors.ink).readable(on: canvas, 4.5).color, inkMuted: parse(colors.inkMuted).readable(on: canvas, 3).color,
                  inkSubtle: parse(colors.inkSubtle).readable(on: canvas, 2.4).color,
                  edge: parse(colors.edge).color, edgeSoft: parse(colors.edgeSoft).color,
                  accent: accent.color, accentSoft: accent.color.opacity(0.18), danger: parse(colors.danger).over(canvas).color,
                  onAccent: accent.isLight ? .black : .white, isLight: canvas.isLight, serif: theme.serif,
                  artID: theme.background == nil ? nil : theme.id, artDim: theme.background?.dim ?? 0,
                  variant: "\(colors.hashValue)\(theme.name)\(theme.background?.dim ?? -1)\(theme.serif)")
    }
}

extension PortableTheme.Colors: Hashable {}

/// A theme's background picture under its dim, filling the screen behind a page.
struct ThemeArt: View {
    let theme: HarborTheme

    var body: some View {
        if let id = theme.artID, let image = ThemeStore.shared.image(id) {
            theme.canvas
                .overlay { Image(uiImage: image).resizable().scaledToFill() }
                .overlay { theme.canvas.opacity(max(theme.artDim, 0.35)) }
                .clipped()
                .accessibilityHidden(true)
        } else {
            theme.canvas
        }
    }
}
