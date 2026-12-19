import SwiftUI

extension Route {
    /// The viewer's own book, comic and audiobook servers.
    static var ownServers: Route { Route(id: "own-servers") { OwnServersView() } }
    static func ownServerForm(_ kind: OwnServerKind, changing server: OwnServer? = nil) -> Route {
        Route(id: "own-server-form:\(server?.id ?? kind.rawValue)") { OwnServerForm(kind: kind, server: server) }
    }
    /// What is on a server.
    static func ownServer(_ server: OwnServer) -> Route {
        server.kind == .audiobookshelf ? .audioLibrary(server) : .bookFolder(server, nil)
    }
}

/// Every own server: open, test, change, remove and add.
struct OwnServersView: View {
    @State private var settings = AppSettings.shared
    @State private var tests: [String: SettingsCheckOutcome] = [:]
    @State private var testing: Set<String> = []
    @State private var removing: OwnServer?
    @Environment(\.navigate) private var navigate

    var body: some View {
        let servers = settings[.ownServers]
        let target = removing
        SettingsPage(title: "Your servers", subtitle: "Books, comics and audiobooks from a server you run or have an account on.") {
            if !servers.isEmpty { group { serverRows(servers) } }
            SettingsHeading(servers.isEmpty ? "Connect a server" : "Connect another")
            group {
                ForEach(OwnServerKind.allCases) { kind in
                    SettingsLinkRow(symbol: kind.symbol, title: kind.name, detail: kind.about) { .ownServerForm(kind) }
                }
            }
            SettingsNote("Passwords and keys are kept in this Apple TV's Keychain. If your iPhone is linked, servers you add there show up here too, and nothing needs typing.")
        }
        .confirmsStep("Remove \(removing?.name ?? "this server")?", message: "Nothing on the server changes. Your place in its books stays on this Apple TV.",
                  isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            guard let server = target else { return }
            tests[server.id] = nil
            OwnServers.remove(server.id)
        }
    }

    /// Rows in one flat card in Studio, loose in the classic look.
    @ViewBuilder
    private func group<Rows: View>(@ViewBuilder _ rows: @escaping () -> Rows) -> some View {
        if Studio.on { StudioGroup { rows() } } else { rows() }
    }

    @ViewBuilder
    private func serverRows(_ servers: [OwnServer]) -> some View {
        ForEach(servers) { server in
            Menu {
                Button { navigate(.ownServer(server)) } label: { Label("Open", systemImage: "arrow.right.circle") }
                Button { test(server) } label: { Label("Test connection", systemImage: "antenna.radiowaves.left.and.right") }
                Button { navigate(.ownServerForm(server.kind, changing: server)) } label: { Label("Change", systemImage: "pencil") }
                Button(role: .destructive) { removing = server } label: { Label("Remove", systemImage: "trash") }
            } label: {
                ListRowLabel(symbol: server.kind.symbol, title: server.name,
                             detail: [server.kind.name, server.host, server.username.map { "signed in as \($0)" }].compactMap { $0 }.joined(separator: " · "),
                             value: testing.contains(server.id) ? "Testing…" : nil, showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle())
            if let outcome = tests[server.id] {
                SettingsOutcomeLine(outcome: outcome).padding(.horizontal, Studio.on ? 18 : 0).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func test(_ server: OwnServer) {
        guard testing.insert(server.id).inserted else { return }
        tests[server.id] = nil
        Task {
            do { tests[server.id] = .ok(try await OwnServers.test(server)) }
            catch { tests[server.id] = .failed(error.localizedDescription) }
            testing.remove(server.id)
        }
    }
}

/// Connects a server, or changes one.
struct OwnServerForm: View {
    let kind: OwnServerKind
    var server: OwnServer?
    @State private var draft: OwnServers.Draft
    @State private var usesKey: Bool
    @State private var work: Task<Void, Never>?
    @State private var outcome: SettingsCheckOutcome?
    @State private var isSaved = false
    @Environment(\.dismiss) private var dismiss

    init(kind: OwnServerKind, server: OwnServer? = nil) {
        self.kind = kind
        self.server = server
        _draft = State(initialValue: server.map(OwnServers.draft) ?? OwnServers.Draft(kind: kind))
        _usesKey = State(initialValue: server?.usesKey ?? false)
    }

    private var isReady: Bool {
        guard !draft.address.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return kind == .opds || server != nil || (usesKey ? !draft.key.isEmpty : !draft.username.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        SettingsPage(title: server == nil ? "Connect \(kind.name)" : "Change \(server!.name)", subtitle: kind.about + ".", width: 1100) {
            field("Address", "Address, e.g. \(kind.example)", $draft.address)
            if let name = kind.keyName {
                PickerRow(symbol: "key", title: "Sign in with", options: [false, true], selection: $usesKey) { $0 ? name : "User name and password" }
            }
            if usesKey, let name = kind.keyName {
                field(name, server == nil ? name : "\(name) (empty keeps the old one)", $draft.key, secure: true)
            } else {
                field("User name", kind == .opds ? "User name, if the feed asks for one" : "User name", $draft.username)
                field("Password", server == nil ? "Password" : "Password (empty keeps the old one)", $draft.password, secure: true)
            }
            field("Name", "Name for this server (optional)", $draft.name)
            Button(work != nil ? "Connecting…" : isSaved ? "Done" : server == nil ? "Connect" : "Save") { isSaved ? dismiss() : connect() }
                .buttonStyle(HarborButtonStyle(.primary))
                .disabled(work == nil && !isReady)
                .padding(.top, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            if let outcome { SettingsOutcomeLine(outcome: outcome) }
            SettingsNote(note)
        }
        .onChange(of: draft) { _, _ in isSaved = false }
        .onDisappear { work?.cancel() }
    }

    private var note: String {
        switch kind {
        case .opds: return "The feed address is in the settings of your book server, often called OPDS. Pier reads EPUB books and CBZ comics from it."
        case .komga: return "On a home network, the address without a port is enough. An API key is made in Komga under your account."
        case .kavita: return "On a home network, the address without a port is enough. The API key is in Kavita under your account. Opening books needs the download permission."
        case .audiobookshelf: return "On a home network, the address without a port is enough. Your place is shared with the Audiobookshelf app."
        }
    }

    private func field(_ label: String, _ placeholder: String, _ text: Binding<String>, secure: Bool = false) -> some View {
        PhoneTextField(title: placeholder, text: text, prompt: "\(kind.name): \(label.lowercased())", isSecure: secure)
    }

    private func connect() {
        guard work == nil else { return }
        outcome = nil
        var sent = draft
        if usesKey { sent.username = ""; sent.password = "" } else { sent.key = "" }
        work = Task {
            do {
                let found = try await OwnServers.check(sent, changing: server?.id)
                try Task.checkCancellation()
                try OwnServers.save(found.server, secret: found.secret)
                outcome = .ok(found.message)
                isSaved = true
            } catch {
                if !Task.isCancelled { outcome = .failed(error.localizedDescription) }
            }
            work = nil
        }
    }
}
