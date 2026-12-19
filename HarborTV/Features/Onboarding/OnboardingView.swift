import SwiftUI

enum OnboardingStep: Int, CaseIterable {
    case welcome, stremio, tmdb, debrid, theme, done

    var eyebrow: String {
        switch self {
        case .welcome: return "Welcome"
        case .stremio: return "Your library"
        case .tmdb: return "Artwork and rows"
        case .debrid: return "Streams"
        case .theme: return "Look"
        case .done: return "Ready"
        }
    }

    var headline: String {
        switch self {
        case .welcome: return "Welcome to Pier"
        case .stremio: return "Bring in your library"
        case .tmdb: return "Connect TMDB"
        case .debrid: return "Add a debrid service"
        case .theme: return "Pick a theme"
        case .done: return "You are set up"
        }
    }

    var summary: String {
        switch self {
        case .welcome: return "Movies, shows, anime, manga and live TV from the addons and services you choose. Setup takes a couple of minutes and every step can be skipped."
        case .stremio: return "Sign in with your Stremio account for your Continue Watching, your watchlist and your addons."
        case .tmdb: return "Free, two minutes. Unlocks Trending, In Theaters, Top Rated and every service rail."
        case .debrid: return "Torrents play without one. With a debrid key they start faster, and other people in a torrent don't see your internet address."
        case .theme: return "Pier repaints as you choose. You can change it any time in Settings."
        case .done: return "Saved on this Apple TV. Everything here can be changed in Settings."
        }
    }
}

/// First-run setup: welcome, then optional steps, each of which can be skipped. Never blocks.
struct OnboardingView: View {
    let finish: () -> Void

    @Environment(\.theme) private var theme
    @State private var step: OnboardingStep = .welcome

    init(finish: @escaping () -> Void) { self.finish = finish }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                Image(decorative: "HarborMark").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 46, height: 46).foregroundStyle(theme.addonGoodInk)
                Text("Pier").font(.harborRowTitle).foregroundStyle(theme.ink)
                Spacer()
                HStack(spacing: 10) {
                    ForEach(OnboardingStep.allCases, id: \.self) { item in
                        Capsule().fill(item == step ? theme.addonGoodInk : (item.rawValue < step.rawValue ? theme.inkMuted : theme.raised))
                            .frame(width: item == step ? 44 : 14, height: 8)
                    }
                }
            }
            .padding(.bottom, 50)

            Group {
                switch step {
                case .welcome: OnboardingWelcomeStep(next: advance, skipAll: finish)
                case .stremio: OnboardingStremioStep(next: advance, skipAll: finish)
                case .tmdb: OnboardingTMDBStep(next: advance, skipAll: finish)
                case .debrid: OnboardingDebridStep(next: advance, skipAll: finish)
                case .theme: OnboardingThemeStep(next: advance, skipAll: finish)
                case .done: OnboardingDoneStep(finish: finish)
                }
            }
            .id(step)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, Metrics.gutter + 20)
        .padding(.vertical, 70)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand(perform: step == .welcome ? nil : { back() })
    }

    private func move(to target: OnboardingStep) {
        if AppSettings.shared[.reduceMotion] {
            step = target
        } else {
            withAnimation(Studio.on ? .studio(0.26) : .easeInOut(duration: 0.3)) { step = target }
        }
    }

    private func advance() {
        if let next = OnboardingStep(rawValue: step.rawValue + 1) { move(to: next) } else { finish() }
    }

    private func back() {
        if let previous = OnboardingStep(rawValue: step.rawValue - 1) { move(to: previous) }
    }
}

/// The shared frame of a step: eyebrow, headline and text on the left with the step's controls, an aside on the right.
struct OnboardingStepLayout<Controls: View, Aside: View>: View {
    let step: OnboardingStep
    @ViewBuilder var controls: () -> Controls
    @ViewBuilder var aside: () -> Aside
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 90) {
            VStack(alignment: .leading, spacing: 18) {
                AddonEyebrow(text: step.eyebrow)
                Text(step.headline).font(.harborHero).foregroundStyle(theme.ink).minimumScaleFactor(0.6).lineLimit(2)
                Text(step.summary).font(.harborBody).foregroundStyle(theme.inkMuted).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                controls().padding(.top, 14)
            }
            .frame(maxWidth: 860, alignment: .leading)
            .focusSection()
            aside()
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

enum OnboardingFocus: Hashable { case primary }

/// The buttons under a step: the step's own action, "Not now" to move on, and "Skip for now" to leave setup.
struct OnboardingFooter: View {
    let primaryTitle: String
    var primaryEnabled = true
    let primary: () -> Void
    var later: (() -> Void)? = nil
    let skipAll: () -> Void
    @FocusState private var focus: OnboardingFocus?

    var body: some View {
        HStack(spacing: 20) {
            Button(primaryTitle, action: primary)
                .buttonStyle(HarborButtonStyle(.primary))
                .disabled(!primaryEnabled)
                .focused($focus, equals: .primary)
            if let later {
                Button("Not now", action: later).buttonStyle(HarborButtonStyle(.secondary))
            }
            Button("Skip for now", action: skipAll).buttonStyle(HarborButtonStyle(.ghost))
        }
        .padding(.top, 18)
        .defaultFocus($focus, .primary)
        .takesSetupFocus($focus)
    }
}

extension View {
    /// The step before this one fades out with focus still on its button, so the new step has to ask for it.
    func takesSetupFocus(_ focus: FocusState<OnboardingFocus?>.Binding) -> some View {
        task {
            try? await Task.sleep(for: .milliseconds(60))
            if !Task.isCancelled { focus.wrappedValue = .primary }
        }
    }
}
