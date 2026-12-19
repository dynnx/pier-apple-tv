import SwiftUI

/// A theme shown in its own colors: canvas, a poster shelf, the accent pill and its name.
struct SettingsThemeSwatch: View {
    let theme: HarborTheme
    let selected: Bool
    var size = CGSize(width: 280, height: 190)

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    /// A small page: the menu's edge, two cards, the theme's ink and accent, its name.
    private var studio: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    ForEach([theme.surface, theme.elevated, theme.raised], id: \.self) { tone in
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tone).frame(width: 46, height: 64)
                    }
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark").font(.system(size: 18, weight: .semibold)).foregroundStyle(theme.canvas)
                            .frame(width: 38, height: 38).background(theme.ink, in: Circle())
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                .frame(height: 64)
                HStack(spacing: 8) {
                    Capsule().fill(theme.ink).frame(width: 46, height: 10)
                    Capsule().fill(theme.ink.opacity(0.3)).frame(width: 30, height: 10)
                    Circle().fill(theme.accent).frame(width: 10, height: 10)
                }
                .padding(.top, 16)
                Spacer(minLength: 0)
                Text(theme.name).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.ink).lineLimit(1)
            }
            .padding(20)
        }
        .frame(width: size.width, height: size.height)
        // Dark themes would melt into the page without it.
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(theme.edge, lineWidth: 1))
    }

    private var classic: some View {
        ZStack(alignment: .bottomLeading) {
            theme.background
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    ForEach([theme.surface, theme.elevated, theme.raised], id: \.self) { tone in
                        RoundedRectangle(cornerRadius: min(theme.cardRadius, 8), style: .continuous).fill(tone)
                            .frame(width: 44, height: 62)
                            .overlay(RoundedRectangle(cornerRadius: min(theme.cardRadius, 8), style: .continuous).strokeBorder(theme.edge, lineWidth: 1))
                    }
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(theme.accent)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                .frame(height: 62)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    Capsule().fill(theme.accent).frame(width: 46, height: 14)
                    Capsule().fill(theme.inkSubtle).frame(width: 30, height: 14)
                }
                Text(theme.name).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
            }
            .padding(18)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// The theme presets as a grid of swatches. Selecting one repaints the whole app at once.
struct SettingsThemeGrid: View {
    var columns = 4

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(280), spacing: 30), count: columns), alignment: .leading, spacing: 34) {
            ForEach(HarborTheme.presets) { SettingsThemeButton(theme: $0) }
        }
        .padding(.vertical, 16).padding(.horizontal, 10)
        .focusSection()
        .settingsBlock()
    }
}

/// One theme to pick. Custom themes can be edited or deleted with a long press.
struct SettingsThemeButton: View {
    let theme: HarborTheme
    var isCustom = false
    @State private var deleting = false
    @Environment(\.navigate) private var navigate

    /// A saved theme this app doesn't have shows as Studio, so Studio is the one to tick.
    private var selected: Bool {
        let chosen = AppSettings.shared[.themeID]
        return theme.id == chosen || (theme.id == HarborTheme.studio.id && Studio.on && !HarborTheme.isKnown(chosen))
    }

    var body: some View {
        Button {
            if AppSettings.shared[.reduceMotion] {
                ThemeStore.shared.use(theme.id)
            } else {
                withAnimation(.easeInOut(duration: 0.35)) { _ = ThemeStore.shared.use(theme.id) }
            }
        } label: {
            SettingsThemeSwatch(theme: theme, selected: selected)
        }
        .buttonStyle(CardButtonStyle(radius: 18, focusScale: 1.06))
        .contextMenu {
            if isCustom {
                if let own = ThemeStore.shared.customThemes.first(where: { $0.id == theme.id }) {
                    Button { navigate(.themeEditor(own)) } label: { Label("Edit theme", systemImage: "slider.horizontal.3") }
                }
                Button(role: .destructive) { deleting = true } label: { Label("Delete theme", systemImage: "trash") }
            }
        }
        .alert("Delete \(theme.name)?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { ThemeStore.shared.remove(theme.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It is removed from this Apple TV.")
        }
    }
}

/// Themes made in Harbor on a computer or an iPhone.
private struct SettingsCustomThemes: View {
    private var store: ThemeStore { .shared }

    var body: some View {
        SettingsHeading("Your themes")
        if store.customThemes.isEmpty {
            SettingsNote("None yet. Make one here, or on your computer or iPhone; those come over when the devices are linked.")
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(280), spacing: 30), count: 4), alignment: .leading, spacing: 34) {
                ForEach(store.customThemes) { SettingsThemeButton(theme: HarborTheme($0), isCustom: true) }
            }
            .padding(.vertical, 16).padding(.horizontal, 10)
            .focusSection()
            .settingsBlock()
            SettingsNote("Colors and background. The layout stays this app's own. Hold a theme to edit or delete it.")
        }
        SettingsLinkRow(symbol: "paintbrush", title: "Make your own") { .themeEditor() }
        ToggleRow(symbol: Studio.on ? "laptopcomputer.and.iphone" : "appletv.and.iphone", title: "Use the same theme on all devices",
                  detail: "This Apple TV follows when you change the theme on a linked device",
                  isOn: Binding(get: { store.followsOthers }, set: { store.followsOthers = $0 }))
    }
}

/// The theme's own accent, eight others, or any colour by its code.
private struct SettingsAccentRows: View {
    @Environment(\.theme) private var theme
    private var settings: AppSettings { .shared }

    private static var spec: SettingsValueSpec {
        SettingsValueSpec(
            id: "accent", title: "Your own accent color",
            blurb: "Type a color code, like #ff8800. A color picker on your phone or computer shows the code of any color.",
            fieldLabel: "Color code", placeholder: "#ff8800", isSecret: false,
            current: { HarborAccent.normalized(AppSettings.shared[.accentID]) ?? "" },
            save: { value in
                if value.isEmpty { AppSettings.shared[.accentID] = "" } else if let hex = HarborAccent.normalized(value) { AppSettings.shared[.accentID] = hex }
            },
            check: { HarborAccent.normalized($0) == nil ? .failed("That is not a color code. It has six digits or letters from a to f.") : .ok("This is your accent color now.") })
    }

    var body: some View {
        let chosen = settings[.accentID]
        let own = HarborTheme.named(settings[.themeID]).accent
        SettingsHeading("Accent color")
        Text(HarborAccent.name(chosen)).font(Studio.on ? .studio(Studio.labelSize) : .harborBody).foregroundStyle(theme.inkMuted)
            .padding(.leading, Studio.on ? 8 : 0)
            .settingsBlock()
        HStack(spacing: 30) {
            swatch(own, selected: HarborAccent.color(chosen) == nil, symbol: "paintpalette.fill", name: "From the theme") { settings[.accentID] = "" }
            ForEach(HarborAccent.options, id: \.id) { option in
                swatch(option.color, selected: option.id == chosen, name: option.name) { settings[.accentID] = option.id }
            }
        }
        .padding(.vertical, 16).padding(.horizontal, 10)
        .focusSection()
        .settingsBlock()
        SettingsLinkRow(symbol: "eyedropper", title: "Your own color", value: HarborAccent.normalized(chosen)?.uppercased() ?? "Not set") { Self.spec.route }
    }

    private func swatch(_ color: Color, selected: Bool, symbol: String? = nil, name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                color
                if selected || symbol != nil {
                    Image(systemName: selected ? "checkmark" : symbol ?? "").font(.system(size: 30, weight: Studio.on ? .semibold : .bold))
                        .foregroundStyle(color.isBright ? .black : .white)
                }
            }
            .frame(width: 84, height: 84)
        }
        .buttonStyle(CardButtonStyle(radius: 42, focusScale: 1.12))
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Theme, seasons, motion, where Harbor opens and which rooms the sidebar lists.
struct SettingsAppearanceSection: View {
    @FocusState private var onBarStyle: Bool
    @Environment(\.theme) private var theme
    private var settings: AppSettings { .shared }

    private var rooms: [RoomID] {
        RoomID.allCases.filter { $0 != .settings && ($0 != .videos || !VideoSites.usable.isEmpty) && RoomRegistry.views[$0] != nil }
    }

    var body: some View {
        let current = HarborTheme.named(settings[.themeID])
        SettingsStack {
            SettingsHeading("Theme")
            Text(Festive.themeOn ? "Christmas colors are on. \(current.name) comes back after the season." : "\(current.name). \(current.blurb)")
                .font(Studio.on ? .studio(Studio.labelSize) : .harborBody).foregroundStyle(theme.inkMuted)
                .padding(.leading, Studio.on ? 8 : 0)
                .settingsBlock()
            SettingsThemeGrid()
            SettingsCustomThemes()
            SettingsAccentRows()
            ToggleRow(symbol: "circle.lefthalf.filled", title: "Pure black", detail: "A black background under any theme, for OLED screens",
                      isOn: settings.binding(.pureBlack))

            FestiveSettingsRows()

            SettingsHeading("Motion")
            ToggleRow(symbol: "wind", title: "Reduce motion", detail: "Fewer moving backdrops, fades instead of slides",
                      isOn: settings.binding(.reduceMotion))

            if Studio.on {
                SettingsHeading("Cards")
                ToggleRow(symbol: "tag", title: "Labels on cards", detail: "New, Up next, time left and scores",
                          isOn: settings.binding(.studioCardLabels))
            }

            SettingsHeading("Menu")
            PickerRow(symbol: "sidebar.left", title: "Menu position", detail: "Down the left side, or across the top of the screen",
                      options: MenuPosition.allCases, selection: Binding(
                          get: { MenuPosition.current },
                          set: { MenuPosition.choose($0) })) { $0.title }
            if Studio.on, MenuPosition.current == .top {
                PickerRow(symbol: "menubar.rectangle", title: "Top bar style", detail: "How the menu across the top looks",
                          options: TopBarStyle.allCases, selection: Binding(
                              get: { TopBarStyle.current },
                              set: { TopBarStyle.choose($0) })) { $0.title }
                    .focused($onBarStyle)
                    .task { await TopBarStyle.returnToRow($onBarStyle) }
            }
            if Studio.on, MenuPosition.current == .left {
                PickerRow(symbol: "sidebar.squares.left", title: "Menu style", detail: "A column beside the page, or a panel over it",
                          options: MenuStyle.allCases, selection: Binding(
                              get: { MenuStyle.current },
                              set: { settings[.menuStyle] = $0.rawValue })) { $0.title }
                ToggleRow(symbol: "sidebar.leading", title: "Collapse menu", detail: "Out of sight while you browse. Off: it stays open beside the page",
                          isOn: settings.binding(MenuStyle.current.collapse))
            }
            SettingsNote(Studio.on
                ? (MenuPosition.current == .top ? TopBarStyle.current == .apple ? "The menu folds away as you scroll down a room; press Up to bring it back. The other rooms are under More." : "Press Up at the top of a room to reach the menu, or press Back." : "Move left to reach the menu, or press Back at the top of a room.")
                : MenuPosition.current == .top
                ? "The top bar folds away as you scroll down a room; press Up to bring it back. Rooms that do not fit in it are under More."
                : "The sidebar folds down to a small tab while you browse a room. Move left to open it again.")

            SettingsHeading("Rooms")
            PickerRow(symbol: "door.left.hand.open", title: "Open Pier on", options: [""] + StartRoom.choices.map(\.rawValue),
                      selection: settings.binding(.startRoom)) { raw in
                RoomID(rawValue: raw)?.title ?? (settings.activeProfile.isKid ? "Kids" : "Home")
            }
            if rooms.isEmpty {
                SettingsNote("No rooms are registered in this build.")
            }
            ForEach(rooms) { room in
                ToggleRow(symbol: room.symbol, title: room.title, isOn: Binding(
                    get: { !settings[.hiddenRooms].contains(room.rawValue) },
                    set: { shown in
                        var hidden = settings[.hiddenRooms].filter { $0 != room.rawValue }
                        if !shown { hidden.append(room.rawValue) }
                        settings[.hiddenRooms] = hidden
                    }))
            }
            SettingsNote(Studio.on ? "Rooms turned off leave the menu for this profile. Settings always stays." : "Rooms turned off leave the sidebar for this profile. Settings always stays.")
        }
    }
}

extension SettingKey where Value == String {
    /// The room Harbor opens on (a `RoomID`); empty is Home, or Kids in a kid profile.
    static let startRoom = SettingKey("general.startRoom", default: "")
    /// Where the room menu sits (a `MenuPosition`). Down the left unless the viewer picks the top.
    static let menuPosition = SettingKey("appearance.menuPosition", default: MenuPosition.left.rawValue)
    /// How Studio draws the left menu (a `MenuStyle`). Stays on this Apple TV.
    static let menuStyle = SettingKey("appearance.menuStyle", default: MenuStyle.classic.rawValue)
}

/// The room menu down the left or across the top: `StudioShell` in Studio, the system's own in Harbor classic.
enum MenuPosition: String, CaseIterable {
    case left, top

    var title: String { self == .top ? "Top" : "Left" }

    init(stored: String) { self = MenuPosition(rawValue: stored) ?? .left }

    @MainActor static var current: MenuPosition {
        #if DEBUG
        if let forced = TopBarDebug.shared.position { return forced }
        #endif
        return MenuPosition(stored: AppSettings.shared[.menuPosition])
    }

    @MainActor static func choose(_ position: MenuPosition) {
        #if DEBUG
        TopBarDebug.shared.position = nil
        #endif
        AppSettings.shared[.menuPosition] = position.rawValue
    }
}

/// Studio's left menu: a column joined to the edge of the screen, or a panel over the page.
enum MenuStyle: String, CaseIterable {
    case classic, floating

    var title: String { self == .classic ? "Classic" : "Floating" }
    /// Each style has its own "Collapse menu".
    var collapse: SettingKey<Bool> { self == .classic ? .menuClassicCollapse : .menuCollapse }

    @MainActor static var current: MenuStyle { MenuStyle(rawValue: AppSettings.shared[.menuStyle]) ?? .classic }
}

/// Which room opens first.
enum StartRoom {
    private static var standard: RoomID { AppSettings.shared.activeProfile.isKid ? .kids : .home }

    /// Rooms the viewer can see, other than the usual one, which is listed as the empty choice.
    @MainActor static var choices: [RoomID] { AppGates.visibleRooms.filter { $0 != standard && $0 != .settings && $0 != .search } }

    /// The viewer's choice while it is still in the sidebar.
    @MainActor static var current: RoomID {
        guard let room = RoomID(rawValue: AppSettings.shared[.startRoom]), AppGates.visibleRooms.contains(room) else { return standard }
        return room
    }
}
