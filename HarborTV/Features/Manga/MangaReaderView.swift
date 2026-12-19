import SwiftUI

/// The full-screen manga reader. `MangaReaderWindow` shows it.
///
/// Remote: left/right turn pages (following the reading direction), up/down scroll the long strip, Select or
/// Play/Pause toggles the HUD, Menu/Back closes the HUD and then the reader.
struct MangaReaderView: View {
    @State private var model: MangaReaderModel
    private let dismiss: () -> Void
    @Environment(\.theme) private var theme
    @FocusState private var focus: Target?

    private enum Target: Hashable { case page, hud }

    init(session: MangaReaderSession, close: @escaping () -> Void) {
        dismiss = close
        _model = State(initialValue: MangaReaderModel(session: session))
    }

    private var reduceMotion: Bool { AppSettings.shared[.reduceMotion] }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                model.background.color.ignoresSafeArea()
                content(geo.size)
                comfort
                pageCatcher
                if let toast = model.toast, !model.hudVisible { toastView(toast) }
                if model.hudVisible {
                    MangaReaderHUD(model: model, close: dismiss)
                        .focused($focus, equals: .hud)
                        .transition(.opacity)
                }
            }
            .onAppear { model.setViewport(stripWidth: min(1100, geo.size.width), height: geo.size.height) }
            .onChange(of: geo.size) { _, size in model.setViewport(stripWidth: min(1100, size.width), height: size.height) }
        }
        .ignoresSafeArea()
        .defaultFocus($focus, .page)
        .onPlayPauseCommand { toggleHUD() }
        .onBack { if let leave = model.leaveMenu { leave() } else if model.hudVisible { toggleHUD() } else { dismiss() } }
        .onDisappear { model.close() }
        .animation(.easeOut(duration: reduceMotion ? 0 : 0.2), value: model.hudVisible)
        .animation(.easeOut(duration: 0.2), value: model.toast)
    }

    /// Softer light for a dark room, over the pages only.
    private var comfort: some View {
        TimelineView(.everyMinute) { now in
            if MangaNight.isOn(at: now.date) { softer }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var softer: some View {
        ZStack {
            // White paper turns black first, then it is warmed and dimmed.
            if model.invert { Color.white.blendMode(.difference) }
            if model.warmth > 0 { Color(red: 1, green: 1 - 0.28 * model.warmth, blue: 1 - 0.62 * model.warmth).blendMode(.multiply) }
            if model.dim > 0 { Color.black.opacity(model.dim * 0.8) }
        }
        .ignoresSafeArea()
    }

    private func toggleHUD() {
        model.setScrolling(false)
        model.hudVisible.toggle()
        focus = model.hudVisible ? .hud : .page
    }

    /// An invisible button that owns focus while reading, so the remote's directions arrive as move commands.
    private var pageCatcher: some View {
        Button(action: toggleHUD) { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
            .buttonStyle(MangaBareButtonStyle())
            .focused($focus, equals: .page)
            .disabled(model.hudVisible)
            .onMoveCommand { model.move($0) }
            .accessibilityLabel("Page \(model.pageLabel) of \(model.pageCount)")
    }

    @ViewBuilder
    private func content(_ size: CGSize) -> some View {
        switch model.phase {
        case .loading:
            LoadingView(caption: model.chapter?.label)
        case .failed(let message) where Studio.on:
            VStack(spacing: 0) {
                StudioEmpty(symbol: "exclamationmark.triangle", title: Comics.words("Couldn't open this chapter", model.isComic), message: message)
                Text(Comics.words("Press Select for the reader menu to retry or pick another chapter.", model.isComic)).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
            }
            .frame(width: size.width, height: size.height)
            .background(theme.canvas)
        case .failed(let message):
            VStack(spacing: 18) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 64, weight: .light)).foregroundStyle(theme.inkSubtle)
                Text(Comics.words("Couldn't open this chapter", model.isComic)).font(.harborRowTitle).foregroundStyle(theme.ink)
                Text(message).font(.harborBody).foregroundStyle(theme.inkMuted).multilineTextAlignment(.center).frame(maxWidth: 900)
                Text(Comics.words("Press Select for the reader menu to retry or pick another chapter.", model.isComic)).font(.harborCaption).foregroundStyle(theme.inkSubtle)
            }
        case .ready:
            if model.mode == .strip { MangaStripPages(model: model, size: size) } else { spread(size) }
        }
    }

    private func spread(_ size: CGSize) -> some View {
        let shown = model.visiblePages
        return ZStack {
            HStack(spacing: 0) {
                ForEach(shown, id: \.self) { index in
                    MangaReaderPage(model: model, index: index)
                        .frame(maxWidth: size.width / CGFloat(max(1, shown.count)), maxHeight: size.height)
                }
            }
            .frame(width: size.width, height: size.height)
            .id("\(model.chapter?.id ?? "")#\(shown.first ?? 0)")
            .transition(.opacity)
        }
        .animation(.easeOut(duration: reduceMotion ? 0 : 0.16), value: model.page)
    }

    private func toastView(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.harborLabel)
                .foregroundStyle(.white)
                .padding(.horizontal, 30).padding(.vertical, 14)
                .background(.black.opacity(0.78), in: Capsule())
                .padding(.bottom, 60)
        }
        .transition(.opacity)
        .allowsHitTesting(false)
    }
}

/// A button with no chrome at all: the page itself is the focused "control".
struct MangaBareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// One page image, fitted inside its frame.
struct MangaReaderPage: View {
    let model: MangaReaderModel
    let index: Int
    @Environment(\.theme) private var theme

    var body: some View {
        MangaRemoteImage(ref: model.pages.indices.contains(index) ? model.pages[index] : nil, contentMode: .fit, crop: model.crop,
                         onLoad: { model.setAspect(index, size: $0) }) { failed in
            VStack(spacing: 14) {
                if failed {
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: Studio.on ? 36 : 54, weight: Studio.on ? .regular : .light))
                    Text("Page \(index + 1) did not load").font(.harborCaption)
                } else {
                    ProgressView().scaleEffect(1.4)
                    Text("\(index + 1)").font(.harborCaption)
                }
            }
            .foregroundStyle(model.background == .light ? .black.opacity(0.45) : .white.opacity(0.45))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Moves the scroll view it sits in at an even pace. Animating `stripY` would redraw the whole strip for every step.
private struct MangaAutoScroller: UIViewRepresentable {
    var isOn: Bool
    /// Points per second.
    var speed: Double
    var moved: (CGFloat) -> Void
    var reachedEnd: () -> Void

    final class Driver: UIView {
        var speed = 0.0
        var moved: (CGFloat) -> Void = { _ in }
        var reachedEnd: () -> Void = {}
        private var link: CADisplayLink?
        private var rest = 0.0
        private var told = 0.0

        func set(on: Bool) {
            if on, link == nil {
                link = CADisplayLink(target: self, selector: #selector(step))
                // Gives a new chapter a moment to be seen before it moves.
                told = CACurrentMediaTime() + 0.8
                link?.add(to: .main, forMode: .common)
            } else if !on, link != nil {
                link?.invalidate()
                link = nil
            }
        }

        private var scrollView: UIScrollView? {
            var view = superview
            while let here = view { if let scroll = here as? UIScrollView { return scroll }; view = here.superview }
            return nil
        }

        @objc private func step(_ link: CADisplayLink) {
            guard let scroll = scrollView, link.timestamp > told - 0.5 else { return }
            rest += speed * (link.targetTimestamp - link.timestamp)
            // Whole pixels only, carrying the remainder, or slow speeds would never move.
            let pixel = 1 / max(1, scroll.traitCollection.displayScale), move = (rest / pixel).rounded(.down) * pixel
            guard move > 0 else { return }
            rest -= move
            let bottom = scroll.contentSize.height - scroll.bounds.height
            guard scroll.contentOffset.y < bottom - 0.5 else { reachedEnd(); return }
            scroll.contentOffset.y = min(bottom, scroll.contentOffset.y + move)
            if link.timestamp > told {
                told = link.timestamp + 0.5
                moved(scroll.contentOffset.y)
            }
        }

        override func willMove(toWindow window: UIWindow?) { if window == nil { set(on: false) } }
    }

    func makeUIView(context: Context) -> Driver { let view = Driver(); view.isUserInteractionEnabled = false; return view }
    func updateUIView(_ view: Driver, context: Context) {
        view.speed = speed
        view.moved = moved
        view.reachedEnd = reachedEnd
        view.set(on: isOn)
    }
    static func dismantleUIView(_ view: Driver, coordinator: ()) { view.set(on: false) }
}

/// The long strip: every page at the strip width, stacked. Scrolling is driven by the model (`stripY`), not by focus.
private struct MangaStripPages: View {
    let model: MangaReaderModel
    let size: CGSize
    @State private var position = ScrollPosition(y: 0)

    var body: some View {
        let width = min(1100, size.width)
        ScrollView(.vertical) {
            // Not lazy on purpose: exact heights for every page keep `scrollTo(y:)` precise when resuming deep into a
            // chapter. Pages away from the reading position are empty frames, so only a handful of images exist.
            VStack(spacing: 0) {
                ForEach(0..<model.pageCount, id: \.self) { index in
                    Group {
                        if model.isNear(index) { MangaReaderPage(model: model, index: index) } else { Color.clear }
                    }
                    .padding(.bottom, model.hasGap ? MangaReaderModel.gap : 0)
                    .frame(width: width, height: model.stripHeight(of: index))
                }
            }
            .frame(maxWidth: .infinity)
            .background(alignment: .top) {
                MangaAutoScroller(isOn: model.isScrolling, speed: model.scrollSpeed, moved: { model.scrolled(to: $0) }, reachedEnd: { model.scrolledToEnd() })
                    .frame(width: 1, height: 1)
                    .keepsScreenAwake(while: model.isScrolling)
            }
        }
        .scrollIndicators(.hidden)
        .scrollPosition($position)
        .scrollDisabled(true)
        .task(id: model.pageCount) {
            // Wait one layout pass so the content has its full height before jumping to the resume point.
            try? await Task.sleep(for: .milliseconds(60))
            position.scrollTo(y: model.stripY)
        }
        .onChange(of: model.stripY) { _, y in
            // The scroller is already there.
            if model.isScrolling { return }
            if model.stripAnimated, !AppSettings.shared[.reduceMotion] {
                withAnimation(.easeInOut(duration: 0.32)) { position.scrollTo(y: y) }
            } else {
                position.scrollTo(y: y)
            }
        }
        .id(model.chapter?.id)
    }
}
