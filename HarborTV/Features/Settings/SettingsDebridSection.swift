import SwiftUI

/// Debrid services and the remote streaming server: what turns torrent results into something an Apple TV can play.
struct SettingsDebridSection: View {
    @Environment(\.theme) private var theme
    private var settings: AppSettings { .shared }

    private static let order: [DebridService] = [.realDebrid, .allDebrid, .premiumize, .debridLink, .torBox]

    var body: some View {
        let accounts = DebridAccounts.shared
        SettingsStack {
            Text("A debrid service downloads torrents on its own servers and hands Pier a normal video link. Videos start faster, and other people in a torrent don't see your internet address.")
                .font(Studio.on ? .studio(Studio.labelSize) : .harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                .settingsBlock()

            SettingsHeading("Services")
            ForEach(Self.order) { service in
                let status = accounts.status(for: service)
                SettingsLinkRow(symbol: symbol(for: status), title: service.name, detail: detail(for: status), value: value(for: status)) {
                    SettingsDebridSection.spec(for: service).route
                }
            }
            if accounts.configured.count > 1 {
                SettingsNote("With several services connected, the one that already has the file is used first.")
            }

            SettingsHeading("Streaming server")
            SettingsLinkRow(symbol: "server.rack", title: "Remote streaming server",
                            detail: "A Stremio streaming server on your network can play torrents without debrid",
                            value: SettingsDebridSection.serverSpec.rowValue) { SettingsDebridSection.serverSpec.route }

            SettingsHeading("Torrents")
            if !settings[.streamTorrentsDisabled] {
                ToggleRow(symbol: "arrow.down.circle", title: "Play torrents on this Apple TV",
                          detail: "Used when no debrid service or streaming server has the video. " + TorrentEngine.notice,
                          isOn: settings.binding(.torrentEngine))
                if settings[.torrentEngine] {
                    PickerRow(symbol: "internaldrive", title: "Space for torrents", detail: "Freed when you close the player. Longer videos play too.",
                              options: TorrentEngine.cacheChoices, selection: settings.binding(.torrentCacheMB)) {
                        $0 < 1024 ? "\($0) MB" : "\($0 / 1024) GB"
                    }
                }
            }
            ToggleRow(symbol: "nosign", title: "Never play torrents", detail: "Hides torrents that no debrid service can play",
                      isOn: settings.binding(.streamTorrentsDisabled))
        }
        .task { await accounts.validateAll() }
    }

    private func symbol(for status: DebridAccounts.Status) -> String {
        switch status {
        case .valid(let account): return account.premium ? "checkmark.seal.fill" : "exclamationmark.circle"
        case .invalid: return "exclamationmark.triangle.fill"
        case .notConfigured: return "bolt.horizontal.circle"
        case .unchecked, .checking: return "bolt.horizontal.circle.fill"
        }
    }

    private func detail(for status: DebridAccounts.Status) -> String? {
        switch status {
        case .valid(let account):
            let who = account.username?.nilIfEmpty ?? account.email?.nilIfEmpty
            if let days = account.daysLeft, account.premium { return [who, "\(days) days left"].compactMap { $0 }.joined(separator: " · ") }
            return who
        case .invalid(let failure): return failure.errorDescription
        default: return nil
        }
    }

    private func value(for status: DebridAccounts.Status) -> String {
        switch status {
        case .valid(let account):
            guard account.premium else { return "Free account" }
            guard let until = account.premiumUntil else { return "Premium" }
            return "Premium until \(until.formatted(date: .abbreviated, time: .omitted))"
        case .invalid: return "Needs attention"
        default: return status.summary
        }
    }

    static func keyPage(_ service: DebridService) -> String {
        switch service {
        case .realDebrid: return "https://real-debrid.com/apitoken"
        case .torBox: return "https://torbox.app/settings"
        case .allDebrid: return "https://alldebrid.com/apikeys/"
        case .premiumize: return "https://www.premiumize.me/account"
        case .debridLink: return "https://debrid-link.com/webapp/apikey"
        }
    }

    @MainActor
    static func spec(for service: DebridService) -> SettingsValueSpec {
        SettingsValueSpec(
            id: "debrid-\(service.rawValue)", title: service.name,
            blurb: "Type the API key from your \(service.name) account. Pier checks it and shows when the subscription ends.",
            steps: ["Sign in to \(service.name) on a phone or computer.", "Open the page shown here and copy the API key.", "Type it on the left and choose Save and test."],
            link: keyPage(service),
            current: { DebridAccounts.shared.key(for: service) },
            save: { DebridAccounts.shared.setKey($0, for: service) },
            check: { _ in
                switch await DebridAccounts.shared.validate(service: service) {
                case .valid(let account):
                    let who = account.username?.nilIfEmpty.map { "Signed in as \($0). " } ?? ""
                    return account.premium ? .ok(who + DebridAccounts.Status.valid(account).summary + ".")
                                           : .failed(who + "This is a free account: streaming needs premium.")
                case .invalid(let failure): return .failed(failure.errorDescription ?? "\(service.name) rejected the key.")
                case .notConfigured: return .failed("No key is saved.")
                case .unchecked, .checking: return .failed("Could not check the account. Try again.")
                }
            })
    }

    @MainActor
    static var serverSpec: SettingsValueSpec {
        SettingsValueSpec(
            id: "stream-server", title: "Remote streaming server",
            blurb: "The address of a Stremio streaming server running on a computer at home. Pier sends torrents to it and plays what it streams back.",
            steps: ["Run Stremio or stremio-service on a computer that stays on.", "Find that computer's address on your network.", "Type it with the port, usually 11470."],
            fieldLabel: "Address", placeholder: "http://192.168.1.10:11470", isSecret: false,
            current: { AppSettings.shared[.streamRemoteServerURL] },
            save: { value in
                var address = value.trimmingCharacters(in: .whitespacesAndNewlines)
                while address.hasSuffix("/") { address.removeLast() }
                if !address.isEmpty, !address.contains("://") { address = "http://" + address }
                AppSettings.shared[.streamRemoteServerURL] = address
                NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
            },
            check: { _ in
                let saved = AppSettings.shared[.streamRemoteServerURL]
                return await StreamingServer(base: saved).isReachable()
                    ? .ok("The streaming server answered at \(saved).")
                    : .failed("Nothing answered at \(saved). Check the address, the port and that the server is running.")
            })
    }
}
