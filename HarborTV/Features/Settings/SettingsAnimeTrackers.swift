import SwiftUI

// AniList and MyAnimeList: the rows shown in the integrations section and the two connect screens.
// Neither service has a device-code sign in, so the TV shows a QR code to the service's authorize page and the
// viewer enters the token (AniList) or code (MyAnimeList) it hands back with the system keyboard.

/// The optional "own API client" values, typed once.
@MainActor
enum SettingsAnimeTrackerSpecs {
    static var aniListClient: SettingsValueSpec {
        SettingsValueSpec(id: "anilist-client", title: "AniList client ID",
                          blurb: "Optional. Pier signs in with a built-in AniList client. Enter the ID of a client you created to use that one instead.",
                          steps: [
                              "Open anilist.co on a phone or computer, go to Settings, then Developer, and create a client.",
                              "Set its redirect URL to https://anilist.co/api/v2/oauth/pin",
                              "Type the client's ID here.",
                          ],
                          link: "https://anilist.co/settings/developer", fieldLabel: "Client ID", placeholder: "Numbers only",
                          isSecret: false, current: { AppSettings.shared[.aniListClientID] },
                          save: { AppSettings.shared[.aniListClientID] = $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    static var malClient: SettingsValueSpec {
        SettingsValueSpec(id: "mal-client", title: "MyAnimeList client ID",
                          blurb: "Optional. Pier signs in with a built-in MyAnimeList client. Enter the ID of an API app you created to use that one instead.",
                          steps: [
                              "Open myanimelist.net/apiconfig on a phone or computer and create an ID.",
                              "Choose App Type \"other\", so no client secret is needed.",
                              "Type the Client ID here.",
                          ],
                          link: "https://myanimelist.net/apiconfig", fieldLabel: "Client ID", placeholder: "32 characters",
                          isSecret: false, current: { AppSettings.shared[.malClientID] },
                          save: { AppSettings.shared[.malClientID] = $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    static func clientValue(_ key: SettingKey<String>) -> String {
        AppSettings.shared[key].nilIfEmpty == nil ? "Built in" : "Your own"
    }
}

struct SettingsAniListPanel: View {
    private var settings: AppSettings { .shared }

    var body: some View {
        let anilist = AniListService.shared
        if anilist.isConnected {
            SettingsInfoRow(symbol: "checkmark.seal.fill", title: anilist.username ?? "AniList",
                            detail: anilist.lastUpdate ?? "Anime and manga progress", value: "Connected")
            ToggleRow(symbol: "list.number", title: "Update episode progress",
                      detail: "Finishing an anime episode moves your AniList progress forward", isOn: settings.binding(.aniListSyncEnabled))
            ToggleRow(symbol: "book", title: "Update manga progress",
                      detail: "Finishing a manga chapter moves your AniList progress forward", isOn: settings.binding(.aniListMangaSyncEnabled))
            ToggleRow(symbol: "house", title: "Show my lists in Pier",
                      detail: "Adds what you are watching and reading to Home and the Anime and Manga rooms", isOn: settings.binding(.aniListOnHome))
            SettingsActionRow(symbol: "arrow.triangle.2.circlepath", title: "Sync now",
                              detail: anilist.syncSummary ?? "Send the anime episodes watched on this Apple TV to AniList",
                              busy: anilist.isSyncing) { Task { await anilist.syncNow() } }
            SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: "Disconnect AniList") { anilist.signOut() }
        } else {
            SettingsLinkRow(symbol: "link", title: "Connect AniList",
                            detail: "Anime and manga progress. You approve on your phone, then enter the token AniList shows.") {
                Route(id: "settings-anilist-connect") { SettingsAniListConnectScreen() }
            }
            SettingsLinkRow(symbol: "key", title: "AniList client", detail: "Optional: use your own AniList API client",
                            value: SettingsAnimeTrackerSpecs.clientValue(.aniListClientID)) { SettingsAnimeTrackerSpecs.aniListClient.route }
        }
    }
}

struct SettingsMALPanel: View {
    private var settings: AppSettings { .shared }

    var body: some View {
        let mal = MALService.shared
        if mal.isConnected {
            SettingsInfoRow(symbol: "checkmark.seal.fill", title: mal.username ?? "MyAnimeList",
                            detail: mal.lastUpdate ?? "Anime and manga progress", value: "Connected")
            ToggleRow(symbol: "list.number", title: "Update episode progress",
                      detail: "Finishing an anime episode moves your MyAnimeList progress forward", isOn: settings.binding(.malSyncEnabled))
            ToggleRow(symbol: "book", title: "Update manga progress",
                      detail: "Finishing a manga chapter moves your MyAnimeList progress forward", isOn: settings.binding(.malMangaSyncEnabled))
            SettingsActionRow(symbol: "arrow.triangle.2.circlepath", title: "Sync now",
                              detail: mal.syncSummary ?? "Send the anime episodes watched on this Apple TV to MyAnimeList",
                              busy: mal.isSyncing) { Task { await mal.syncNow() } }
            SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: "Disconnect MyAnimeList") { mal.signOut() }
        } else {
            SettingsLinkRow(symbol: "link", title: "Connect MyAnimeList",
                            detail: "Anime and manga progress. You approve on your phone, then enter the code MyAnimeList hands back.") {
                Route(id: "settings-mal-connect") { SettingsMALConnectScreen() }
            }
            SettingsLinkRow(symbol: "key", title: "MyAnimeList client", detail: "Optional: use your own MyAnimeList API app",
                            value: SettingsAnimeTrackerSpecs.clientValue(.malClientID)) { SettingsAnimeTrackerSpecs.malClient.route }
        }
    }
}

/// The shared frame of the two connect screens: what to do and the field on the left, the QR code on the right.
private struct SettingsTrackerConnectLayout<Extra: View>: View {
    let title: String
    let blurb: String
    /// The authorize page, as a QR code. Nil while it is being prepared.
    let link: String?
    /// The address in a form short enough to read or type; nil when only the QR code is practical.
    let address: String?
    let steps: [String]
    let fieldLabel: String
    @Binding var text: String
    let working: Bool
    let failure: String?
    let connect: () -> Void
    @ViewBuilder var extra: () -> Extra
    @Environment(\.theme) private var theme

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 70) {
                VStack(alignment: .leading, spacing: 22) {
                    if Studio.on {
                        SettingsTitle(title, subtitle: blurb)
                    } else {
                        Text(title).font(.harborTitle).foregroundStyle(theme.ink)
                        Text(blurb).font(.harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                    }
                    SettingsSteps(steps: steps, font: .harborLabel, numberWidth: 30, color: theme.ink)
                    SettingsField(label: fieldLabel, text: $text, secure: true)
                        .padding(.top, 8)
                    HStack(spacing: 20) {
                        Button(working ? "Connecting…" : "Connect", action: connect)
                            .buttonStyle(HarborButtonStyle(.primary))
                            .disabled(isEmpty || working)
                        extra()
                    }
                    if let failure { SettingsOutcomeLine(outcome: .failed(failure)) }
                }
                .frame(maxWidth: 900, alignment: .leading)
                .focusSection()

                VStack(alignment: .leading, spacing: 22) {
                    if let link {
                        QRCodeView(string: link, size: 320)
                    } else {
                        ProgressView().frame(width: 320, height: 320)
                    }
                    if let address {
                        Text(address).font(.harborCaption).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Scan with a phone camera. The text to enter is long: when the keyboard opens here, your iPhone or iPad offers to type for the Apple TV, and you can paste there.")
                        .font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle).fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: Studio.on ? 480 : 520, alignment: .leading)
                .settingsPanel()
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 40)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// AniList sign in: the authorize page ends on AniList's own PIN page, which shows the access token to copy.
struct SettingsAniListConnectScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pasted = ""

    var body: some View {
        let anilist = AniListService.shared
        let link = AniListAPI.authorizeURL
        SettingsTrackerConnectLayout(
            title: "Connect AniList",
            blurb: "AniList has no code sign in for TVs, so you approve Pier on your phone (AniList calls it Harbor) and bring the token it shows back to this screen.",
            link: link, address: link.replacingOccurrences(of: "https://", with: ""),
            steps: [
                "Scan the QR code, or open the address under it, and sign in to AniList.",
                "Choose Authorize. AniList then shows a long token.",
                "Copy all of it, select the field below and paste it with your iPhone's Apple TV keyboard.",
            ],
            fieldLabel: "Token from AniList", text: $pasted, working: anilist.isWorking, failure: anilist.failure,
            connect: connect) { EmptyView() }
            .onAppear { anilist.clearFailure() }
    }

    private func connect() {
        let text = pasted
        Task {
            await AniListService.shared.connect(pasted: text)
            if AniListService.shared.isConnected {
                pasted = ""
                dismiss()
            }
        }
    }
}

/// MyAnimeList sign in: PKCE. The authorize page hands back a code (in the address of the page it lands on),
/// which is exchanged together with the verifier this screen made.
struct SettingsMALConnectScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pasted = ""
    @State private var link: String?

    var body: some View {
        let mal = MALService.shared
        SettingsTrackerConnectLayout(
            title: "Connect MyAnimeList",
            blurb: "MyAnimeList has no code sign in for TVs, so you approve Pier on your phone (MyAnimeList calls it Harbor) and bring the code it hands back to this screen.",
            link: link, address: "myanimelist.net (the full address only fits in the QR code)",
            steps: [
                "Scan the QR code and sign in to MyAnimeList.",
                "Choose Allow. You land on a page whose address contains code=…",
                "Copy that code, or the whole address of the page, select the field below and paste it with your iPhone's Apple TV keyboard.",
            ],
            fieldLabel: "Code or page address", text: $pasted, working: mal.isWorking, failure: mal.failure,
            connect: connect) {
                Button("New QR code") {
                    pasted = ""
                    link = mal.beginAuthorization()
                }
                .buttonStyle(HarborButtonStyle(.secondary))
                .disabled(mal.isWorking)
            }
            .onAppear {
                // One attempt per visit: the code only works with the verifier behind this QR code.
                if link == nil { link = mal.beginAuthorization() }
            }
    }

    private func connect() {
        let text = pasted
        Task {
            await MALService.shared.connect(pasted: text)
            if MALService.shared.isConnected {
                pasted = ""
                dismiss()
            }
        }
    }
}
