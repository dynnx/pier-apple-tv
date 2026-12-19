import SwiftUI

/// App-level gates shown before the rooms: onboarding on first launch and the profile picker.
/// Installed by the feature that owns them; a nil gate is skipped.
enum AppGates {
    /// First-run setup. Call `finish` when the viewer is done.
    static var onboarding: ((_ finish: @escaping () -> Void) -> AnyView)?
    /// "Who's watching?" Call `finish` once a profile is chosen (and unlocked).
    static var profilePicker: ((_ finish: @escaping () -> Void) -> AnyView)?
    /// Wraps the root to present the full-screen player whenever `PlayerPresenter.shared.current` is set.
    static var playerPresentation: ((AnyView) -> AnyView)?
    /// Whether the active profile may see a room (kid profiles see fewer).
    static var roomAllowed: (RoomID) -> Bool = { _ in true }
    /// False during onboarding and "Who's watching?": nothing may start playing before a profile is chosen.
    static var isPastGates = false
    /// The rooms in the sidebar.
    @MainActor static var visibleRooms: [RoomID] {
        let hidden = Set(AppSettings.shared[.hiddenRooms])
        let hasBooks = BooksRoomView.hasSources, hasVideos = !VideoSites.usable.isEmpty
        return RoomID.allCases.filter { ($0 != .books || hasBooks) && ($0 != .videos || hasVideos) && RoomRegistry.views[$0] != nil && (!hidden.contains($0.rawValue) || $0 == .settings) && roomAllowed($0) }
    }
    /// The room a profile lands on.
    static var landingRoom: () -> RoomID = { .home }
}

/// The window's root: gates, then the sidebar of rooms, with the player presented over everything.
struct RootView: View {
    @State private var settings = AppSettings.shared
    @State private var presenter = PlayerPresenter.shared
    @State private var stage: Stage = .launching
    @State private var selection: RoomID = .home
    /// The last room picked in the top bar's More tab, so going back to More finds it again.
    @State private var moreRoom: RoomID?
    @Environment(\.scenePhase) private var phase

    private enum Stage { case launching, onboarding, profiles, rooms }

    var body: some View {
        let theme = HarborTheme.current
        let _ = Font.titleDesign = theme.serif ? .serif : .default
        let content = AnyView(stages(theme).environment(\.theme, theme))
        return (AppGates.playerPresentation?(content) ?? content)
            .environment(\.theme, theme)
            .themeTint(theme)
            .preferredColorScheme(theme.isLight ? .light : .dark)
            .onAppear { if stage == .launching { advance() } }
            .onChange(of: stage, initial: true) { _, stage in AppGates.isPastGates = stage == .rooms }
            .onChange(of: phase) { _, phase in
                if phase == .background {
                    AppLock.shared.appWentAway()
                    CloudSync.shared.appDidEnterBackground()
                } else if phase == .active {
                    CloudSync.shared.appDidBecomeActive()
                }
            }
            .onOpenURL { DeepLinks.handle($0) }
            .onReceive(NotificationCenter.default.publisher(for: .harborShowProfilePicker)) { _ in
                if AppGates.profilePicker != nil { stage = .profiles }
            }
            .onReceive(NotificationCenter.default.publisher(for: .harborOpenRoom)) { note in
                if let raw = note.object as? String, let room = RoomID(rawValue: raw) { selection = room }
            }
            .onChange(of: settings.activeProfileID) { _, _ in selection = AppGates.landingRoom() }
    }

    private func stages(_ theme: HarborTheme) -> some View {
        ZStack {
            theme.background
            switch stage {
            case .launching:
                Color.clear
            case .onboarding:
                AppGates.onboarding?({ settings[.onboardingDone] = true; advance() })
            case .profiles:
                AppGates.profilePicker?({ selection = AppGates.landingRoom(); stage = .rooms })
            case .rooms:
                rooms(theme)
                    .id(settings.activeProfileID)
                    .harborUpdateNotice()
                // Never over the player, live channels or the manga reader (which has a window of its own).
                if presenter.current == nil, selection != .live, !MangaReaderWindow.shared.isOpen, !BookReaderWindow.shared.isOpen { FestiveOverlay() }
            }
        }
    }

    private func advance() {
        if !settings[.onboardingDone], AppGates.onboarding != nil {
            stage = .onboarding
        } else if AppGates.profilePicker != nil, !settings.activeProfile.pin.isEmpty || (settings.profiles.count > 1 && settings[.askWhoAtLaunch]) {
            stage = .profiles
        } else {
            selection = AppGates.landingRoom()
            stage = .rooms
        }
    }

    /// Who draws the menu. A change of it builds new rooms.
    private enum MenuKind { case studio, apple, classic }
    private var menuKind: MenuKind {
        !Studio.on ? .classic : MenuPosition.current == .top && TopBarStyle.current == .apple ? .apple : .studio
    }

    /// Studio has menus of its own (StudioRail.swift, StudioTopBar.swift); Harbor classic and kids keep the system's.
    private func rooms(_ theme: HarborTheme) -> some View {
        Group {
            if menuKind == .apple {
                AppleRooms(rooms: AppGates.visibleRooms, selection: $selection) { room in
                    AnyView(roomView(room, theme))
                } inMore: { room in
                    AnyView(Group { RoomRegistry.views[room]?() })
                }
                .tabViewStyle(.tabBarOnly)
            } else if menuKind == .studio {
                StudioShell(rooms: AppGates.visibleRooms, selection: $selection) { room in
                    AnyView(roomView(room, theme).environment(\.theme, theme).themeTint(theme))
                }
            } else {
                classicRooms(theme)
            }
        }
        // A change of look or of menu builds new rooms, so this puts the viewer back where they were: on the page with the themes.
        .onChange(of: menuKind) { [selection] _, _ in
            let themes = Route.settings("appearance")
            let old = Navigator.current
            let wasOpen = old?.path.contains(themes) ?? false
            Task { @MainActor in
                self.selection = selection
                guard wasOpen else { return }
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(50))
                    guard let now = Navigator.current, now !== old else { continue }
                    if !now.path.contains(themes) { now.push(themes) }
                    if menuKind == .studio { StudioMenu.shared.enterPage() }
                    return
                }
            }
        }
    }

    /// The sidebar by default; Settings, Appearance can put the rooms in a bar across the top instead.
    /// Two styles are two tab views (the placement modifier needs tvOS 27), and the new one starts on its
    /// first tab, so a switch puts the viewer back in the room they were in.
    private func classicRooms(_ theme: HarborTheme) -> some View {
        Group {
            if MenuPosition.current == .top {
                topRoomTabs(theme).tabViewStyle(.tabBarOnly)
            } else {
                roomTabs(theme).tabViewStyle(.sidebarAdaptable)
            }
        }
        .onChange(of: MenuPosition.current) { [selection] _, _ in
            Task { @MainActor in self.selection = selection }
        }
    }

    private func roomTabs(_ theme: HarborTheme) -> some View {
        TabView(selection: $selection) {
            ForEach(AppGates.visibleRooms) { room in
                Tab(room.title, systemImage: room.symbol, value: room, role: room == .search ? .search : nil) {
                    roomView(room, theme)
                }
            }
        }
    }

    /// The top bar holds ten tabs at most, so the first rooms get their own and the rest share a More tab,
    /// with Settings always last. Rooms opened from elsewhere (Addons from Settings, the start room) land in More.
    private func topRoomTabs(_ theme: HarborTheme) -> some View {
        let menu = TopMenu(rooms: AppGates.visibleRooms)
        let tab = Binding<String>(
            get: { menu.more.contains(selection) ? TopMenu.moreTag : selection.rawValue },
            set: { tag in
                if tag != TopMenu.moreTag, let room = RoomID(rawValue: tag) {
                    selection = room
                } else if tag == TopMenu.moreTag, !menu.more.contains(selection), let first = menu.more.first {
                    selection = moreRoom.flatMap { menu.more.contains($0) ? $0 : nil } ?? first
                }
            })
        return TabView(selection: tab) {
            ForEach(menu.bar) { room in
                Tab(room.title, systemImage: room.symbol, value: room.rawValue, role: room == .search ? .search : nil) {
                    roomView(room, theme)
                }
            }
            if !menu.more.isEmpty {
                Tab("More", systemImage: "ellipsis.circle.fill", value: TopMenu.moreTag) {
                    MoreRooms(rooms: menu.more, selection: $selection) { AnyView(roomView($0, theme)) }
                }
            }
            if menu.hasSettings {
                Tab(RoomID.settings.title, systemImage: RoomID.settings.symbol, value: RoomID.settings.rawValue) {
                    roomView(.settings, theme)
                }
            }
        }
        .onChange(of: selection, initial: true) { _, room in if menu.more.contains(room) { moreRoom = room } }
    }

    @ViewBuilder
    private func roomView(_ room: RoomID, _ theme: HarborTheme) -> some View {
        if room == .live, theme.isLight {
            // Channels and their guide are made for a dark room.
            RoomStack { RoomRegistry.views[room]?() }
                .environment(\.theme, .preset(settings[.themeID]))
                .environment(\.colorScheme, .dark)
        } else {
            RoomStack { RoomRegistry.views[room]?() }
        }
    }
}

/// How the rooms split between the top bar and its More tab.
private struct TopMenu {
    static let moreTag = "more"
    /// tvOS shows no more than ten tabs in a top bar.
    private static let maxTabs = 10

    let bar: [RoomID]
    let more: [RoomID]
    let hasSettings: Bool

    init(rooms: [RoomID]) {
        hasSettings = rooms.contains(.settings)
        let others = rooms.filter { $0 != .settings }
        let room = Self.maxTabs - (hasSettings ? 1 : 0)
        if others.count <= room {
            bar = others
            more = []
        } else {
            bar = Array(others.prefix(room - 1))
            more = Array(others.dropFirst(room - 1))
        }
    }
}

/// The More tab: a row to pick one of the rooms that did not fit in the top bar, and that room.
private struct MoreRooms: View {
    let rooms: [RoomID]
    @Binding var selection: RoomID
    let content: (RoomID) -> AnyView

    var body: some View {
        let room = rooms.contains(selection) ? selection : rooms[0]
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(rooms) { other in
                        Chip(title: other.title, symbol: other.symbol, selected: other == room) { selection = other }
                    }
                }
                .padding(.horizontal, Metrics.gutter + Metrics.roomInset)
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .focusSection()
            content(room).id(room)
        }
    }
}
/// harbor:// and stremio:// links (addon installs, title pages). The owning feature installs a handler.
enum DeepLinks {
    static var handlers: [(URL) -> Bool] = []
    static func handle(_ url: URL) {
        for handler in handlers where handler(url) { return }
    }
}
