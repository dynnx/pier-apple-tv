import SwiftUI

/// "Your Home": a small map of the tiles. Select one to move, resize, change, rename or remove it; every edit counts at once.
struct HomeTileEditor: View {
    static func route() -> Route { Route(id: "home-tiles") { HomeTileEditor() } }

    private static let undoSteps = 40
    /// "Add tile" among the focusable things; tiles go by their id.
    private static let addButton = "add-tile"
    private enum Cover: Identifiable {
        case moving, renaming(HomeTile)
        var id: String { if case .renaming(let tile) = self { tile.id } else { "moving" } }
    }

    /// The normal Home as tiles, until the first edit makes it the viewer's own.
    @State private var start: [HomeTile] = []
    /// The order while a tile is being moved.
    @State private var draft: [HomeTile]?
    @State private var held: String?
    @State private var past: [[HomeTile]] = []
    @State private var cover: Cover?
    @State private var newName = ""
    /// The tile that gets focus when this page comes back.
    @State private var wanted: String?
    @FocusState private var focus: String?
    @Environment(\.navigate) private var navigate
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    private var isOwn: Bool { HomeTileStore.isOn || !HomeTileStore.tiles.isEmpty }
    private var tiles: [HomeTile] { draft ?? (isOwn ? HomeTileStore.tiles : start) }

    var body: some View {
        let tiles = tiles, rows = HomeTileModel.Rows()
        ScrollViewReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    StudioPageHeader(title: "Your Home", subtitle: tiles.isEmpty ? "Nothing here yet. Add your first tile." : "Select a tile to move or change it.")
                    bar(tiles)
                    HomeTileBoard {
                        ForEach(tiles) { tile in
                            button(tile, rows)
                                .layoutValue(key: HomeTileSpan.self, value: tile.size.columns)
                                .id(tile.id)
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
                .padding(.top, 60)
                .padding(.bottom, 120)
            }
            .onChange(of: draft) { if let held { withAnimation(.studio()) { page.scrollTo(held, anchor: .center) } } }
            .onAppear {
                HomeModel.shared.start()
                if isOwn { if !HomeTileStore.isOn { HomeTileStore.isOn = true; changed() } } else if start.isEmpty { start = HomeTileModel.seed() }
                if let id = wanted { refocus(id); wanted = nil }
            }
        }
        .fullScreenCover(item: $cover, onDismiss: {
            // Back can close the cover by itself: the tile then goes back where it was.
            if held != nil { cancel() }
            if let id = wanted { refocus(id); wanted = nil }
        }) { cover in
            Group {
                switch cover {
                case .moving: HomeTileMover(move: move, drop: drop, cancel: cancel)
                case .renaming(let tile): renameDialog(tile, rows)
                }
            }
            .presentationBackground(.clear)
        }
    }

    private func bar(_ tiles: [HomeTile]) -> some View {
        HStack(spacing: 16) {
            Button { navigate(HomeTilePicker.route(nil, on: tiles, pick: add)) } label: { Label("Add tile", systemImage: "plus") }
                .buttonStyle(.studio(.primary))
                .focused($focus, equals: Self.addButton)
                .disabled(tiles.count >= HomeTiles.max)
            Button("Add Source") { navigate(HomeAddSourceView.route(addSources)) }
            if !past.isEmpty { Button("Undo") { undo() } }
            if !tiles.isEmpty { Button("Clear all") { focus = Self.addButton; save([]) } }
            if HomeTileStore.isOn {
                Button("Use the normal Home") {
                    HomeTileStore.isOn = false
                    changed()
                    dismiss()
                }
            }
        }
        .buttonStyle(.studio(.secondary))
        .padding(.horizontal, Metrics.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    // MARK: A tile

    private func button(_ tile: HomeTile, _ rows: HomeTileModel.Rows) -> some View {
        let words = HomeTileWords(tile, rows), isHeld = held == tile.id, isLead = HomeTiles.leadBanner(tiles)?.id == tile.id
        return Menu {
            if tiles.count > 1 { Button { hold(tile) } label: { Label("Move", systemImage: "arrow.up.and.down.and.arrow.left.and.right") } }
            choices("Size", "rectangle.split.3x1", HomeTile.Size.allCases, chosen: tile.size, name: \.title) { size in edit(tile) { HomeTiles.resize($0, tile.id, size) } }
            if !tile.kind.looks.isEmpty {
                choices("Look", "paintbrush", tile.kind.looks, chosen: tile.look ?? .auto, name: \.title) { look in edit(tile) { HomeTiles.look($0, tile.id, look) } }
            }
            Button { navigate(HomeTilePicker.route(tile, on: tiles) { change(tile, $0) }) } label: { Label("Change", systemImage: "arrow.left.arrow.right") }
            if tile.kind.canRename {
                Button { newName = tile.name ?? ""; cover = .renaming(tile) } label: { Label("Rename", systemImage: "pencil") }
            }
            Button(role: .destructive) { remove(tile) } label: { Label("Remove", systemImage: "trash") }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(words.name).font(.studio(26, .medium)).foregroundStyle(words.isMissing ? theme.inkMuted : theme.ink).lineLimit(1)
                Text([words.kind, tile.look.map(\.title)].compactMap { $0 }.joined(separator: ", "))
                    .font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).lineLimit(1)
            }
            .padding(.horizontal, 26)
            .frame(maxWidth: .infinity, minHeight: isLead ? 170 : tile.kind == .banner ? 130 : 100, alignment: .leading)
            .background(isHeld ? theme.raised : theme.elevated)
        }
        .buttonStyle(StudioCardStyle(scale: 1.015))
        .overlay { if isHeld { RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous).strokeBorder(theme.ink, lineWidth: 4) } }
        .opacity(held == nil || isHeld ? 1 : 0.55)
        .focused($focus, equals: tile.id)
        .accessibilityLabel("\(words.name), \(words.kind), \(tile.size.title)")
    }

    private func choices<Value: Hashable>(_ title: String, _ symbol: String, _ all: [Value], chosen: Value, name: @escaping (Value) -> String,
                                          pick: @escaping (Value) -> Void) -> some View {
        Menu {
            ForEach(all, id: \.self) { value in
                Button { pick(value) } label: {
                    if value == chosen { Label(name(value), systemImage: "checkmark") } else { Text(name(value)) }
                }
            }
        } label: {
            Label(title, systemImage: symbol)
        }
    }

    private func renameDialog(_ tile: HomeTile, _ rows: HomeTileModel.Rows) -> some View {
        var plain = tile
        plain.name = nil
        let own = HomeTileWords(plain, rows).name
        func rename(_ name: String) {
            edit(tile) { HomeTiles.rename($0, tile.id, name) }
            cover = nil
        }
        return StudioDialog(title: "Rename", message: "Leave it empty for its own name.") {
            TextField(own, text: $newName).onSubmit { rename(newName) }.padding(.bottom, 12)
            HStack(spacing: 16) {
                Button("Save") { rename(newName) }.buttonStyle(.studio(.primary))
                if tile.name != nil { Button("Use \"\(own)\"") { rename("") }.buttonStyle(.studio(.secondary)) }
                Button("Cancel") { cover = nil }.buttonStyle(.studio(.quiet))
            }
        }
    }

    // MARK: Edits

    private func save(_ next: [HomeTile]) {
        let now = tiles
        guard next != now else { return }
        past = past.suffix(Self.undoSteps - 1) + [now]
        put(next)
    }

    /// Focus goes there once the page is on screen again: right after a menu, a dialog or another page it would not stay.
    private func refocus(_ id: String) {
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            focus = id
        }
    }

    private func put(_ next: [HomeTile]) {
        withAnimation(.studio()) { HomeTileStore.tiles = next; HomeTileStore.isOn = true }
        changed()
    }

    private func changed() {
        HomeModel.shared.layoutChanged()
        HomeModel.shared.refreshNewEpisodes()
    }

    private func edit(_ tile: HomeTile, _ make: ([HomeTile]) -> [HomeTile]) {
        save(make(tiles))
        wanted = cover == nil ? nil : tile.id
    }

    private func undo() {
        guard let last = past.popLast() else { return }
        // The button goes away with the last step.
        if past.isEmpty { focus = Self.addButton }
        put(last)
    }

    private func add(_ choice: HomeTile.Choice) {
        let next = HomeTiles.add(tiles, choice)
        wanted = next.id
        save(next.tiles)
    }

    private func addSources(_ added: [HomeSource]) {
        var next = tiles
        for source in added.reversed() {
            let choice = HomeTile.Choice(.row, source.rowID)
            if next.contains(where: { $0.choice == choice }) { continue }
            let made = HomeTiles.add(next, choice)
            next = made.tiles
            wanted = made.id ?? wanted
        }
        save(next)
    }

    private func change(_ tile: HomeTile, _ choice: HomeTile.Choice) {
        wanted = tile.id
        save(HomeTiles.swap(tiles, tile.id, choice))
    }

    private func remove(_ tile: HomeTile) {
        let list = tiles, at = list.firstIndex { $0.id == tile.id } ?? 0
        let next = HomeTiles.remove(list, tile.id)
        save(next)
        refocus(next.isEmpty ? Self.addButton : next[min(at, next.count - 1)].id)
    }

    // MARK: Moving

    private func hold(_ tile: HomeTile) {
        draft = tiles
        held = tile.id
        var plain = Transaction()
        plain.disablesAnimations = true
        withTransaction(plain) { cover = .moving }
    }

    private func move(_ direction: MoveCommandDirection) {
        guard let held, let draft else { return }
        withAnimation(.studio()) { self.draft = Self.moved(draft, held, direction) }
    }

    /// Left and right by one place; up and down to the line above or below, beside the tile that stands there.
    static func moved(_ tiles: [HomeTile], _ id: String, _ direction: MoveCommandDirection) -> [HomeTile] {
        guard let at = tiles.firstIndex(where: { $0.id == id }) else { return tiles }
        switch direction {
        case .left: return HomeTiles.move(tiles, id, to: at - 1)
        case .right: return HomeTiles.move(tiles, id, to: at + 1)
        default: break
        }
        let lines = HomeTiles.lines(tiles)
        guard let line = lines.firstIndex(where: { $0.contains { $0.id == id } }) else { return tiles }
        let next = direction == .up ? line - 1 : line + 1
        guard lines.indices.contains(next) else { return HomeTiles.move(tiles, id, to: direction == .up ? 0 : tiles.count - 1) }
        func starts(_ line: [HomeTile]) -> [(id: String, x: Int)] {
            var x = 0
            return line.map { tile in defer { x += tile.size.columns }; return (tile.id, x) }
        }
        let x = starts(lines[line]).first { $0.id == id }?.x ?? 0
        let beside = starts(lines[next]).min { abs($0.x - x) < abs($1.x - x) }
        return HomeTiles.move(tiles, id, to: tiles.firstIndex { $0.id == beside?.id } ?? at)
    }

    private func drop() {
        let next = draft, id = held
        draft = nil
        if let next { save(next) }
        letGo(id)
    }

    private func cancel() {
        let id = held
        withAnimation(.studio()) { draft = nil }
        letGo(id)
    }

    private func letGo(_ id: String?) {
        held = nil
        wanted = id
        var plain = Transaction()
        plain.disablesAnimations = true
        withTransaction(plain) { cover = nil }
    }
}

/// Takes the whole remote while a tile is held, so nothing else on the page or in the menu can get focus.
private struct HomeTileMover: View {
    let move: (MoveCommandDirection) -> Void
    let drop: () -> Void
    let cancel: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: drop) { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
            .buttonStyle(MangaBareButtonStyle())
            .onMoveCommand(perform: move)
            .onExitCommand(perform: cancel)
            .accessibilityLabel("Moving. Press Select to put it here.")
            .overlay(alignment: .bottom) {
                Text("Move the tile, then press Select. Back puts it back where it was.")
                    .font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.ink)
                    .padding(.horizontal, 36).padding(.vertical, 20)
                    .studioPanel(radius: 40)
                    .padding(.bottom, 50)
                    .accessibilityHidden(true)
            }
            .ignoresSafeArea()
    }
}

// MARK: - The map

private struct HomeTileSpan: LayoutValueKey { static let defaultValue = 12 }

/// Tiles on lines twelve wide, exactly as Home lays them out.
private struct HomeTileBoard: Layout {
    private static let gap: CGFloat = 18

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 1760
        return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let one = (width - 11 * Self.gap) / 12
        var out: [CGRect] = [], used = 0, y: CGFloat = 0, height: CGFloat = 0
        for view in subviews {
            let columns = view[HomeTileSpan.self]
            if used + columns > 12 { y += height + Self.gap; used = 0; height = 0 }
            let w = one * CGFloat(columns) + Self.gap * CGFloat(columns - 1)
            let h = view.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            out.append(CGRect(x: CGFloat(used) * (one + Self.gap), y: y, width: w, height: h))
            used += columns
            height = max(height, h)
        }
        return out
    }
}

// MARK: - Words

extension HomeTile.Size {
    var title: String {
        switch self {
        case .full: "Full width"
        case .half: "Half width"
        case .third: "A third of the width"
        }
    }
}

extension HomeTile.Look {
    var title: String {
        switch self {
        case .auto: "Usual look"
        case .slim: "Slim"
        case .posters: "Posters"
        case .wide: "Wide pictures"
        case .top10: "Top 10"
        }
    }
}

/// A tile in words: what it shows, and what kind of tile that is.
@MainActor
struct HomeTileWords {
    var name = "Not available right now"
    var kind = "Row"
    var isMissing = false

    init(_ tile: HomeTile, _ rows: HomeTileModel.Rows) {
        switch tile.kind {
        case .continue: name = "Continue Watching"
        case .streaming: name = "Streaming services"
        case .collections: name = "Collections"
        case .banner:
            kind = "Banner"
            if tile.source == HomeTiles.mix {
                name = "What you're watching, then picks"
            } else if tile.source == HomeTiles.picks {
                name = "Featured picks"
            } else if let row = rows.row(tile.source) { name = row.title } else { isMissing = true }
        case .page:
            kind = "Page"
            if let room = HomeTilePages.room(tile.source) { name = tile.name ?? room.title } else { isMissing = true }
        case .row:
            if let row = rows.row(tile.source) { name = tile.name ?? row.title } else { isMissing = true }
        }
    }
}

// MARK: - The picker

/// What a tile can show: rows, banners and pages, with a look at the titles of the selected one.
struct HomeTilePicker: View {
    static func route(_ tile: HomeTile?, on tiles: [HomeTile], pick: @escaping (HomeTile.Choice) -> Void) -> Route {
        Route(id: "home-tile-picker:\(tile?.id ?? "")") { HomeTilePicker(tile: tile, taken: Set(tiles.map(\.choice)), pick: pick) }
    }

    private enum Tab: String, CaseIterable { case rows = "Rows", banners = "Banners", pages = "Pages" }
    private struct Entry: Identifiable {
        let choice: HomeTile.Choice
        let title: String
        var detail: String?
        var id: HomeTile.Choice { choice }
    }
    private struct Section: Identifiable {
        let title: String?
        let entries: [Entry]
        var id: String { title ?? "" }
    }

    let tile: HomeTile?
    let taken: Set<HomeTile.Choice>
    let pick: (HomeTile.Choice) -> Void

    @State private var tab = Tab.rows
    @State private var shown: HomeTile.Choice?
    @FocusState private var focus: HomeTile.Choice?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    private static let previewSize = CGSize(width: 180, height: 270)

    var body: some View {
        let rows = HomeTileModel.Rows(), sections = sections(rows)
        VStack(alignment: .leading, spacing: 28) {
            StudioPageHeader(title: tile == nil ? "Add a tile" : "Change this tile")
            StudioTabs(options: Tab.allCases.map { ($0, $0.rawValue) }, selection: $tab)
            HStack(alignment: .top, spacing: 70) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 40) {
                        ForEach(sections) { section in
                            StudioGroup(section.title) {
                                ForEach(section.entries) { row($0) }
                            }
                        }
                        if sections.isEmpty { Text("Nothing found").font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 80)
                }
                .scrollClipDisabled(false)
                .frame(width: 900)
                .focusSection()
                .id(tab)
                preview(rows)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.gutter - 12)
        }
        .padding(.top, 60)
        .ignoresSafeArea(edges: .bottom)
        .onAppear {
            switch tile?.kind {
            case .banner: tab = .banners
            case .page: tab = .pages
            default: break
            }
        }
        .task(id: focus) {
            guard let focus else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            withAnimation(.studio()) { shown = focus }
            if let spec = rows.row(focus.source)?.spec { HomeTileModel.shared.request(spec) }
        }
    }

    private func row(_ entry: Entry) -> some View {
        Button {
            pick(entry.choice)
            dismiss()
        } label: {
            ListRowLabel(title: entry.title, detail: entry.detail,
                         value: entry.choice == tile?.choice ? "This tile" : taken.contains(entry.choice) ? "On your Home" : nil)
        }
        .buttonStyle(ListRowButtonStyle())
        .focused($focus, equals: entry.choice)
    }

    @ViewBuilder
    private func preview(_ rows: HomeTileModel.Rows) -> some View {
        if let shown, let spec = rows.row(shown.source)?.spec, shown.kind != .page {
            let items = HomeTileModel.shared.items[spec.id]
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.previewSize.width), spacing: 20), count: 4), alignment: .leading, spacing: 20) {
                if let items {
                    ForEach(Array(items.prefix(8).enumerated()), id: \.offset) { _, item in
                        StudioArt(title: item.title, image: ArtworkService.poster(for: item), fallback: item.poster, size: Self.previewSize)
                            .clipShape(RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
                    }
                } else {
                    ForEach(0..<8, id: \.self) { _ in StudioSkeleton().frame(width: Self.previewSize.width, height: Self.previewSize.height) }
                }
            }
            .frame(width: 4 * Self.previewSize.width + 60)
            .accessibilityHidden(true)
            .overlay(alignment: .topLeading) {
                if items?.isEmpty == true { Text("Nothing here yet").font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted) }
            }
        }
    }

    // MARK: What there is

    /// Rows made for this viewer lead the list, as on the Mac.
    private static func isPersonal(_ id: String) -> Bool { ["because-", "trakt-", "simkl-"].contains { id.hasPrefix($0) } }

    private func sections(_ rows: HomeTileModel.Rows) -> [Section] {
        func entries(_ kind: HomeTile.Kind, _ specs: [HomeRowSpec]) -> [Entry] {
            specs.compactMap { spec in rows.names.shared(spec.id).map { Entry(choice: .init(kind, $0), title: HomeTileRow.catalog(spec).title, detail: spec.subtitle) } }
        }
        let specs = HomeModel.shared.arrangedSpecs
        var out: [Section]
        switch tab {
        case .rows:
            let own = HomeModel.allowedOwnRows.map { Entry(choice: .init(.row, $0), title: HomeTileRow.own($0).title) }
            var first = [Entry(choice: .init(.continue), title: "Continue Watching")] + own + entries(.row, specs.filter { Self.isPersonal($0.id) })
            if !rows.services.isEmpty { first.append(Entry(choice: .init(.streaming), title: "Streaming services")) }
            if BrowseTMDB.hasKey { first.append(Entry(choice: .init(.collections), title: "Collections")) }
            out = [Section(title: nil, entries: first),
                   Section(title: "Added by you", entries: HomeSources.all.map { Entry(choice: .init(.row, $0.rowID), title: HomeTileRow.source($0).title) }),
                   Section(title: "Catalogs", entries: entries(.row, specs.filter { !Self.isPersonal($0.id) }))]
        case .banners:
            out = [Section(title: nil, entries: [Entry(choice: .init(.banner, HomeTiles.picks), title: "Featured picks"),
                                                 Entry(choice: .init(.banner, HomeTiles.mix), title: "What you're watching, then picks")]),
                   Section(title: "From a row", entries: entries(.banner, specs))]
        case .pages:
            out = [Section(title: nil, entries: HomeTilePages.all.map { Entry(choice: .init(.page, HomeTilePages.id($0)), title: $0.title) })]
        }
        return out.filter { !$0.entries.isEmpty }
    }
}
