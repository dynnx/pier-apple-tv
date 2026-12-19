import SwiftUI

/// Manage manga sources: MangaDex, extensions, Suwayomi servers, languages, and reader defaults.
struct MangaSourcesView: View {
    @State private var settings = AppSettings.shared
    @State private var address = ""
    @State private var name = ""
    @State private var username = ""
    @State private var password = ""
    @State private var connecting = false
    @State private var message: String?
    @State private var failed = false
    @State private var serverInfo: [String: String] = [:]
    @State private var availableLanguages: [String] = []
    @State private var community: [MangaCommunitySource] = []
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var servers: [MangaServerConfig] { settings[.mangaServers] }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 44) {
                RoomTitle(title: "Sources", subtitle: "Where chapters and comics come from. The page of a manga shows which of these have it.")
                builtIn
                if !servers.isEmpty { serverList }
                addForm
                if !community.isEmpty { communityList }
                chapterSection
                if !servers.isEmpty { languageSection }
                readerSection
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task(id: servers) { await refresh() }
    }

    // MARK: Sources

    private var builtIn: some View {
        ReadingGroup(title: "Sources") {
            HStack(spacing: 16) {
                Button { navigate(.mangaSource(.mangaDex)) } label: {
                    ListRowLabel(symbol: MangaSource.mangaDex.symbol, title: "MangaDex", detail: "mangadex.org · chapters by fan groups, in many languages", showsChevron: true)
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(!settings[.mangaUsesMangaDex])
                Button(settings[.mangaUsesMangaDex] ? "Turn off" : "Turn on") {
                    settings[.mangaUsesMangaDex].toggle()
                    MangaCatalog.sourcesChanged()
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .padding(.trailing, Studio.on ? 16 : 0)
            }
            HStack(spacing: 16) {
                Button { navigate(.mangaSource(.freeComics)) } label: {
                    ListRowLabel(symbol: MangaSource.freeComics.symbol, title: MangaSource.freeComics.name, detail: MangaSource.freeComics.detail, showsChevron: true)
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(!settings[.mangaUsesFreeComics])
                Button(settings[.mangaUsesFreeComics] ? "Turn off" : "Turn on") {
                    settings[.mangaUsesFreeComics].toggle()
                    MangaCatalog.sourcesChanged()
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .padding(.trailing, Studio.on ? 16 : 0)
            }
            let count = MangaExtensions.installed.count + ForeignAddons.installed.filter { $0.kind == .manga }.count
            Button { navigate(.mangaExtensions) } label: {
                ListRowLabel(symbol: "puzzlepiece.extension", title: "Extensions", detail: "Manga sources made for Seanime, Mangayomi and Aidoku",
                             value: count == 0 ? "Add" : "\(count) added", showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle())
            if !MangaExtensions.isBlocked {
                Button { navigate(.communityAddons(settings[.readingSide] == .comics ? .comics : .manga)) } label: {
                    ListRowLabel(symbol: "magnifyingglass", title: "Community extensions", detail: "Manga and comics sites, from public lists", showsChevron: true)
                }
                .buttonStyle(ListRowButtonStyle())
            }
            let own = settings[.ownServers].filter { $0.kind != .audiobookshelf }.count
            Button { navigate(.ownServers) } label: {
                ListRowLabel(symbol: "books.vertical", title: "Your servers", detail: "Comics and books from Komga, Kavita or an OPDS feed",
                             value: own == 0 ? "Add" : "\(own) added", showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle())
        }
    }

    private var chapterSection: some View {
        ReadingGroup(title: "Chapters") {
            PickerRow(symbol: "globe", title: "Chapter language", detail: "English is used where a source has nothing in yours.",
                      options: MangaLanguage.chapterLanguages,
                      selection: Binding(get: { settings[.mangaChapterLanguage] }, set: { settings[.mangaChapterLanguage] = $0; MangaCatalog.sourcesChanged() })) { MangaLanguage.name($0) }
            ToggleRow(symbol: "arrow.down.circle", title: "Smaller MangaDex pages", detail: "Loads compressed pages to save data.", isOn: settings.binding(.mangaDataSaver))
        }
    }

    // MARK: Servers

    private var serverList: some View {
        ReadingGroup(title: "Suwayomi servers") {
            ForEach(servers) { server in
                HStack(spacing: 16) {
                    Button { navigate(.mangaSource(MangaSource(id: server.id, name: server.name, kind: .suwayomi, detail: server.baseURL))) } label: {
                        ListRowLabel(symbol: "server.rack", title: server.name,
                                     detail: server.baseURL + (server.username.isEmpty ? "" : " · signed in as \(server.username)"),
                                     value: serverInfo[server.id] ?? "Checking…")
                    }
                    .buttonStyle(ListRowButtonStyle())
                    Button(role: .destructive) { MangaCatalog.removeServer(id: server.id) } label: { Label("Remove", systemImage: "trash") }
                        .buttonStyle(HarborButtonStyle(.destructive, compact: true))
                        .padding(.trailing, Studio.on ? 16 : 0)
                }
            }
        }
    }

    private var addForm: some View {
        section(servers.isEmpty ? "Connect a Suwayomi server" : "Connect another server") {
            Text("A free app you run on a computer or NAS, with the extensions you install in its web interface.")
                .font(.harborCaption).foregroundStyle(theme.inkMuted)
            TextField("Address, e.g. 192.168.1.20:4567", text: $address)
                .textContentType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
            TextField("Name (optional)", text: $name)
            HStack(spacing: 20) {
                TextField("Username (if the server asks)", text: $username)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                SecureField("Password", text: $password)
            }
            HStack(spacing: 24) {
                Button { Task { await connect() } } label: { Label(connecting ? "Connecting…" : "Connect", systemImage: "link") }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .disabled(connecting || address.trimmingCharacters(in: .whitespaces).isEmpty)
                if let message {
                    Text(message).font(.harborCaption).foregroundStyle(failed ? theme.danger : theme.inkMuted).lineLimit(2)
                }
            }
            Text("A plain address uses http, which is normal on a home network. The password is kept in this profile's settings on this Apple TV.")
                .font(Studio.on ? .harborCaption : .harborTiny).foregroundStyle(theme.readingQuiet)
        }
    }

    private var communityList: some View {
        ReadingGroup(title: "Community servers") {
            ForEach(community) { source in
                let added = servers.contains { $0.baseURL == MangaCatalog.normalize(source.baseUrl ?? "")?.base }
                Button {
                    address = source.baseUrl ?? ""
                    name = source.name
                    Task { await connect() }
                } label: {
                    ListRowLabel(symbol: "globe", title: source.name, detail: source.note ?? source.baseUrl,
                                 value: added ? "Connected" : "Connect", checked: added)
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(added || connecting)
            }
        }
    }

    // MARK: Languages

    private var languageSection: some View {
        let selected = settings[.mangaLanguages]
        let all = selected.isEmpty || selected.contains(MangaLanguage.all)
        return VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: "Server languages", subtitle: "Which of your servers' extensions and chapters to show")
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    Chip(title: "All languages", selected: all) { setLanguages([MangaLanguage.all]) }
                    ForEach(availableLanguages, id: \.self) { code in
                        Chip(title: MangaLanguage.name(code), selected: !all && selected.contains { $0.lowercased() == code }) { toggle(code) }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .padding(.vertical, -20)
        }
        .focusSection()
    }

    private func toggle(_ code: String) {
        var list = settings[.mangaLanguages].filter { $0 != MangaLanguage.all }.map { $0.lowercased() }
        if let index = list.firstIndex(of: code) { list.remove(at: index) } else { list.append(code) }
        setLanguages(list.isEmpty ? [MangaLanguage.all] : list)
    }

    private func setLanguages(_ list: [String]) {
        settings[.mangaLanguages] = list
        NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
    }

    // MARK: Reader

    private var readerSection: some View {
        ReadingGroup(title: "Reader") {
            ToggleRow(symbol: "wand.and.stars", title: "Automatic layout", detail: "Webtoons scroll and manga turns pages. A layout you pick while reading is kept for that title.",
                      isOn: settings.binding(.mangaAutoLayout))
            PickerRow(symbol: "book", title: "Usual page layout", options: MangaReaderMode.allCases, selection: settings.binding(.mangaReaderMode)) { $0.title }
            ToggleRow(symbol: "arrow.left", title: "Right-to-left pages", detail: "For manga. Comics open left to right, whatever this says.",
                      isOn: settings.binding(.mangaReaderRTL))
            ToggleRow(symbol: "rectangle.split.2x1", title: "Keep wide pages alone in double-page layout",
                      detail: "Pairs only two portrait pages, so printed spreads are not split.", isOn: settings.binding(.mangaSmartSpreads))
            ToggleRow(symbol: "forward.end", title: "Open the next chapter automatically", isOn: settings.binding(.mangaAutoNextChapter))
            ToggleRow(symbol: "arrow.triangle.2.circlepath", title: "Sync progress to the server",
                      detail: "Saves the last page and read chapters on your Suwayomi server.", isOn: settings.binding(.mangaSyncProgress))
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

    // MARK: Work

    private func connect() async {
        connecting = true
        failed = false
        message = "Contacting the server…"
        defer { connecting = false }
        do {
            let server = try await MangaCatalog.addServer(url: address, name: name, username: username, password: password)
            message = "Connected to \(server.name)."
            address = ""; name = ""; username = ""; password = ""
        } catch {
            failed = true
            message = (error as? MangaError)?.errorDescription ?? "Could not reach that address. Check that the server is running and on the same network."
        }
    }

    private func check(_ server: MangaServerConfig) async {
        serverInfo[server.id] = "Checking…"
        let provider = MangaCatalog.provider(server)
        do {
            let about = try await provider.probe()
            let count = try await provider.sources(refresh: true).count
            serverInfo[server.id] = "\(about) · \(count) extension\(count == 1 ? "" : "s")"
        } catch {
            serverInfo[server.id] = "Not reachable"
        }
    }

    private func refresh() async {
        if community.isEmpty { community = await MangaCatalog.communityServers() }
        var languages = Set<String>()
        for server in servers {
            await check(server)
            let sources = (try? await MangaCatalog.provider(server).sources()) ?? []
            languages.formUnion(sources.map { $0.lang.lowercased() }.filter { !$0.isEmpty && $0 != "localsourcelang" && $0 != "all" && $0 != "multi" })
        }
        availableLanguages = languages.sorted { MangaLanguage.name($0) < MangaLanguage.name($1) }
    }
}
