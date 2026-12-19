import SwiftUI
import UIKit

extension Route {
    /// Colours and name of one theme. `theme` is one to change; nil starts a new one from what is on screen now.
    @MainActor static func themeEditor(_ theme: PortableTheme? = nil) -> Route {
        let draft = theme.map { ThemeDraft($0) } ?? .fromCurrent()
        return Route(id: "theme-editor:\(draft.id)") { ThemeEditorScreen(draft: draft) }
    }
}

/// A theme while it is being made: four colours, the ones in between are worked out from them, as on the iPhone.
@MainActor
@Observable
final class ThemeDraft {
    let id: String
    var name: String
    var canvas: ThemeRGBA
    var surface: ThemeRGBA
    var ink: ThemeRGBA
    var accent: ThemeRGBA
    var serif: Bool
    private let original: PortableTheme?

    var isNew: Bool { original == nil }

    init(_ theme: PortableTheme) {
        let black = ThemeRGBA(r: 0, g: 0, b: 0), white = ThemeRGBA(r: 1, g: 1, b: 1)
        let page = (ThemeRGBA(theme.colors.canvas) ?? black).over(black)
        id = theme.id; name = theme.name; serif = theme.serif; original = theme
        canvas = page
        surface = (ThemeRGBA(theme.colors.surface) ?? black).over(page)
        ink = (ThemeRGBA(theme.colors.ink) ?? white).over(page)
        accent = (ThemeRGBA(theme.colors.accent) ?? white).over(page)
    }

    private init(from theme: HarborTheme) {
        id = "user:theme-" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        let page = ThemeRGBA(theme.canvas)
        name = ""; serif = theme.serif; original = nil
        canvas = page
        surface = ThemeRGBA(theme.surface).over(page)
        ink = ThemeRGBA(theme.ink).over(page)
        accent = ThemeRGBA(HarborAccent.color(AppSettings.shared[.accentID]) ?? theme.accent).over(page)
    }

    static func fromCurrent() -> ThemeDraft { ThemeDraft(from: HarborTheme.named(AppSettings.shared[.themeID])) }

    /// The whole theme. A colour that was not touched keeps the ones that went with it.
    var theme: PortableTheme {
        var colors = PortableTheme.Colors(
            canvas: canvas.hex, surface: surface.hex, elevated: surface.mixed(ink, 0.06).hex, raised: surface.mixed(ink, 0.12).hex,
            ink: ink.hex, inkMuted: ink.mixed(canvas, 0.3).hex, inkSubtle: ink.mixed(canvas, 0.42).hex,
            edge: ink.faded(0.16).hex, edgeSoft: ink.faded(0.08).hex, accent: accent.hex, danger: original?.colors.danger ?? "#ef5a5aff")
        if let original {
            let before = ThemeDraft(original)
            if before.canvas == canvas, before.surface == surface, before.ink == ink {
                colors = original.colors
                if before.accent != accent { colors.accent = accent.hex }
            }
        }
        let title = name.components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespaces)
        return PortableTheme(id: id, name: title.isEmpty ? "My theme" : String(title.prefix(60)), credit: original?.credit, colors: colors,
                             background: original?.background, serif: serif)
    }
}

extension ThemeRGBA {
    init(_ color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        func clamp(_ v: CGFloat) -> Double { Double(min(1, max(0, v))) }
        self.init(r: clamp(r), g: clamp(g), b: clamp(b), a: clamp(a))
    }

    func faded(_ alpha: Double) -> ThemeRGBA { ThemeRGBA(r: r, g: g, b: b, a: alpha) }

    /// "#rrggbbaa", the form the other apps write.
    var hex: String {
        func byte(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x%02x", byte(r), byte(g), byte(b), byte(a))
    }
    var shortHex: String { String(hex.prefix(7)) }
}

/// Make or change a theme with the remote. Nothing changes in the app until Save.
struct ThemeEditorScreen: View {
    @State var draft: ThemeDraft
    @State private var failed = false
    @FocusState private var isOnSave: Bool
    @Environment(\.dismiss) private var dismiss

    private var parts: [(title: String, color: ReferenceWritableKeyPath<ThemeDraft, ThemeRGBA>)] {
        [("Background", \.canvas), ("Cards", \.surface), ("Text", \.ink), ("Accent", \.accent)]
    }

    var body: some View {
        SettingsPage(title: draft.isNew ? "Make your own theme" : "Edit theme", width: 1600) {
            HStack(alignment: .top, spacing: 70) {
                VStack(alignment: .leading, spacing: 14) {
                    SettingsField(label: "Name", placeholder: "My theme", text: $draft.name)
                    SettingsStack {
                        ForEach(parts, id: \.title) { part in
                            SettingsLinkRow(title: part.title, value: draft[keyPath: part.color].shortHex.uppercased()) {
                                Route(id: "theme-color:\(part.title)") { ThemeColorScreen(title: part.title, draft: draft, part: part.color) }
                            }
                        }
                        ToggleRow(title: "Serif headings", isOn: $draft.serif)
                    }
                    HStack(spacing: 20) {
                        Button("Save", action: save).buttonStyle(HarborButtonStyle(.primary)).focused($isOnSave)
                        Button("Cancel") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary))
                    }
                    .padding(.top, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                    // Coming down from the wide rows above would land on Cancel.
                    .defaultFocus($isOnSave, true, priority: .userInitiated)
                    if failed { SettingsOutcomeLine(outcome: .failed("There is room for \(ThemeStore.maximumThemes) themes. Delete one first.")) }
                }
                .frame(maxWidth: 820)
                .focusSection()
                ThemePreview(theme: HarborTheme(draft.theme)).frame(width: 600)
            }
        }
    }

    private func save() {
        let store = ThemeStore.shared
        guard !draft.isNew || store.customThemes.count < ThemeStore.maximumThemes else { failed = true; return }
        store.save(draft.theme)
        // The theme's own accent, not one picked for another theme.
        AppSettings.shared[.accentID] = ""
        store.use(draft.id)
        dismiss()
    }
}

/// One colour of the theme: shades to pick from, or a typed code, beside the live preview.
private struct ThemeColorScreen: View {
    let title: String
    @Bindable var draft: ThemeDraft
    let part: ReferenceWritableKeyPath<ThemeDraft, ThemeRGBA>
    @Environment(\.dismiss) private var dismiss

    /// Greys, then ten hues, each from dark to light.
    private static let shades: [[ThemeRGBA]] = {
        let tones: [(saturation: Double, brightness: Double)] = [(0.55, 0.07), (0.55, 0.13), (0.6, 0.24), (0.75, 0.5), (0.7, 0.85), (0.4, 0.98), (0.1, 0.98)]
        let greys = [0.0, 0.07, 0.14, 0.35, 0.6, 0.85, 1.0]
        let hues: [CGFloat] = [0, 20, 42, 80, 140, 172, 200, 222, 262, 320]
        return tones.indices.map { row -> [ThemeRGBA] in
            let tone = tones[row]
            var line = [ThemeRGBA(r: greys[row], g: greys[row], b: greys[row])]
            for hue in hues {
                line.append(ThemeRGBA(Color(uiColor: UIColor(hue: hue / 360, saturation: tone.saturation, brightness: tone.brightness, alpha: 1))))
            }
            return line
        }
    }()

    private var spec: SettingsValueSpec {
        let draft = draft, part = part
        return SettingsValueSpec(
            id: "theme-color-code:\(title)", title: title,
            blurb: "Type a color code, like #ff8800. A color picker on your phone or computer shows the code of any color.",
            fieldLabel: "Color code", placeholder: "#ff8800", isSecret: false,
            current: { draft[keyPath: part].shortHex },
            save: { if let hex = HarborAccent.normalized($0), let color = ThemeRGBA(hex) { draft[keyPath: part] = color } },
            check: { HarborAccent.normalized($0) == nil ? .failed("That is not a color code. It has six digits or letters from a to f.") : .ok("Done. Press Back to see it.") })
    }

    var body: some View {
        SettingsPage(title: title, width: 1700) {
            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 30) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Self.shades.indices, id: \.self) { row in
                            HStack(spacing: 12) { ForEach(Self.shades[row], id: \.hex) { swatch($0) } }
                        }
                    }
                    .padding(8)
                    .focusSection()
                    SettingsStack {
                        SettingsLinkRow(title: "Color code", value: draft[keyPath: part].shortHex.uppercased()) { spec.route }
                    }
                    Button("Done") { dismiss() }.buttonStyle(HarborButtonStyle(.primary))
                        .frame(maxWidth: .infinity, alignment: .leading).focusSection()
                }
                // Narrow enough to stand next to the left menu.
                .frame(width: 800)
                ThemePreview(theme: HarborTheme(draft.theme)).frame(maxWidth: 600)
            }
        }
    }

    private func swatch(_ color: ThemeRGBA) -> some View {
        let selected = draft[keyPath: part].shortHex == color.shortHex
        return Button { draft[keyPath: part] = color } label: {
            ZStack {
                color.color
                if selected { Image(systemName: "checkmark").font(.system(size: 26, weight: .semibold)).foregroundStyle(color.isLight ? .black : .white) }
            }
            .frame(width: 60, height: 60)
            // Near black shades would melt into the page without it.
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
        }
        .buttonStyle(CardButtonStyle(radius: 12, focusScale: 1.14))
        .accessibilityLabel(color.shortHex)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A small page in the theme's colours.
private struct ThemePreview: View {
    let theme: HarborTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Text("Tonight on Pier").font(.system(size: 44, weight: .medium, design: theme.serif ? .serif : .default)).foregroundStyle(theme.ink)
            HStack(spacing: 20) {
                RoundedRectangle(cornerRadius: 10).fill(theme.raised).frame(width: 96, height: 140)
                VStack(alignment: .leading, spacing: 8) {
                    Text("A film you saved").font(.system(size: 28, weight: .semibold)).foregroundStyle(theme.ink)
                    Text("1 h 52 min left").font(.system(size: 24)).foregroundStyle(theme.inkMuted)
                    Text("Added yesterday").font(.system(size: 22)).foregroundStyle(theme.inkSubtle)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            HStack(spacing: 14) {
                Text("Play").foregroundStyle(theme.onAccent).padding(.horizontal, 32).padding(.vertical, 14).background(theme.accent, in: Capsule())
                Text("Watchlist").foregroundStyle(theme.ink).padding(.horizontal, 32).padding(.vertical, 14).background(theme.elevated, in: Capsule())
            }
            .font(.system(size: 26, weight: .semibold))
        }
        .padding(34)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { ThemeArt(theme: theme) }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(theme.edge, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the theme")
    }
}
