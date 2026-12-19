import SwiftUI
import UIKit

// Studio's menu across the top, in the style chosen in Settings, Appearance. Icons, Words, One word and Slide lie over the
// page with only a soft shade behind them (`StudioTopBar`), Apple is the system's own tab menu (`AppleRooms`), and Full is the
// bar with every room in it (`StudioBar` in StudioRail.swift).

// MARK: - The setting

extension SettingKey where Value == String {
    /// How Studio draws the menu across the top (a `TopBarStyle`). Stays on this Apple TV.
    static let topBarStyle = SettingKey("appearance.topBarStyle", default: TopBarStyle.icons.rawValue)
}

enum TopBarStyle: String, CaseIterable {
    case icons, apple, words, one, slide, full

    var title: String {
        switch self {
        case .icons: "Icons"
        case .apple: "Apple"
        case .words: "Words"
        case .one: "One word"
        case .slide: "Slide"
        case .full: "Full"
        }
    }

    /// A value from a newer or older version counts as Icons.
    init(stored: String) { self = TopBarStyle(rawValue: stored) ?? .icons }

    @MainActor static var current: TopBarStyle {
        #if DEBUG
        if let forced = TopBarDebug.shared.style { return forced }
        #endif
        return TopBarStyle(stored: AppSettings.shared[.topBarStyle])
    }

    /// Rooms that begin with a list or the keyboard on a plain background: there the bar stays, and the page starts below it.
    static let pagesBelow: Set<RoomID> = [.search, .settings]

    @MainActor private static var chosen: Date?

    @MainActor static func choose(_ style: TopBarStyle) {
        // To and from the system's menu the rooms are built anew, and so is the page with this setting.
        if style != current, style == .apple || current == .apple { chosen = .now }
        #if DEBUG
        TopBarDebug.shared.style = nil
        #endif
        AppSettings.shared[.topBarStyle] = style.rawValue
    }

    /// Puts focus back on the setting when the page came up again because of it.
    /// The page can be built twice on the way, so the wish is kept until one of them has the focus.
    @MainActor static func returnToRow(_ focused: FocusState<Bool>.Binding) async {
        guard let when = chosen, Date.now.timeIntervalSince(when) < 8 else { return }
        for wait in [500, 500, 700] {
            try? await Task.sleep(for: .milliseconds(wait))
            if Task.isCancelled { return }
            focused.wrappedValue = true
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
            if focused.wrappedValue { break }
        }
        chosen = nil
    }
}

// MARK: - What is in the bar

/// One thing to choose in the bar or in a list under it.
enum TopBarItem: Hashable {
    case room(RoomID), more, together, profile

    var title: String {
        switch self {
        case .room(let room): room.barTitle
        case .more: "More"
        case .together: "Watch Together"
        case .profile: "Profile"
        }
    }
}

extension RoomID {
    /// One short word.
    var barTitle: String { self == .library ? "Library" : menuTitle }
}

/// The list open under the bar: all rooms (One word), or what is under More.
enum TopBarList { case rooms, more }

/// The same rooms in the same order in every style: the main ones in the bar, and everything else under More.
struct TopBarPlan: Equatable {
    static let order: [RoomID] = [.search, .home, .movies, .shows, .anime, .manga, .sports, .live, .library]
    private static let moreOrder: [RoomID] = [.discover, .books, .collections, .calendar, .kids, .videos, .addons]

    let rooms: [RoomID]
    /// Rooms without a place in the bar, Settings last.
    let others: [RoomID]

    init(_ visible: [RoomID]) {
        rooms = Self.order.filter(visible.contains)
        let placed = Set(Self.order + Self.moreOrder + [.settings])
        others = Self.moreOrder.filter(visible.contains) + visible.filter { !placed.contains($0) } + (visible.contains(.settings) ? [.settings] : [])
    }

    var bar: [TopBarItem] { rooms.map(TopBarItem.room) + [.more, .profile] }

    var more: [TopBarItem] {
        var items = others.map(TopBarItem.room)
        items.insert(.together, at: others.last == .settings ? items.count - 1 : items.count)
        return items
    }

    /// Where the room on screen is in the bar.
    func item(for selection: RoomID) -> TopBarItem { rooms.contains(selection) ? .room(selection) : .more }
}

// MARK: - The bar

struct StudioTopBar: View {
    static let height: CGFloat = 104
    /// How much lower than the TV's safe area a page starts whose picture goes on behind the bar.
    static let headroom: CGFloat = 52

    let style: TopBarStyle
    let rooms: [RoomID]
    let selection: RoomID
    let pick: (RoomID) -> Void

    /// What can have focus: something in the bar, the one word, or a row of the open list.
    private enum Spot: Hashable { case item(TopBarItem), word, row(TopBarItem) }

    @FocusState private var spot: Spot?
    @State private var menu = StudioMenu.shared
    /// Focus is on its way to a row that has just been made.
    @State private var isMoving = false
    @Environment(\.theme) private var roomTheme

    /// Channels are shown in a dark room also in a light theme, and the bar lies over them.
    private var theme: HarborTheme {
        selection == .live && roomTheme.isLight ? .preset(AppSettings.shared[.themeID]) : roomTheme
    }
    private var open: Bool { menu.isOpen }
    private var shown: Bool { open || !menu.isAway }
    private var opener: Spot { style == .one ? .word : .item(.more) }

    var body: some View {
        let plan = TopBarPlan(rooms)
        let current = plan.item(for: selection)
        ZStack(alignment: .top) {
            if !TopBarStyle.pagesBelow.contains(selection) { shade }
            Group {
                switch style {
                case .words: words(plan, current)
                case .one: word(plan, current)
                case .slide: slide(plan, current)
                default: icons(plan, current)
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
            // As tall as the screen while a list is open under it, so that the arrows find all of its rows.
            .frame(height: menu.list == nil ? Self.height : UIScreen.main.bounds.height, alignment: .top)
            .modifier(MenuFocus(exit: .down))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Main menu")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .offset(y: shown || Studio.reduceMotion ? 0 : -20)
        .opacity(shown ? 1 : 0)
        .animation(.studio(0.26), value: shown)
        .environment(\.theme, theme)
        .onChange(of: menu.list) { old, list in if let list { enter(list, from: old, plan, current) } }
        .onChange(of: menu.isClosingList) { _, closing in if closing { closeList() } }
        .onChange(of: spot) { _, spot in
            // Up from the first row: back in the bar.
            if menu.list != nil, spot == opener, !isMoving { menu.list = nil }
        }
        #if DEBUG
        .task { await debugOpen(plan) }
        #endif
    }

    /// Ends above the first line of a page, so a title is never dimmed by it.
    private var shade: some View {
        LinearGradient(stops: [.init(color: theme.canvas.opacity(0.82), location: 0),
                               .init(color: theme.canvas.opacity(0.62), location: 0.5),
                               .init(color: theme.canvas.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
            .frame(height: 150)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Choosing

    private func choose(_ item: TopBarItem) {
        switch item {
        case .room(let room):
            menu.list = nil
            pick(room)
        case .more:
            menu.list = .more
        case .together:
            menu.list = nil
            openTogether()
        case .profile:
            menu.list = nil
            openProfiles()
        }
    }

    /// Focus goes to the room on screen in a list that has just opened, or else to its first row.
    private func enter(_ list: TopBarList, from old: TopBarList?, _ plan: TopBarPlan, _ current: TopBarItem) {
        let rows = list == .rooms ? plan.bar : plan.more
        let here: TopBarItem = list == .rooms ? (old == .more ? .more : current) : .room(selection)
        guard let row = rows.contains(here) ? here : rows.first else { return }
        isMoving = true
        Task { @MainActor in
            for wait in [50, 120, 250] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard menu.list == list else { break }
                if case .row(let now)? = spot, rows.contains(now) { break }
                spot = .row(row)
            }
            isMoving = false
        }
    }

    /// Back: from More in One word to the list of rooms, and from any other list to the bar.
    private func closeList() {
        menu.isClosingList = false
        if style == .one, menu.list == .more { menu.list = .rooms; return }
        isMoving = false
        spot = opener
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            if !isMoving { menu.list = nil }
        }
    }

    /// Closed, only the room on screen can be reached, so Up always arrives there. With a list open only the way back is left.
    private func isOff(_ item: TopBarItem, _ current: TopBarItem) -> Bool {
        menu.list != nil ? item != .more : !open && item != current
    }

    private func entry(_ item: TopBarItem, _ current: TopBarItem, @ViewBuilder label: () -> some View) -> some View {
        let name = item == .profile ? "Profile, \(AppSettings.shared.activeProfile.name)" : item.title
        return Button { choose(item) } label: {
            label()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(name)
        }
        .buttonStyle(TopBarButtonStyle())
        .focused($spot, equals: .item(item))
        .disabled(isOff(item, current))
        .accessibilityAddTraits(item == current ? .isSelected : [])
        .accessibilityValue(item == .more && item == current ? selection.barTitle : "")
    }

    private func isLit(_ item: TopBarItem) -> Bool { open && spot == .item(item) }
    private func isUnfolded(_ item: TopBarItem) -> Bool { item == .more && menu.list == .more }

    private func avatar(_ size: CGFloat) -> some View {
        let profile = AppSettings.shared.activeProfile
        return SettingsAvatarBadge(avatar: profile.avatar, color: profile.color, size: size)
    }

    // MARK: Icons

    private func icons(_ plan: TopBarPlan, _ current: TopBarItem) -> some View {
        HStack(spacing: 16) {
            ForEach(plan.bar, id: \.self) { item in
                let lit = isLit(item), unfolded = isUnfolded(item), here = item == current
                entry(item, current) {
                    HStack(spacing: 14) {
                        switch item {
                        case .room(let room): MenuIcon(name: room.rawValue, size: 36)
                        case .profile: avatar(44)
                        default: MenuIcon(name: "more", size: 36)
                        }
                        if lit || unfolded { Text(item.title).font(.studio(28, .semibold)).fixedSize() }
                    }
                    .foregroundStyle(lit ? theme.canvas : here || unfolded ? theme.ink : theme.ink.opacity(0.8))
                    .padding(.horizontal, lit || unfolded ? 26 : 0)
                    .frame(minWidth: 64)
                    .frame(height: 64)
                    .background(lit ? theme.ink : unfolded ? theme.ink.opacity(0.16) : .clear, in: Capsule())
                    .overlay(alignment: .bottom) {
                        Circle().fill(theme.ink).frame(width: 8, height: 8).offset(y: 6).opacity(here && !lit ? 1 : 0)
                    }
                }
                .overlay(alignment: .top) { moreList(under: item, plan, below: 84) }
            }
        }
        .padding(.top, 40)
        .animation(.studio(0.2), value: spot)
        .animation(.studio(0.2), value: open)
    }

    // MARK: Words

    private func words(_ plan: TopBarPlan, _ current: TopBarItem) -> some View {
        HStack(spacing: 40) {
            ForEach(plan.bar.filter { $0 != .room(.search) && $0 != .profile }, id: \.self) { item in
                wordEntry(item, current) { Text(item.title).font(.studio(30, item == current ? .semibold : .medium)).fixedSize() }
                    .overlay(alignment: .top) { moreList(under: item, plan, below: 76) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 28) {
                if plan.rooms.contains(.search) { wordEntry(.room(.search), current) { MenuIcon(name: "search", size: 34) } }
                wordEntry(.profile, current) { avatar(46) }
            }
        }
        .padding(.horizontal, 106)
        .padding(.top, 44)
    }

    private func wordEntry(_ item: TopBarItem, _ current: TopBarItem, @ViewBuilder label: () -> some View) -> some View {
        let lit = isLit(item) || isUnfolded(item)
        return entry(item, current) {
            label()
                .foregroundStyle(lit || item == current ? theme.ink : theme.ink.opacity(0.75))
                .padding(.horizontal, 4)
                .frame(height: 60)
                .overlay(alignment: .bottom) {
                    Capsule().fill(theme.ink).frame(height: 4).padding(.horizontal, 4).opacity(lit ? 1 : 0)
                }
                .animation(.studio(0.15), value: lit)
        }
    }

    // MARK: One word

    private func word(_ plan: TopBarPlan, _ current: TopBarItem) -> some View {
        let name = selection.barTitle
        let lit = open && spot == .word
        return VStack(alignment: .leading, spacing: 12) {
            Button { menu.list = menu.list == nil ? .rooms : nil } label: {
                HStack(spacing: 12) {
                    Text(name).font(.studio(38, .semibold)).tracking(-0.4).fixedSize()
                    Image(systemName: "chevron.down").font(.system(size: 22, weight: .bold))
                        .rotationEffect(.degrees(menu.list == nil ? 0 : 180))
                }
                .foregroundStyle(lit ? theme.canvas : theme.ink)
                .padding(.horizontal, 24)
                .frame(height: 60)
                .background(lit ? theme.ink : .clear, in: Capsule())
                .animation(.studio(0.15), value: lit)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(name)
            }
            .buttonStyle(TopBarButtonStyle())
            .focused($spot, equals: .word)
            .accessibilityAddTraits(.isSelected)
            .accessibilityValue(menu.list == nil ? "Closed" : "Open")
            if let list = menu.list {
                panel(list == .rooms ? plan.bar : plan.more, here: list == .rooms ? current : .room(selection))
            }
        }
        .padding(.leading, 106 - 24)
        .padding(.top, 44)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Slide

    private func slide(_ plan: TopBarPlan, _ current: TopBarItem) -> some View {
        let width: CGFloat = 210
        let items = plan.bar
        var centre = current
        if open, case .item(let item)? = spot { centre = item }
        if menu.list != nil { centre = .more }
        let at = items.firstIndex(of: centre) ?? 0
        let fades: [Double] = open ? [1, 0.8, 0.62, 0.5, 0.42] : [1, 0.7, 0]
        return Color.clear.frame(height: 72).overlay {
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element) { index, item in
                    let far = abs(index - at)
                    let title = item == .more && item == current && !open ? selection.barTitle : item.title
                    entry(item, current) {
                        Text(title)
                            .font(.studio(far > 0 ? 28 : open ? 46 : 38, far > 0 ? .medium : .semibold))
                            .foregroundStyle(theme.ink)
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .frame(width: width - 12, height: 72)
                            .padding(.horizontal, 6)
                            .opacity(fades[min(far, fades.count - 1)])
                    }
                    .overlay(alignment: .top) { moreList(under: item, plan, below: 88) }
                }
            }
            .fixedSize()
            .offset(x: (CGFloat(items.count - 1) / 2 - CGFloat(at)) * width)
            .animation(.studio(0.28), value: at)
            .animation(.studio(0.2), value: open)
        }
        .padding(.top, 40)
    }

    // MARK: Lists

    @ViewBuilder private func moreList(under item: TopBarItem, _ plan: TopBarPlan, below: CGFloat) -> some View {
        if isUnfolded(item) { panel(plan.more, here: .room(selection)).fixedSize().offset(y: below) }
    }

    /// Names only; the one with focus is white.
    private func panel(_ items: [TopBarItem], here: TopBarItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        return VStack(spacing: 0) {
            ForEach(items, id: \.self) { item in
                let lit = spot == .row(item)
                Button { choose(item) } label: {
                    Text(item.title)
                        .font(.studio(28, item == here ? .semibold : .medium)).lineLimit(1)
                        .foregroundStyle(lit ? theme.canvas : item == here ? theme.ink : theme.ink.opacity(0.72))
                        .padding(.horizontal, 24)
                        .frame(width: 296, height: 58, alignment: .leading)
                        .background(lit ? theme.ink : .clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(TopBarButtonStyle())
                .focused($spot, equals: .row(item))
                .accessibilityAddTraits(item == here ? .isSelected : [])
            }
        }
        .padding(12)
        .background { shape.fill(theme.elevated).shadow(color: .black.opacity(0.5), radius: 30, y: 24) }
        .transition(Studio.reduceMotion ? .identity : .opacity)
    }

    #if DEBUG
    /// `HARBOR_TOPBAR_OPEN`: `bar` gives the bar focus, a room's id (or `profile`) focuses that one, `more` opens More, `list`
    /// opens One word's list.
    private func debugOpen(_ plan: TopBarPlan) async {
        guard let what = TopBarDebug.shared.open else { return }
        try? await Task.sleep(for: .seconds(TopBarDebug.shared.delay))
        guard !Task.isCancelled else { return }
        TopBarDebug.shared.open = nil
        menu.focusMenu()
        try? await Task.sleep(for: .milliseconds(600))
        switch what {
        case "bar": break
        case "list": menu.list = .rooms
        case "more":
            if style != .one { spot = .item(.more); try? await Task.sleep(for: .milliseconds(400)) }
            menu.list = .more
        case "profile": spot = .item(.profile)
        default: if let room = RoomID(rawValue: what) { spot = .item(plan.item(for: room)) }
        }
    }
    #endif
}

/// The labels draw their own focus; a press only dips a little.
private struct TopBarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !Studio.reduceMotion ? 0.97 : 1)
            .animation(.studio(0.15), value: configuration.isPressed)
    }
}

// MARK: - Apple

/// The rooms in the system's tab menu. It holds ten tabs at most: the main rooms, and a More tab with a plain list of the rest.
struct AppleRooms: View {
    private static let moreTag = "more"

    let plan: TopBarPlan
    @Binding var selection: RoomID
    let content: (RoomID) -> AnyView
    /// A room opened from the list in More, without a stack of its own.
    let inMore: (RoomID) -> AnyView
    @State private var tab: String
    @State private var more: Navigator

    init(rooms: [RoomID], selection: Binding<RoomID>, content: @escaping (RoomID) -> AnyView, inMore: @escaping (RoomID) -> AnyView) {
        let plan = TopBarPlan(rooms)
        self.plan = plan
        _selection = selection
        self.content = content
        self.inMore = inMore
        let room = selection.wrappedValue
        let navigator = Navigator()
        if plan.others.contains(room) { navigator.push(Self.route(room, inMore)) }
        _more = State(initialValue: navigator)
        _tab = State(initialValue: plan.others.contains(room) ? Self.moreTag : room.rawValue)
    }

    var body: some View {
        TabView(selection: Binding(get: { tab }, set: { tag in
            tab = tag
            if let room = RoomID(rawValue: tag) { selection = room }
        })) {
            ForEach(plan.rooms) { room in
                Tab(value: room.rawValue, role: room == .search ? .search : nil) {
                    content(room)
                } label: {
                    if room == .search { Label(room.barTitle, systemImage: room.symbol) } else { Text(room.barTitle) }
                }
            }
            Tab(value: Self.moreTag) {
                RoomStack(navigator: more) { AppleMoreList(items: plan.more + [.profile], pick: pick) }
            } label: {
                Text("More")
            }
        }
        .onChange(of: selection) { _, room in open(room) }
        // Asked for a room that is the chosen one already, while the list in More is on screen.
        .onReceive(NotificationCenter.default.publisher(for: .harborOpenRoom)) { note in
            if let raw = note.object as? String, let room = RoomID(rawValue: raw) { open(room) }
        }
    }

    private static func route(_ room: RoomID, _ view: @escaping (RoomID) -> AnyView) -> Route {
        Route(id: "room:\(room.rawValue)") { view(room) }
    }

    private func open(_ room: RoomID) {
        if plan.rooms.contains(room) {
            tab = room.rawValue
        } else if plan.others.contains(room) {
            let route = Self.route(room, inMore)
            if more.path.first != route {
                more.popToRoot()
                more.push(route)
            }
            tab = Self.moreTag
        }
    }

    private func pick(_ item: TopBarItem) {
        switch item {
        case .room(let room):
            more.push(Self.route(room, inMore))
            selection = room
        case .together: more.push(TogetherRoutes.home())
        case .profile: openProfiles()
        case .more: break
        }
    }
}

/// More in the system's menu: names only, the one with focus white.
private struct AppleMoreList: View {
    let items: [TopBarItem]
    let pick: (TopBarItem) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items, id: \.self) { item in
                    Button(item.title) { pick(item) }.buttonStyle(RowStyle())
                }
            }
            .padding(.top, 30)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity)
            .focusSection()
        }
        .scrollClipDisabled()
    }

    private struct RowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

        struct Face: View {
            let configuration: Configuration
            @Environment(\.isFocused) private var focused
            @Environment(\.theme) private var theme

            var body: some View {
                configuration.label
                    .font(.studio(32, .medium)).lineLimit(1)
                    .foregroundStyle(focused ? theme.canvas : theme.ink.opacity(0.8))
                    .padding(.horizontal, 28)
                    .frame(width: 520, height: 70, alignment: .leading)
                    .background(focused ? theme.ink : .clear, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .animation(.studio(0.15), value: focused)
            }
        }
    }
}

// MARK: - Checks

#if DEBUG
/// For pictures and tests, without writing a setting: `HARBOR_MENU=left|top`, `HARBOR_TOPBAR=<style>`, and
/// `HARBOR_TOPBAR_OPEN` (`StudioTopBar.debugOpen`) after `HARBOR_TOPBAR_WAIT` seconds (8).
@MainActor @Observable
final class TopBarDebug {
    static let shared = TopBarDebug()
    var style: TopBarStyle?
    var position: MenuPosition?
    @ObservationIgnored var open: String?
    @ObservationIgnored let delay: Double

    private init() {
        let environment = ProcessInfo.processInfo.environment
        style = environment["HARBOR_TOPBAR"].flatMap { TopBarStyle(rawValue: $0) }
        position = environment["HARBOR_MENU"].flatMap { MenuPosition(rawValue: $0) }
        open = environment["HARBOR_TOPBAR_OPEN"]
        delay = environment["HARBOR_TOPBAR_WAIT"].flatMap { Double($0) } ?? 8
    }
}

/// `-debugTopBarTest YES`: the defaults, and which rooms go where. Prints "[TopBarTest] done: N passed, M failed".
@MainActor
enum TopBarSelfTest {
    @discardableResult
    static func run() -> Int {
        var passed = 0, failed = 0
        func check(_ ok: Bool, _ what: String) {
            if ok { passed += 1 } else { failed += 1; print("[TopBarTest] FAILED: \(what)") }
        }

        // The setting.
        check(SettingKey.topBarStyle.defaultValue == "icons", "Icons by default")
        check(TopBarStyle(stored: "") == .icons && TopBarStyle(stored: "pill") == .icons, "an unknown style is Icons")
        check(TopBarStyle.allCases.allSatisfy { TopBarStyle(stored: $0.rawValue) == $0 }, "known styles are kept")
        check(SettingKey.menuPosition.defaultValue == "left", "left by default")
        check(MenuPosition(stored: "") == .left && MenuPosition(stored: "sideways") == .left, "an unknown position is left")
        check(MenuPosition(stored: "left") == .left && MenuPosition(stored: "top") == .top, "a saved position stays")
        let defaults = UserDefaults.standard, profile = AppSettings.shared.activeProfileID
        let names = [SettingKey.menuPosition.name, SettingKey.topBarStyle.name].map { "harbor.p.\(profile).\($0)" }
        let before = names.map { defaults.object(forKey: $0) != nil }
        _ = (MenuPosition.current, TopBarStyle.current)
        check(names.map { defaults.object(forKey: $0) != nil } == before, "reading writes nothing")

        // The split between the bar and More.
        let all = TopBarPlan(RoomID.allCases)
        check(all.bar.map(\.title) == ["Search", "Home", "Movies", "TV", "Anime", "Manga", "Sports", "Live TV", "Library", "More", "Profile"], "bar: \(all.bar.map(\.title))")
        check(all.more.map(\.title) == ["Discover", "Books", "Collections", "Calendar", "Kids", "Video sites", "Addons", "Watch Together", "Settings"], "more: \(all.more.map(\.title))")
        func isWhole(_ visible: [RoomID]) -> Bool {
            let plan = TopBarPlan(visible)
            return (plan.rooms + plan.others).map(\.rawValue).sorted() == visible.map(\.rawValue).sorted()
        }
        check(isWhole(RoomID.allCases), "every room once")
        for hidden in RoomID.allCases { check(isWhole(RoomID.allCases.filter { $0 != hidden }), "without \(hidden.rawValue)") }
        check(isWhole(AppGates.visibleRooms), "the rooms of this profile")
        let few = TopBarPlan([.home, .settings])
        check(few.bar == [.room(.home), .more, .profile] && few.more == [.together, .room(.settings)], "only Home and Settings")
        check(TopBarPlan([]).more == [.together], "nothing visible")
        check(all.item(for: .movies) == .room(.movies) && all.item(for: .books) == .more && few.item(for: .movies) == .more, "where the current room is")
        let gone: [RoomID] = [.live, .sports, .discover, .books, .videos, .addons, .movies]
        let kids = TopBarPlan(RoomID.allCases.filter { !gone.contains($0) })
        check(gone.allSatisfy { !kids.bar.contains(.room($0)) && !kids.more.contains(.room($0)) }, "rooms a profile may not see")
        check(all.rooms.count + 1 <= 10, "the system's menu holds ten tabs")

        print("[TopBarTest] done: \(passed) passed, \(failed) failed")
        return failed
    }
}
#endif
