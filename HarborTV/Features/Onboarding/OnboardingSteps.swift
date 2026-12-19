import SwiftUI

struct OnboardingWelcomeStep: View {
    let next: () -> Void
    let skipAll: () -> Void
    @Environment(\.theme) private var theme

    private static let points: [(String, String)] = [
        ("person.crop.circle", "Sign in to Stremio for your addons and library"),
        ("film.stack", "Add a free TMDB key for richer rows and artwork"),
        ("bolt.horizontal.circle", "Add a debrid key for faster torrents"),
        ("paintpalette", "Pick a theme"),
    ]

    var body: some View {
        OnboardingStepLayout(step: .welcome) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Self.points, id: \.1) { symbol, text in
                    HStack(spacing: 16) {
                        Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(theme.addonSymbolInk).frame(width: 40)
                        Text(text).font(.harborLabel).foregroundStyle(theme.ink)
                    }
                }
            }
            .padding(.bottom, 8)
            OnboardingFooter(primaryTitle: "Get started", primary: next, skipAll: skipAll)
        } aside: {
            Image(decorative: "HarborMark").renderingMode(.template).resizable().scaledToFit()
                .foregroundStyle(Studio.on ? theme.ink : theme.accent.opacity(0.9))
                .frame(maxWidth: Studio.on ? 260 : 420, maxHeight: Studio.on ? 260 : 420)
                .frame(maxWidth: .infinity, maxHeight: 560)
        }
    }
}

struct OnboardingStremioStep: View {
    let next: () -> Void
    let skipAll: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        let account = StremioAccount.shared
        OnboardingStepLayout(step: .stremio) {
            if let email = account.email {
                SettingsOutcomeLine(outcome: .ok("Signed in as \(email). Your addons and library are syncing."))
                OnboardingFooter(primaryTitle: "Continue", primary: next, skipAll: skipAll)
            } else {
                SettingsStremioSignInForm(onSignedIn: {})
                    .frame(maxWidth: 640, alignment: .leading)
                OnboardingFooter(primaryTitle: "Continue without signing in", primary: next, skipAll: skipAll)
            }
        } aside: {
            VStack(alignment: .leading, spacing: 26) {
                SettingsStremioBenefits()
                SettingsNote("No account? Pier works without one. You can add addons from the Addons room and sign in later from Settings.")
            }
            .padding(34)
            .background(theme.addonPanelFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }
}

struct OnboardingTMDBStep: View {
    let next: () -> Void
    let skipAll: () -> Void
    @Environment(\.theme) private var theme
    @State private var draft = ""
    @State private var outcome: SettingsCheckOutcome?
    @State private var checking = false

    private var saved: Bool { AppSettings.shared[.tmdbKey].nilIfEmpty != nil }
    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let spec = SettingsKeyCatalog.tmdb
        OnboardingStepLayout(step: .tmdb) {
            SettingsField(label: "TMDB API key", placeholder: spec.placeholder, text: $draft)
                .frame(maxWidth: 640, alignment: .leading)
            if let outcome { SettingsOutcomeLine(outcome: outcome) }
            if saved && outcome?.isOK != false && trimmed == AppSettings.shared[.tmdbKey] {
                OnboardingFooter(primaryTitle: "Continue", primary: next, skipAll: skipAll)
            } else {
                OnboardingFooter(primaryTitle: checking ? "Checking…" : "Save and test", primaryEnabled: !trimmed.isEmpty && !checking,
                                 primary: save, later: next, skipAll: skipAll)
            }
        } aside: {
            HStack(alignment: .top, spacing: 34) {
                QRCodeView(string: spec.link ?? "", size: 220)
                VStack(alignment: .leading, spacing: 16) {
                    Text("themoviedb.org/settings/api").font(.harborLabel).foregroundStyle(theme.ink)
                    ForEach(Array(spec.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("\(index + 1)").font(.harborCaption).foregroundStyle(theme.addonGoodInk)
                            Text(step).font(.harborCaption).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    SettingsNote("Without a key Pier still works, using Cinemeta's catalogs.")
                }
            }
            .padding(30)
            .background(theme.addonPanelFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .onAppear { if draft.isEmpty { draft = AppSettings.shared[.tmdbKey] } }
    }

    private func save() {
        let key = trimmed
        SettingsKeyCatalog.tmdb.save(key)
        checking = true
        outcome = nil
        Task {
            outcome = await SettingsKeyChecks.tmdb(key)
            checking = false
        }
    }
}

struct OnboardingDebridStep: View {
    let next: () -> Void
    let skipAll: () -> Void
    @Environment(\.theme) private var theme
    @State private var service: DebridService = .realDebrid
    @State private var draft = ""
    @State private var outcome: SettingsCheckOutcome?
    @State private var checking = false

    private static let order: [DebridService] = [.realDebrid, .allDebrid, .premiumize, .debridLink, .torBox]
    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let accounts = DebridAccounts.shared
        let done = accounts.hasAny && outcome?.isOK != false && trimmed == accounts.key(for: service)
        OnboardingStepLayout(step: .debrid) {
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(Self.order) { option in
                        Chip(title: option.name, symbol: accounts.key(for: option).isEmpty ? nil : "checkmark", selected: option == service) {
                            service = option
                            draft = accounts.key(for: option)
                            outcome = nil
                        }
                    }
                }
                .padding(.vertical, 12).padding(.horizontal, 8)
            }
            .scrollClipDisabled()
            .focusSection()
            SettingsField(label: "\(service.name) API key", placeholder: "API key", text: $draft)
                .frame(maxWidth: 640, alignment: .leading)
            if let outcome { SettingsOutcomeLine(outcome: outcome) }
            if done {
                OnboardingFooter(primaryTitle: "Continue", primary: next, skipAll: skipAll)
            } else {
                OnboardingFooter(primaryTitle: checking ? "Checking…" : "Save and test", primaryEnabled: !trimmed.isEmpty && !checking,
                                 primary: save, later: next, skipAll: skipAll)
            }
        } aside: {
            let page = SettingsDebridSection.keyPage(service)
            HStack(alignment: .top, spacing: 34) {
                QRCodeView(string: page, size: 220)
                VStack(alignment: .leading, spacing: 14) {
                    Text("Find your key at").font(.harborCaption).foregroundStyle(theme.inkMuted)
                    Text(page.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "www.", with: ""))
                        .font(.harborLabel).foregroundStyle(theme.ink)
                    SettingsNote("Debrid services are paid subscriptions from other companies. No subscription? Skip this: direct streams and your media servers still play.")
                }
            }
            .padding(30)
            .background(theme.addonPanelFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .onAppear {
            if let first = accounts.configured.first {
                service = first
                draft = accounts.key(for: first)
            }
        }
    }

    private func save() {
        let spec = SettingsDebridSection.spec(for: service)
        let key = trimmed
        spec.save(key)
        guard let check = spec.check else { return }
        checking = true
        outcome = nil
        Task {
            outcome = await check(key)
            checking = false
        }
    }
}

struct OnboardingThemeStep: View {
    let next: () -> Void
    let skipAll: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AddonEyebrow(text: OnboardingStep.theme.eyebrow)
            Text(OnboardingStep.theme.headline).font(.harborTitle).foregroundStyle(theme.ink)
            Text(OnboardingStep.theme.summary).font(.harborBody).foregroundStyle(theme.inkMuted)
            ScrollView {
                SettingsThemeGrid(columns: 5)
                    .padding(.top, 10)
            }
            OnboardingFooter(primaryTitle: "Continue", primary: next, skipAll: skipAll)
        }
    }
}

struct OnboardingDoneStep: View {
    let finish: () -> Void
    @Environment(\.theme) private var theme
    @FocusState private var focus: OnboardingFocus?

    private var lines: [(Bool, String, String)] {
        let settings = AppSettings.shared
        let debrid = DebridAccounts.shared.configured.map(\.name)
        return [
            (StremioAccount.shared.isSignedIn, "Stremio", StremioAccount.shared.email ?? "Not signed in. Add addons from the Addons room, or sign in from Settings."),
            (settings[.tmdbKey].nilIfEmpty != nil, "TMDB", settings[.tmdbKey].nilIfEmpty != nil ? "Connected" : "No key. Pier uses Cinemeta's catalogs."),
            (!debrid.isEmpty, "Debrid", debrid.isEmpty ? (settings[.torrentEngine] && !settings[.streamTorrentsDisabled] ? "None. Torrents play on this Apple TV." : "None. Torrent-only results will not play.") : debrid.joined(separator: ", ")),
            (true, "Theme", HarborTheme.named(settings[.themeID]).name),
        ]
    }

    var body: some View {
        OnboardingStepLayout(step: .done) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(lines, id: \.1) { ok, title, detail in
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                            .font(.system(size: 26)).foregroundStyle(ok ? theme.addonGoodInk : theme.addonHintInk).frame(width: 36)
                        Text(title).font(.harborLabel).foregroundStyle(theme.ink).frame(width: 130, alignment: .leading)
                        Text(detail).font(.harborLabel).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Button("Start watching", action: finish)
                .buttonStyle(HarborButtonStyle(.primary))
                .focused($focus, equals: .primary)
                .padding(.top, 26)
        } aside: {
            Image(decorative: "HarborMark").renderingMode(.template).resizable().scaledToFit()
                .foregroundStyle(Studio.on ? theme.ink : theme.accent.opacity(0.9))
                .frame(maxWidth: Studio.on ? 260 : 360, maxHeight: Studio.on ? 260 : 360)
                .frame(maxWidth: .infinity, maxHeight: 520)
        }
        .defaultFocus($focus, .primary)
        .takesSetupFocus($focus)
    }
}
