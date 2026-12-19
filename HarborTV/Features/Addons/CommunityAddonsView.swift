import Observation
import SwiftUI

extension Route {
    /// The public lists of add-ons for other apps. A kind keeps the page to that kind.
    static func communityAddons(_ kind: CommunityKind? = nil) -> Route {
        Route(id: "community-addons:\(kind?.rawValue ?? "all")") { CommunityAddonsView(only: kind) }
    }
}

extension CommunityKind {
    var title: String {
        switch self {
        case .video: "Films and shows"
        case .anime: "Anime"
        case .manga: "Manga"
        case .comics: "Comics"
        case .books: "Books"
        case .sites: "Video sites"
        }
    }
}

/// Which languages are shown. Without a choice: English, the device's own and those that cover several.
enum CommunityLanguage: Hashable {
    case usual, all, one(String)

    static let own: Set<String> = Set(["en", "multi", "all", Locale.current.language.languageCode?.identifier.lowercased() ?? "en"])

    var title: String {
        switch self {
        case .usual: Self.own.count > 3 ? "\(MangaLanguage.name(Locale.current.language.languageCode?.identifier ?? "en")) and English" : "English"
        case .all: "All languages"
        case .one(let code): Self.name(code)
        }
    }
    static func name(_ code: String) -> String { code == "multi" || code == "all" ? "Multiple languages" : MangaLanguage.name(code) }

    /// What names no language is kept: its list doesn't say, which is no reason to hide it.
    func holds(_ addon: CommunityAddon) -> Bool {
        switch self {
        case .usual: addon.languages.isEmpty || addon.languages.contains { Self.own.contains($0) || Self.own.contains(String($0.prefix(2))) && $0.dropFirst(2).hasPrefix("-") }
        case .all, .one: true
        }
    }
}

/// What the viewer looks for. The Addons room keeps one, so switching panes keeps the place.
struct CommunityWish: Hashable {
    var text = ""
    var kind: CommunityKind?
    var language = CommunityLanguage.usual
}

/// What this profile has added, by the names the lists know it under.
@MainActor
struct CommunityHeld {
    enum State: Equatable { case none, added, needsSetup }
    private var manga: [String: Bool] = [:], foreign: [String: Bool] = [:], sites: Set<String> = []

    init() {
        for item in MangaExtensions.installed { manga[item.id] = item.needsSetup }
        for item in ForeignAddons.installed { foreign[item.entry.format + "|" + item.entry.id] = ForeignAddons.needsSetup(item) }
        for site in VideoSites.added { sites.formUnion([site.id, site.address]) }
    }

    func state(_ addon: CommunityAddon) -> State {
        if addon.isVideoSite { return sites.contains(addon.address) || sites.contains(addon.entryId) ? .added : .none }
        guard let waits = addon.isSeanimeManga ? manga[addon.entryId] : foreign[addon.format + "|" + addon.entryId] else { return .none }
        return waits ? .needsSetup : .added
    }
}

extension CommunityAddon {
    var isVideoSite: Bool { format == "grayjay" }
    var isSeanimeManga: Bool { format == "seanime-manga" }

    /// What it covers, in one line under its name.
    var about: String {
        let names = languages.prefix(3).map(CommunityLanguage.name) + (languages.count > 3 ? ["\(languages.count - 3) more"] : [])
        return [kinds.map(\.title).joined(separator: ", "), names.joined(separator: ", "), family, adult ? "18+" : nil, author.map { "by " + $0 }, site]
            .compactMap { $0?.nilIfEmpty }.joined(separator: " · ")
    }

    /// The page with its settings and the way to remove it.
    @MainActor var settings: Route? {
        if isVideoSite { return VideoSites.added.first { $0.address == address || $0.id == entryId }.map { .videoSiteSettings($0.id) } }
        if isSeanimeManga { return .mangaExtension(entryId) }
        return ForeignAddons.installed.first { $0.entry.format == format && $0.entry.id == entryId }.map { .foreignAddon($0.id) }
    }
}

/// Adds one add-on from a list, the way its link would.
@MainActor
@Observable
final class CommunityInstaller {
    private(set) var busy: Set<String> = []
    private(set) var errors: [String: String] = [:]
    /// The add-on the viewer is asked about.
    var asking: CommunityAddon?
    /// A video site has its own question, with everything it may contact.
    var offer: ForeignSite.Offer?

    func add(_ addon: CommunityAddon) {
        guard !busy.contains(addon.id) else { return }
        errors[addon.id] = nil
        if addon.isVideoSite { run(addon) } else { asking = addon }
    }

    func run(_ addon: CommunityAddon) {
        guard !MangaExtensions.isBlocked, busy.insert(addon.id).inserted else { return }
        Task {
            do { try await install(addon) } catch { errors[addon.id] = error.localizedDescription }
            busy.remove(addon.id)
        }
    }

    private func install(_ addon: CommunityAddon) async throws {
        let gone = ForeignError(message: "It isn't at its usual address any more.")
        if addon.isVideoSite {
            guard case .offer(let found) = try await VideoSites.sites.look(addon.address, installed: VideoSites.added) else { throw gone }
            offer = found
            return
        }
        if addon.isSeanimeManga {
            guard let found = try await MangaExtensions.lookUp(addon.address).first(where: { $0.id == addon.entryId }) else { throw gone }
            try await MangaExtensions.install(found)
            return hold(addon, as: MangaExtensions.prefix + found.id)
        }
        guard let entry = CommunityLists.shared.entry(addon) else { throw gone }
        if let problem = entry.problem { throw ForeignError(message: problem) }
        try await ForeignAddons.add(entry, from: addon.listAddress)
        if let item = ForeignAddons.addon(entry.key), item.kind == .manga { hold(addon, as: item.mangaSource.id) }
    }

    /// A list can say more about a source than the source itself, so "Holds" starts as the list has it.
    private func hold(_ addon: CommunityAddon, as source: String) {
        if addon.kinds.contains(.comics) { Comics.set(addon.kinds.contains(.manga) ? .both : .comics, for: source) }
    }
}

/// The rows of the community lists for a wish, with what did not answer under them.
struct CommunityAddonsSection: View {
    @Binding var wish: CommunityWish
    /// How many rows at first. "Show more" lets the list run on.
    var short = 12
    /// Tells the page what was found, or nil while that isn't known yet.
    var onFound: (Int?) -> Void = { _ in }

    private struct Ask: Hashable { var wish: CommunityWish, adult: Bool, total: Int }

    @State private var lists = CommunityLists.shared
    @State private var installer = CommunityInstaller()
    @State private var rows: [CommunityAddon] = []
    @State private var limit = 0
    @State private var shown: Ask?
    @FocusState private var focus: String?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let ask = Ask(wish: wish, adult: ParentalGate.includeAdult, total: lists.addons.count)
        let held = CommunityHeld(), count = max(limit, short)
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 24) {
                Text("Made by other people, not by Pier.").font(.harborCaption).foregroundStyle(theme.inkMuted)
                Spacer(minLength: 20)
                languages
            }
            .focusSection()
            if rows.isEmpty, lists.loading || shown == nil {
                ProgressView().frame(maxWidth: .infinity).padding(40)
            }
            LazyVStack(alignment: .leading, spacing: Studio.on ? 4 : 14) {
                ForEach(rows.prefix(count)) { addon in
                    CommunityAddonRow(addon: addon, held: held.state(addon), isBusy: installer.busy.contains(addon.id), error: installer.errors[addon.id]) {
                        // Never switched off while it works: a button that stops taking focus sends the viewer elsewhere.
                        if held.state(addon) == .none { installer.add(addon) } else if let page = addon.settings { navigate(page) }
                    }
                    .focused($focus, equals: addon.id)
                    .onAppear { if limit > 0, rows.count > limit, rows.prefix(limit).suffix(6).contains(where: { $0.id == addon.id }) { limit += 40 } }
                }
            }
            .focusSection()
            if limit == 0, rows.count > short {
                Button("Show more (\((rows.count - short).formatted()))") {
                    let next = rows[short].id
                    limit = short + 40
                    // The button goes away, so the first new row takes over.
                    Task { focus = next }
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            }
            let failed = lists.failed(for: wish.kind.map { [$0] } ?? CommunityKind.allCases)
            if !failed.isEmpty, !lists.loading {
                HStack(spacing: 20) {
                    Text("\(failed.formatted(.list(type: .and))) did not answer.").font(.harborCaption).foregroundStyle(theme.inkMuted)
                    Button("Try again") { Task { await lists.load(force: true) } }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
                }
                .focusSection()
            }
        }
        .environment(\.studioGrouped, true)
        .frame(maxWidth: 1500, alignment: .leading)
        .padding(.horizontal, Metrics.gutter)
        .task { await lists.load() }
        .task(id: ask) {
            if shown != nil, shown?.wish.text != ask.wish.text { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            if shown?.wish != ask.wish { limit = 0 }
            let code: String? = if case .one(let code) = ask.wish.language { code } else { nil }
            rows = lists.search(ask.wish.text, kind: ask.wish.kind, language: code, adult: ask.adult).filter(ask.wish.language.holds)
            shown = ask
            onFound(rows.isEmpty && lists.loading ? nil : rows.count)
        }
        .onChange(of: lists.loading) { _, loading in if !loading { onFound(rows.count) } }
        .readingDialog("Add \(installer.asking?.name ?? "this")?", isPresented: Binding(get: { installer.asking != nil }, set: { if !$0 { installer.asking = nil } }),
                       message: "It comes from \(installer.asking.map(Self.host) ?? "")\n\nExtensions are small programs made by other people, and Pier hasn't checked these. Only continue if you trust where it came from.",
                       choices: [ReadingChoice(title: "Add") { [addon = installer.asking] in if let addon { installer.run(addon) } }, ReadingChoice(title: "Cancel", role: .cancel)])
        .fullScreenCover(item: $installer.offer) { VideoSiteOfferView(offer: $0).environment(\.theme, theme) }
    }

    /// Who keeps it: on GitHub that is the account, not the host.
    private static func host(_ addon: CommunityAddon) -> String {
        guard let url = URL(string: addon.address), let host = url.host else { return addon.address }
        return host == "raw.githubusercontent.com" ? (["github.com"] + url.pathComponents.dropFirst().prefix(2)).joined(separator: "/") : host
    }

    @ViewBuilder private var languages: some View {
        let codes = lists.languages(kind: wish.kind)
        if codes.count > 1 {
            let options: [CommunityLanguage] = [.usual, .all] + codes.sorted { CommunityLanguage.name($0) < CommunityLanguage.name($1) }.map { .one($0) }
            Menu {
                ForEach(options, id: \.self) { option in
                    Button { wish.language = option } label: {
                        if option == wish.language { Label(option.title, systemImage: "checkmark") } else { Text(option.title) }
                    }
                }
            } label: { Text(wish.language.title) }
                .buttonStyle(ChipButtonStyle())
                .accessibilityLabel("Language")
                .accessibilityValue(wish.language.title)
        }
    }
}

private struct CommunityAddonRow: View {
    let addon: CommunityAddon
    let held: CommunityHeld.State
    let isBusy: Bool
    let error: String?
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: action) {
                HStack(spacing: 22) {
                    MangaExtensionIcon(url: addon.icon?.absoluteString)
                    ListRowLabel(title: addon.name, detail: addon.about, value: isBusy ? "Adding…" : held == .none ? "Add" : held == .needsSetup ? "Set up" : "Added")
                }
            }
            .buttonStyle(ListRowButtonStyle())
            if let error { SettingsOutcomeLine(outcome: .failed(error)) }
        }
    }
}

/// The kinds as chips. `nil` is every kind.
struct CommunityKindChips: View {
    @Binding var kind: CommunityKind?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                Chip(title: "All", selected: kind == nil) { kind = nil }
                ForEach(CommunityKind.allCases, id: \.self) { one in Chip(title: one.title, selected: kind == one) { kind = one } }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 14)
        }
        .scrollClipDisabled()
        .padding(.vertical, -14)
        .focusSection()
    }
}

/// The lists on a page of their own, opened from Extensions and from the places that want one kind.
struct CommunityAddonsView: View {
    let only: CommunityKind?
    @State private var wish: CommunityWish
    @State private var found: Int?
    @Environment(\.navigate) private var navigate

    init(only: CommunityKind?) {
        self.only = only
        _wish = State(initialValue: CommunityWish(kind: only))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                RoomTitle(title: only.map { "Community: \($0.title.lowercased())" } ?? "Community extensions")
                if MangaExtensions.isBlocked {
                    StatusView(symbol: "lock", title: "Extensions are off in a kid profile", message: "Pier can't check what they show.")
                } else {
                    HStack(spacing: 24) {
                        PhoneTextField(title: "Name, site, author or language", text: $wish.text, prompt: "Search the community lists")
                        Button("Add from a link") { navigate(.mangaExtensions) }.buttonStyle(HarborButtonStyle(.secondary))
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                    if only == nil { CommunityKindChips(kind: $wish.kind) }
                    CommunityAddonsSection(wish: $wish) { found = $0 }
                    if found == 0 {
                        Text(wish.language == .usual ? "Nothing found in \(wish.language.title). Try all languages." : "Nothing found.")
                            .font(.harborLabel).foregroundStyle(.secondary).padding(.horizontal, Metrics.gutter)
                    }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
    }
}
