import SwiftUI

extension Route {
    static var mangaExtensions: Route { Route(id: "manga-extensions") { MangaExtensionsView() } }
    static func mangaExtension(_ id: String) -> Route { Route(id: "manga-extension:\(id)") { MangaExtensionDetail(id: id) } }
    static func foreignAddon(_ id: String) -> Route { Route(id: "foreign-addon:\(id)") { ForeignAddonDetail(id: id) } }
    static func mangaSource(_ source: MangaSource) -> Route {
        // A feed is folders all the way down, so it opens as what it is.
        if source.kind == .ownServer(.opds), let server = OwnServers.server(source.id) { return .bookFolder(server, nil) }
        return Route(id: "manga-source:\(source.id)") { MangaSourceBrowseView(source: source) }
    }
}

/// Where a link to extensions waits: first for a yes to its address, then for the viewer to choose from what is there.
/// Links come from this Apple TV or from the phone.
@MainActor
@Observable
final class ExtensionInbox {
    static let shared = ExtensionInbox()
    /// The address the viewer is asked about. Nothing is read from it before they agree.
    var asking: String?
    private(set) var address: String?
    private(set) var manga: [MangaExtensionManifest] = []
    private(set) var others: [ForeignEntry] = []
    private(set) var sites: [ForeignSite.Entry] = []
    /// A video site the viewer is asked about, with what it may do.
    var site: ForeignSite.Offer?
    private(set) var isLooking = false
    private(set) var failure: String?

    var isEmpty: Bool { manga.isEmpty && others.isEmpty && sites.isEmpty }

    @discardableResult
    func offer(_ link: String) async -> Bool {
        failure = nil
        guard let found = await ForeignAddons.formats.address(link) else { failure = "That isn't a web address."; return false }
        // A video site is shown with its address and all it may do before anything of it is added, so one question is enough.
        if link.lowercased().contains("grayjay:") || found.lowercased().hasSuffix("config.json") {
            Task { if await !openSite(found) { asking = found } }
        } else { asking = found }
        return true
    }

    /// Shows the video site at an address. False when there is something else there.
    private func openSite(_ address: String, text: String? = nil) async -> Bool {
        guard !isLooking || text != nil else { return true }
        if text == nil { isLooking = true }
        defer { if text == nil { isLooking = false } }
        do {
            switch try await VideoSites.sites.look(address, text: text, installed: VideoSites.added) {
            case .offer(let offer): site = offer
            case .list(let list): (self.address, sites) = (address, list)
            }
            return true
        } catch {
            if error.localizedDescription == ForeignSites.notOne { return false }
            failure = error.localizedDescription
            return true
        }
    }
    /// A site the paired iPhone has: it waits here until the viewer looks at it.
    func hold(_ entry: ForeignSite.Entry) {
        if !sites.contains(where: { $0.id == entry.id }) { sites.append(entry) }
    }
    func open(_ entry: ForeignSite.Entry) async throws {
        if case .offer(let offer) = try await VideoSites.sites.look(entry.address, installed: VideoSites.added) { site = offer }
        else { throw ForeignError(message: ForeignSites.notOne) }
    }

    func read(_ link: String) async {
        guard !isLooking else { return }
        isLooking = true
        defer { isLooking = false }
        (address, manga, others, sites, failure) = (nil, [], [], [], nil)
        do {
            let found = try await ForeignAddons.formats.lookUp(link, web: ForeignAddons.webForLinks)
            var manga = (try? await MangaExtensions.lookUp(found.text)) ?? []
            if manga.count == 1, manga[0].manifestURI?.nilIfEmpty == nil { manga[0].manifestURI = found.address }
            (address, self.manga, others) = (found.address, manga, found.entries.sorted { $0.problem == nil && $1.problem != nil })
            if isEmpty, await openSite(found.address, text: found.text) { return }
            if isEmpty { failure = "There is nothing at that link that Pier can run." }
        } catch { failure = error.localizedDescription }
    }
}

extension ForeignEntry {
    /// What it adds, in a word or two.
    var brings: String {
        switch kind {
        case .manga: return "Manga"
        case .novels: return "Novels"
        default: return format == "seanime-torrent" ? "Anime torrents" : animeOnly ? "Anime" : "Films and shows"
        }
    }
    /// Lists give languages as codes or in words.
    var languageName: String? {
        lang.prefix(3).map { $0.count <= 3 || $0.contains("-") || $0.contains("_") ? MangaLanguage.name($0.replacingOccurrences(of: "_", with: "-")) : $0 }
            .joined(separator: ", ").nilIfEmpty
    }
    var about: String {
        [brings, languageName, author?.nilIfEmpty.map { "by " + $0 }, version.nilIfEmpty.map { "v" + $0 }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Added extensions, the recommended ones, and adding more from a link.
struct MangaExtensionsView: View {
    @State private var link = ""
    @State private var search = ""
    @State private var isChecking = false
    @State private var busy: Set<String> = []
    @State private var errors: [String: String] = [:]
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var inbox: ExtensionInbox { .shared }
    private var picks: MangaRecommendations { .shared }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 44) {
                RoomTitle(title: "Extensions", subtitle: "Sources for films, anime, manga, novels and video sites, made by other people for other apps. Each runs on its own: it can load web pages, but it can't see your accounts or your home network.")
                if MangaExtensions.isBlocked {
                    StatusView(symbol: "lock", title: "Extensions are off in a kid profile", message: "Pier can't check what they show.")
                } else {
                    if !MangaExtensions.installed.isEmpty || !ForeignAddons.installed.isEmpty || !VideoSites.added.isEmpty { installed }
                    community
                    add
                    if !inbox.isEmpty { results }
                    if !picks.missing.isEmpty { recommended }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task { await MangaExtensions.checkForUpdates(); await ForeignAddons.checkForUpdates(); await VideoSites.checkForUpdates() }
        .fullScreenCover(item: Binding(get: { MangaExtensions.isBlocked ? nil : inbox.site }, set: { inbox.site = $0 })) { VideoSiteOfferView(offer: $0).environment(\.theme, theme) }
        .readingDialog("Look for extensions at this address?", isPresented: Binding(get: { inbox.asking != nil && !MangaExtensions.isBlocked }, set: { if !$0 { inbox.asking = nil } }),
                       message: "\(inbox.asking ?? "")\n\nExtensions are small programs made by other people, and Pier hasn't checked these. Only continue if you trust where the link came from. You choose what is added next.",
                       choices: [ReadingChoice(title: "Continue") { [asking = inbox.asking] in
                           guard let asking else { return }
                           search = ""
                           Task { await inbox.read(asking) }
                       }, ReadingChoice(title: "Cancel", role: .cancel)])
    }

    private var community: some View {
        ReadingGroup(title: "Find more") {
            Button { navigate(.communityAddons()) } label: {
                ListRowLabel(symbol: "magnifyingglass", title: "Community extensions", detail: "Films, anime, manga, comics, books and video sites", showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle())
        }
    }

    // MARK: Added

    private var installed: some View {
        ReadingGroup(title: "Added") {
            ForEach(MangaExtensions.installed) { item in
                line(item.id, update: item.update != nil, { try await MangaExtensions.install(item.manifest) }) {
                    Button { navigate(.mangaExtension(item.id)) } label: {
                        row(item.manifest.icon, item.manifest.name, item.needsSetup ? "Needs setting up" : !item.isEnabled ? "Off" : about(item.manifest), chevron: true)
                    }
                }
            }
            ForEach(ForeignAddons.installed) { item in
                line(item.id, update: item.update != nil, { try await ForeignAddons.update(item.id) }) {
                    Button { navigate(.foreignAddon(item.id)) } label: {
                        row(item.entry.icon, item.entry.name, ForeignAddons.needsSetup(item) ? "Needs setting up" : !item.isOn ? "Off" : item.isPaused ? "Paused: it failed three times in a row" : item.entry.about, chevron: true)
                    }
                }
            }
            ForEach(VideoSites.added) { site in
                line(site.id, update: site.update != nil, { inbox.site = try await VideoSites.update(site.id) }) {
                    Button { navigate(.videoSiteSettings(site.id)) } label: {
                        row(site.icon, site.name, site.isOn ? "Video site, in the Video sites room · v\(site.version)" : "Off", chevron: true)
                    }
                }
            }
            Button {
                isChecking = true
                Task { await MangaExtensions.checkForUpdates(force: true); await ForeignAddons.checkForUpdates(force: true); await VideoSites.checkForUpdates(force: true); isChecking = false }
            } label: { ListRowLabel(symbol: "arrow.clockwise", title: isChecking ? "Checking…" : "Check for updates") }
                .buttonStyle(ListRowButtonStyle()).disabled(isChecking)
        }
    }

    @ViewBuilder
    private func line<B: View>(_ id: String, update: Bool, _ work: @escaping () async throws -> Void, @ViewBuilder button: () -> B) -> some View {
        HStack(spacing: 16) {
            button().buttonStyle(ListRowButtonStyle())
            if update {
                Button(busy.contains(id) ? "Updating…" : "Update") { run(id, work) }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true)).disabled(busy.contains(id))
                    .padding(.trailing, Studio.on ? 16 : 0)
            }
        }
        problem(errors[id])
    }

    private var recommended: some View {
        ReadingGroup(title: "Recommended for manga",
                     note: "The community extensions that worked best when tried for Pier. They load chapters from unofficial sites, which can change or go down.") {
            ForEach(picks.missing) { pick in
                Button { Task { await picks.add(pick) } } label: {
                    HStack(spacing: 22) {
                        MangaExtensionIcon(url: pick.icon)
                        ListRowLabel(title: pick.name, detail: "\(pick.pitch) \(pick.languages).", value: picks.adding.contains(pick.id) ? "Adding…" : "Add")
                    }
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(picks.adding.contains(pick.id))
                problem(picks.failures[pick.id])
            }
        }
    }

    // MARK: Adding

    private var add: some View {
        section("Add from a link") {
            PhoneTextField(title: "https://example.com/extensions.json", text: $link, prompt: "Link to an extension or a list") { _ in look() }
                .onSubmit(look)
            HStack(spacing: 24) {
                Button(inbox.isLooking ? "Looking…" : "Continue", action: look)
                    .buttonStyle(HarborButtonStyle(.primary))
                    .disabled(inbox.isLooking || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Text("One extension or a list of them, made for Pier (books), Seanime, Nuvio, Sora, Mangayomi, Aidoku, LNReader or Grayjay. Nothing is added until you choose it.")
                    .font(.harborCaption).foregroundStyle(theme.readingQuiet)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
            problem(inbox.failure)
        }
    }

    private func matches(_ parts: String?...) -> Bool {
        let words = search.split(separator: " ")
        let text = parts.compactMap { $0 }.joined(separator: " ")
        return words.allSatisfy { text.localizedStandardContains($0) }
    }

    private var results: some View {
        let shown = inbox.others.filter { ParentalGate.includeAdult || !$0.nsfw }, hidden = inbox.others.count - shown.count
        let manga = inbox.manga.filter { matches($0.name, $0.languageName, "Manga") }
        let others = shown.filter { matches($0.name, $0.languageName, $0.brings) }
        let sites = inbox.sites.filter { matches($0.name, $0.about, "Video site") }
        let count = inbox.manga.count + shown.count + inbox.sites.count
        return section(count == 1 ? "Found one extension" : "Found \(count) extensions") {
            if let address = inbox.address { Text("From \(address)").font(.harborCaption).foregroundStyle(theme.readingQuiet).lineLimit(2) }
            if count > 12 { PhoneTextField(title: "Search by name, language or kind", text: $search, prompt: "Search the extensions") }
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(manga) { manifest in
                    let held = MangaExtensions.installed.first { $0.id == manifest.id }
                    Button {
                        if held == nil { run(manifest.id) { try await MangaExtensions.install(manifest) } } else { navigate(.mangaExtension(manifest.id)) }
                    } label: {
                        row(manifest.icon, manifest.name, ["Manga · " + about(manifest), manifest.description?.nilIfEmpty].compactMap { $0 }.joined(separator: ". "),
                            value: busy.contains(manifest.id) ? "Adding…" : held == nil ? "Add" : held?.needsSetup == true ? "Set up" : "Added")
                    }
                    .buttonStyle(ListRowButtonStyle())
                    .disabled(busy.contains(manifest.id))
                    problem(errors[manifest.id])
                }
                ForEach(others, id: \.key) { entry in
                    let held = ForeignAddons.addon(entry.key)
                    Button {
                        if held == nil { run(entry.key) { try await ForeignAddons.add(entry, from: inbox.address) } } else { navigate(.foreignAddon(entry.key)) }
                    } label: {
                        row(entry.icon, entry.name, entry.problem.map { entry.about + ". " + $0 } ?? entry.about,
                            value: entry.problem != nil ? "Can't run" : busy.contains(entry.key) ? "Adding…" : held == nil ? "Add" : held.map(ForeignAddons.needsSetup) == true ? "Set up" : "Added")
                    }
                    .buttonStyle(ListRowButtonStyle())
                    .disabled(busy.contains(entry.key) || entry.problem != nil)
                    problem(errors[entry.key])
                }
                ForEach(sites) { entry in
                    Button { run(entry.id) { try await inbox.open(entry) } } label: {
                        row(entry.icon, entry.name, ["Video site", entry.about?.nilIfEmpty].compactMap { $0 }.joined(separator: " · "), value: busy.contains(entry.id) ? "Looking…" : "Look")
                    }
                    .buttonStyle(ListRowButtonStyle())
                    .disabled(busy.contains(entry.id))
                    problem(errors[entry.id])
                }
            }
            if manga.isEmpty, others.isEmpty, sites.isEmpty, count > 0 { Text("No extension matches your search.").font(.harborCaption).foregroundStyle(theme.inkMuted) }
            if hidden > 0 {
                Text(hidden == 1 ? "One adult extension is hidden." : "\(hidden) adult extensions are hidden.").font(.harborCaption).foregroundStyle(theme.readingQuiet)
            }
        }
    }

    @ViewBuilder private func problem(_ text: String?) -> some View {
        if let text { SettingsOutcomeLine(outcome: .failed(text)) }
    }

    private func about(_ manifest: MangaExtensionManifest) -> String {
        [manifest.author?.nilIfEmpty.map { "by " + $0 }, manifest.languageName, manifest.version.nilIfEmpty.map { "v" + $0 }].compactMap { $0 }.joined(separator: " · ")
    }

    private func row(_ icon: String?, _ name: String, _ detail: String, value: String? = nil, chevron: Bool = false) -> some View {
        HStack(spacing: 22) {
            MangaExtensionIcon(url: icon)
            ListRowLabel(title: name, detail: detail, value: value, showsChevron: chevron)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.harborRowTitle).foregroundStyle(theme.ink)
            content()
        }
        .frame(maxWidth: 1300, alignment: .leading)
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private func look() {
        guard !inbox.isLooking, !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { await inbox.offer(link) }
    }

    private func run(_ id: String, _ work: @escaping () async throws -> Void) {
        guard busy.insert(id).inserted else { return }
        errors[id] = nil
        Task {
            do { try await work() } catch { errors[id] = error.localizedDescription }
            busy.remove(id)
        }
    }
}

struct MangaExtensionIcon: View {
    let url: String?
    @Environment(\.theme) private var theme

    var body: some View {
        RemoteImage(url: url.flatMap(URL.init(string:)), maxPixel: 128, contentMode: .fit) {
            Image(systemName: "puzzlepiece.extension").font(.system(size: 26)).foregroundStyle(theme.inkMuted)
        }
        .frame(width: 56, height: 56)
        .background(theme.elevated)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Rows on an extension's page: one card in Studio, loose rows in the classic look.
private struct ExtensionRows<Rows: View>: View {
    var isSettings = false
    @ViewBuilder var rows: () -> Rows
    @Environment(\.theme) private var theme
    private let warning = "These are given to the extension, so only enter what its author asks for."

    var body: some View {
        if Studio.on {
            StudioGroup(isSettings ? "Settings" : nil, footer: isSettings ? warning : nil, rows: rows)
        } else {
            if isSettings {
                Text("Settings").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.top, 20)
                Text(warning).font(.harborCaption).foregroundStyle(theme.inkSubtle)
            }
            rows()
        }
    }
}

/// A text setting with its name above it.
private struct ExtensionField<Field: View>: View {
    let label: String
    @ViewBuilder var field: () -> Field
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            VStack(alignment: .leading, spacing: 10) { name; field() }.padding(.horizontal, 24).padding(.vertical, 18)
        } else {
            name
            field()
        }
    }
    private var name: some View { Text(label).font(.harborCaption).foregroundStyle(theme.inkMuted) }
}

/// One extension: who made it, its own settings, and removal.
struct MangaExtensionDetail: View {
    let id: String
    @State private var values: [String: String] = [:]
    @State private var confirmRemove = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        if let item = MangaExtensions.installed.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: Studio.on ? 28 : 16) {
                    HStack(spacing: 24) {
                        MangaExtensionIcon(url: item.manifest.icon)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.manifest.name).font(.harborTitle).foregroundStyle(theme.ink)
                            Text("by \(item.manifest.author?.nilIfEmpty ?? "an unknown author") · v\(item.manifest.version)").font(.harborCaption).foregroundStyle(theme.inkMuted)
                        }
                    }
                    ForEach([item.manifest.description, item.manifest.notes].compactMap { $0?.nilIfEmpty }, id: \.self) {
                        Text($0).font(.harborLabel).foregroundStyle(theme.inkMuted)
                    }
                    ExtensionRows {
                        ToggleRow(symbol: "power", title: "Use this extension", isOn: Binding(get: { item.isEnabled }, set: { MangaExtensions.setEnabled(id, $0) }))
                        MangaHoldsRow(sourceID: item.sourceID)
                    }
                    if let fields = item.manifest.userConfig?.fields, !fields.isEmpty {
                        ExtensionRows(isSettings: true) { ForEach(fields) { field($0) } }
                        Button("Save settings") { MangaExtensions.setValues(id, values) }
                            .buttonStyle(HarborButtonStyle(.primary)).disabled(values == item.preferences)
                    }
                    ExtensionRows {
                        if let site = item.manifest.website, site.hasPrefix("http") {
                            Button { navigate(.webLink(item.manifest.name, "Scan this with your phone to open the extension's website.", url: site)) } label: {
                                ListRowLabel(symbol: "qrcode", title: "Website", showsChevron: true)
                            }
                            .buttonStyle(ListRowButtonStyle())
                        }
                        Button { confirmRemove = true } label: {
                            ListRowLabel(symbol: "trash", title: "Remove extension", detail: "The titles you follow and your reading history stay.")
                        }
                        .buttonStyle(ListRowButtonStyle())
                    }
                }
                .frame(maxWidth: 1200, alignment: .leading)
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { if values.isEmpty { values = item.preferences } }
            .readingDialog("Remove \(item.manifest.name)?", isPresented: $confirmRemove,
                           choices: [ReadingChoice(title: "Remove", role: .destructive) { dismiss(); MangaExtensions.remove(id) }, ReadingChoice(title: "Cancel", role: .cancel)])
        }
    }

    @ViewBuilder
    private func field(_ field: MangaExtensionManifest.Field) -> some View {
        let value = Binding(get: { values[field.name] ?? field.default }, set: { values[field.name] = $0 })
        switch field.type {
        case "switch":
            ToggleRow(title: field.label, isOn: Binding(get: { value.wrappedValue == "true" }, set: { value.wrappedValue = $0 ? "true" : "false" }))
        case "select":
            PickerRow(title: field.label, options: field.options.map(\.value), selection: value) { code in
                field.options.first { $0.value == code }?.label ?? (code.isEmpty ? "Choose" : code)
            }
        default:
            ExtensionField(label: field.label) {
                PhoneTextField(title: field.default.isEmpty ? "Not set" : field.default, text: value, prompt: field.label)
            }
        }
    }
}

/// One extension from another app: whether it works, its own settings, updating and removal.
struct ForeignAddonDetail: View {
    let id: String
    @State private var values: [String: ForeignJSON] = [:]
    @State private var confirmRemove = false
    @State private var isUpdating = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        if let item = ForeignAddons.addon(id) {
            ScrollView {
                VStack(alignment: .leading, spacing: Studio.on ? 28 : 16) {
                    HStack(spacing: 24) {
                        MangaExtensionIcon(url: item.entry.icon)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.entry.name).font(.harborTitle).foregroundStyle(theme.ink)
                            Text(item.entry.about).font(.harborCaption).foregroundStyle(theme.inkMuted)
                        }
                    }
                    if let text = item.entry.description?.nilIfEmpty { Text(text).font(.harborLabel).foregroundStyle(theme.inkMuted) }
                    if item.entry.format == "seanime-torrent" {
                        Text("It finds torrents. They play through your debrid account, or on this Apple TV without one.").font(.harborLabel).foregroundStyle(theme.inkMuted)
                    }
                    if let problem = item.lastProblem { SettingsOutcomeLine(outcome: .failed("Last problem: " + problem)) }
                    ExtensionRows {
                        if item.isPaused {
                            Button { ForeignAddons.tryAgain(id) } label: {
                                ListRowLabel(symbol: "play.circle", title: "Try again", detail: "It is paused, because it failed three times in a row.")
                            }
                            .buttonStyle(ListRowButtonStyle())
                        }
                        ToggleRow(symbol: "power", title: "Use this extension", isOn: Binding(get: { item.isOn }, set: { ForeignAddons.setOn(id, $0) }))
                        if item.kind == .manga { MangaHoldsRow(sourceID: item.mangaSource.id) }
                        if let version = item.update {
                            Button(action: update) { ListRowLabel(symbol: "arrow.down.circle", title: isUpdating ? "Updating…" : "Update to v\(version)") }
                                .buttonStyle(ListRowButtonStyle()).disabled(isUpdating)
                        }
                    }
                    if let failure { SettingsOutcomeLine(outcome: .failed(failure)) }
                    if !item.fields.isEmpty {
                        ExtensionRows(isSettings: true) { ForEach(item.fields) { field($0) } }
                        Button("Save settings") { ForeignAddons.setValues(id, values) }
                            .buttonStyle(HarborButtonStyle(.primary)).disabled(values == ForeignAddons.values(item))
                    }
                    if let list = item.home { Text("Added from \(list)").font(.harborCaption).foregroundStyle(theme.readingQuiet).padding(.top, 20) }
                    ExtensionRows {
                        Button { confirmRemove = true } label: {
                            ListRowLabel(symbol: "trash", title: "Remove extension", detail: "What you follow, your history and your place stay.")
                        }
                        .buttonStyle(ListRowButtonStyle())
                    }
                }
                .frame(maxWidth: 1200, alignment: .leading)
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { if values.isEmpty { values = ForeignAddons.values(item) } }
            .readingDialog("Remove \(item.entry.name)?", isPresented: $confirmRemove,
                           choices: [ReadingChoice(title: "Remove", role: .destructive) { dismiss(); ForeignAddons.remove(id) }, ReadingChoice(title: "Cancel", role: .cancel)])
        }
    }

    private func update() {
        isUpdating = true
        failure = nil
        Task {
            do { try await ForeignAddons.update(id) } catch { failure = error.localizedDescription }
            if let item = ForeignAddons.addon(id) { values = ForeignAddons.values(item).merging(values) { $1 } }
            isUpdating = false
        }
    }

    @ViewBuilder
    private func field(_ field: ForeignField) -> some View {
        let value = values[field.key] ?? field.defaultValue
        let text = Binding(get: { (values[field.key] ?? field.defaultValue).text ?? "" }, set: { values[field.key] = .string($0) })
        switch field.type {
        case .toggle:
            ToggleRow(title: field.label, detail: field.description, isOn: Binding(get: { value.isTrue }, set: { values[field.key] = .bool($0) }))
        case .select:
            PickerRow(title: field.label, options: (field.options ?? []).map(\.value), selection: text) { code in
                field.options?.first { $0.value == code }?.label ?? (code.isEmpty ? "Choose" : code)
            }
        case .text:
            ExtensionField(label: [field.label, field.description].compactMap { $0 }.joined(separator: ". ")) {
                PhoneTextField(title: field.defaultValue.text ?? "Not set", text: text, prompt: field.label, isSecure: field.isSecret)
            }
        }
    }
}

/// "Want these?" in the Manga room, until the recommended sources are added or turned down.
struct MangaRecommendedCard: View {
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    private var picks: MangaRecommendations { .shared }

    var body: some View {
        let missing = picks.missing
        if !MangaExtensions.isBlocked, !picks.isDismissed, !missing.isEmpty {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Add recommended sources?").font(.harborRowTitle).foregroundStyle(theme.ink)
                    Text("These community extensions had the most complete and fastest chapters of the ones tried for Pier.")
                        .font(.harborLabel).foregroundStyle(theme.inkMuted)
                }
                HStack(alignment: .top, spacing: 40) {
                    ForEach(missing) { pick in
                        HStack(alignment: .top, spacing: 18) {
                            MangaExtensionIcon(url: pick.icon)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pick.name).font(.harborLabel).foregroundStyle(theme.ink)
                                Text(pick.pitch).font(.harborCaption).foregroundStyle(theme.inkMuted)
                                Text(picks.failures[pick.id] ?? pick.languages).font(.harborTiny)
                                    .foregroundStyle(picks.failures[pick.id] == nil ? theme.readingQuiet : theme.danger)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                HStack(spacing: 20) {
                    Button(picks.adding.isEmpty ? (missing.count == 1 ? "Add" : "Add all \(missing.count)") : "Adding…") { Task { await picks.addAll() } }
                        .buttonStyle(HarborButtonStyle(Studio.on ? .secondary : .primary, compact: true))
                        .disabled(!picks.adding.isEmpty)
                    Button("Choose") { navigate(.mangaExtensions) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    Button("Not now") { picks.isDismissed = true }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
                }
                .focusSection()
            }
            .padding(36)
            .background(theme.surface.opacity(Studio.on ? 1 : 0.8), in: RoundedRectangle(cornerRadius: Studio.on ? Studio.groupRadius : 26, style: .continuous))
            .padding(.horizontal, Metrics.gutter)
            .focusSection()
        }
    }
}

/// One source's own lists: MangaDex's sections and genres, or a Suwayomi server's extensions and categories.
struct MangaSourceBrowseView: View {
    let source: MangaSource
    @State private var tags: [MangaTag] = []
    @State private var selected: MangaTag?
    @State private var items: [MangaSummary] = []
    @State private var page = 0
    @State private var canPage = false
    @State private var isLoading = false
    @State private var error: String?
    @State private var attempt = 0
    @State private var loaded: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                RoomTitle(title: source.name, subtitle: selected?.name ?? "Popular")
                if !tags.isEmpty { chips }
                if !items.isEmpty {
                    MangaGrid(items: items.map(MangaItem.title)) { item in
                        if canPage, !isLoading, items.suffix(8).contains(where: { MangaItem.title($0).id == item.id }) { Task { await load(page + 1) } }
                    }
                    if isLoading { ProgressView().frame(maxWidth: .infinity).padding(40) }
                } else if let error {
                    StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: error, actionTitle: "Try again") { attempt += 1 }
                } else if isLoading || loaded == nil {
                    RowSkeleton()
                } else {
                    StatusView(symbol: "books.vertical", title: "Nothing here yet", message: "This source has no titles to show in your reading language.")
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task { if tags.isEmpty { tags = await MangaCatalog.tags(source).filter { $0.id != popularTag } } }
        .task(id: "\(selected?.id ?? "")#\(attempt)") {
            let key = "\(selected?.id ?? "")#\(attempt)"
            guard loaded != key else { return }
            items = []
            error = nil
            await load(1)
            if !Task.isCancelled { loaded = key }
        }
    }

    /// MangaDex pages its popular list; a server merges its extensions into one.
    private var popularTag: String? {
        switch source.kind {
        case .mangaDex: return MangaID.qualify(source.id, "md:popular")
        case .ownServer, .freeComics: return MangaID.qualify(source.id, "")
        case .foreign: return MangaID.qualify(source.id, ForeignMangaProvider.popular)
        default: return nil
        }
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                Chip(title: "Popular", symbol: Studio.on ? nil : "flame", selected: selected == nil) { selected = nil }
                ForEach(tags) { tag in
                    Chip(title: tag.name, symbol: tag.group == "Categories" && !Studio.on ? "folder" : nil, selected: selected == tag) { selected = tag }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 14)
        }
        .scrollClipDisabled()
        .padding(.vertical, -14)
        .focusSection()
    }

    private func load(_ number: Int) async {
        let tag = selected?.id
        isLoading = true
        defer { if tag == selected?.id { isLoading = false } }
        do {
            let next: MangaCatalog.Page
            if let id = tag ?? popularTag { next = try await MangaCatalog.browse(tag: id, page: number) }
            else { next = .init(items: try await MangaCatalog.popular(source), hasNext: false) }
            guard tag == selected?.id, !Task.isCancelled else { return }
            let held = Set(items.map(\.id)), fresh = next.items.filter { !held.contains($0.id) }
            items += fresh
            page = number
            canPage = next.hasNext && !fresh.isEmpty
        } catch {
            guard tag == selected?.id, !Task.isCancelled else { return }
            if items.isEmpty { self.error = error.localizedDescription } else { canPage = false }
        }
    }
}
