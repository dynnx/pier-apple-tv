import SwiftUI
import UIKit

/// The window the book reader lives in, for the reason `MangaReaderWindow` gives.
@MainActor @Observable
final class BookReaderWindow {
    static let shared = BookReaderWindow()
    @ObservationIgnored private var window: UIWindow?
    private(set) var isOpen = false

    func open(_ session: BookReaderSession) {
        guard window == nil, let scene = PlayerWindow.main?.windowScene else { return }
        let created = UIWindow(windowScene: scene)
        created.windowLevel = .normal + 1
        created.overrideUserInterfaceStyle = .dark
        let theme = HarborTheme.preset(AppSettings.shared[.themeID])
        created.rootViewController = UIHostingController(rootView: BookReaderView(session: session) { [weak self] in self?.close() }
            .environment(\.theme, theme).themeTint(theme).preferredColorScheme(.dark))
        created.alpha = 0
        created.makeKeyAndVisible()
        UIView.animate(withDuration: 0.25) { created.alpha = 1 }
        window = created
        isOpen = true
    }

    func close() {
        guard let closing = window else { return }
        window = nil
        isOpen = false
        PlayerWindow.main?.makeKey()
        UIView.animate(withDuration: 0.25) { closing.alpha = 0 } completion: { _ in
            closing.isHidden = true
            closing.rootViewController = nil
        }
    }
}

/// The full-screen book reader.
///
/// Remote: right and left turn pages, Select or Play/Pause opens the menu, Back closes the menu and then the book.
struct BookReaderView: View {
    @State private var model: BookReaderModel
    private let dismiss: () -> Void
    @Environment(\.theme) private var theme
    @FocusState private var focus: Target?
    @State private var choosing: Choice?

    private enum Target: Hashable { case page, menu(String), entry(Int) }
    /// The list that is open over the page, named after its button.
    private enum Choice: String { case contents, voice }

    init(session: BookReaderSession, close: @escaping () -> Void) {
        dismiss = close
        _model = State(initialValue: BookReaderModel(session: session))
    }

    private var paper: BookLook.Paper { model.look.paper }
    private var ink: Color { Color(paper.ink) }

    var body: some View {
        GeometryReader { geo in
            // One column no wider than the eye follows comfortably from the sofa.
            let column = CGSize(width: min(1340, geo.size.width - 360), height: geo.size.height - 230)
            ZStack {
                Color(paper.ground).ignoresSafeArea()
                content(column)
                footer
                pageCatcher
                if model.hudVisible { menu.transition(.opacity) }
            }
            .onAppear { model.setSize(column) }
            .onChange(of: column) { _, size in model.setSize(size) }
        }
        .ignoresSafeArea()
        .defaultFocus($focus, .page)
        .onPlayPauseCommand { if model.isReadingAloud { model.toggleReadingAloud() } else { toggleMenu() } }
        .onBack { if choosing != nil { closeList() } else if model.hudVisible { toggleMenu() } else { dismiss() } }
        .onDisappear { model.close() }
        #if DEBUG
        .task { await ReadingDebug.drive(model) }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in model.narrator.pause() }
        .keepsScreenAwake(while: model.narrator.state == .reading && model.phase == .ready)
        .animation(.easeOut(duration: AppSettings.shared[.reduceMotion] ? 0 : 0.2), value: model.hudVisible)
    }

    private func toggleMenu() {
        choosing = nil
        model.hudVisible.toggle()
        focus = model.hudVisible ? .menu("contents") : .page
    }
    private func closeList() {
        let list = choosing
        choosing = nil
        focus = list.map { .menu($0.rawValue) }
    }

    /// An invisible button that owns focus while reading, so the remote's directions arrive as move commands.
    private var pageCatcher: some View {
        Button(action: toggleMenu) { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
            .buttonStyle(MangaBareButtonStyle())
            .focused($focus, equals: .page)
            .disabled(model.hudVisible)
            .onMoveCommand { direction in
                switch direction {
                case .right, .down: model.turn(forward: true)
                case .left, .up: model.turn(forward: false)
                @unknown default: break
                }
            }
            .accessibilityLabel(model.layout?.words(on: model.page) ?? "Loading")
    }

    @ViewBuilder
    private func content(_ column: CGSize) -> some View {
        switch model.phase {
        case .loading:
            ProgressView().tint(ink).scaleEffect(1.4)
        case .failed(let message):
            VStack(spacing: 18) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: Studio.on ? 36 : 64, weight: Studio.on ? .regular : .light))
                Text("Couldn't open this part").font(.harborRowTitle)
                Text(message).font(.harborBody).multilineTextAlignment(.center).frame(maxWidth: 900)
                Text("Press Select to try again or go to another chapter.").font(.harborCaption).opacity(Studio.on ? 0.8 : 0.7)
            }
            .foregroundStyle(ink)
        case .ready:
            if let layout = model.layout, layout.pages.indices.contains(model.page) {
                Group {
                    if case .image(let address) = layout.pages[model.page] {
                        BookPicture(model: model, address: address, part: model.part, ink: ink)
                    } else {
                        BookPageCanvas(layout: layout, page: model.page, mark: model.mark, ink: paper.ink)
                    }
                }
                .frame(width: column.width, height: column.height)
                .padding(.bottom, 40)
            }
        }
    }

    private var footer: some View {
        VStack {
            Spacer()
            HStack(spacing: 30) {
                Text(model.currentEntry.map { model.reading.contents[$0].title } ?? model.session.title).lineLimit(1)
                Spacer()
                if model.narrator.state == .paused { Text("Reading aloud paused") }
                if model.pageCount > 0, model.phase == .ready {
                    Text("Page \(model.page + 1) of \(model.pageCount)  ·  \(Int((model.progress * 100).rounded(.down)))%").monospacedDigit()
                }
            }
            .font(.harborCaption)
            .foregroundStyle(ink.opacity(0.55))
            .padding(.horizontal, 180)
            .padding(.bottom, 46)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Menu

    private var menu: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.session.title).font(.harborRowTitle).foregroundStyle(.white).lineLimit(1)
                if let author = model.session.author { Text(author).font(.harborLabel).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, Studio.on ? 48 : 60)
            .readerBar(.top)
            Spacer()
            if let choosing { list(choosing) } else if Studio.on { VStack(spacing: 0) { place; buttons }.readerBar(.bottom) } else { buttons }
        }
        .background {
            if Studio.on {
                if choosing != nil { theme.canvas.opacity(0.95).ignoresSafeArea() }
            } else {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.85), location: 0), .init(color: .black.opacity(choosing != nil ? 0.85 : 0.2), location: 0.3),
                    .init(color: .black.opacity(choosing != nil ? 0.85 : 0.2), location: 0.6), .init(color: .black.opacity(0.95), location: 1),
                ], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            }
        }
    }

    /// How far along the book is. Studio only: its bar covers the page's own footer.
    private var place: some View {
        HStack(spacing: 24) {
            Text(model.currentEntry.map { model.reading.contents[$0].title } ?? model.session.title).font(.studio(Studio.labelSize, .medium)).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 24)
            if model.pageCount > 0, model.phase == .ready {
                Text("Page \(model.page + 1) of \(model.pageCount)").font(.studio(Studio.metaSize)).foregroundStyle(.white.opacity(0.65))
                StudioProgress(fraction: model.progress).frame(width: 420)
                Text("\(Int((model.progress * 100).rounded(.down)))%").font(.studio(Studio.metaSize)).foregroundStyle(.white.opacity(0.65))
            }
        }
        .monospacedDigit()
        .padding(.horizontal, Metrics.gutter)
    }

    private var buttons: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 20) {
                if case .failed = model.phase { control("retry", "Try again", "arrow.clockwise") { model.retry(); toggleMenu() } }
                control("contents", "Chapters", "list.bullet") {
                    choosing = .contents
                    focus = model.currentEntry.map { .entry($0) }
                }
                aloudControls
                control("back", "Previous", "chevron.left") { step(-1) }.disabled(model.part == 0)
                control("next", "Next", "chevron.right") { step(1) }.disabled(model.part + 1 >= model.reading.partCount)
                control("smaller", "Smaller", "textformat.size.smaller") { size(-1) }
                control("larger", "Larger", "textformat.size.larger") { size(1) }
                control("face", "Font: \(model.look.face.name)", "textformat") { model.look.face = following(model.look.face) }
                control("paper", "Page: \(model.look.paper.name)", "circle.lefthalf.filled") { model.look.paper = following(model.look.paper) }
                control("close", "Close book", "xmark") { dismiss() }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 30)
        }
        .scrollClipDisabled()
        .padding(.bottom, Studio.on ? 14 : 40)
        .focusSection()
    }

    @ViewBuilder
    private var aloudControls: some View {
        // With the reading going on, the menu stays open: what is changed here can be heard at once.
        switch model.narrator.state {
        case .off: control("aloud", "Read aloud", "speaker.wave.2") { toggleMenu(); model.toggleReadingAloud() }.disabled(model.phase != .ready)
        case .reading: control("aloud", "Pause", "pause") { model.toggleReadingAloud() }
        case .paused: control("aloud", "Resume", "play") { model.toggleReadingAloud(); toggleMenu() }
        }
        if model.isReadingAloud { control("stop", "Stop reading", "stop") { model.stopReadingAloud(); focus = .menu("aloud") } }
        control("speed", "Speed: \(BookAloud.label(model.aloud.speed))", "gauge.with.needle") {
            let speeds = BookAloud.speeds
            model.aloud.speed = speeds[((speeds.firstIndex(of: model.aloud.speed) ?? 1) + 1) % speeds.count]
        }
        control("voice", "Voice: \(BookNarrator.voice(for: model.language, chosen: model.aloud.voices[model.language])?.name ?? "None")", "person.wave.2") {
            choosing = .voice
        }
    }

    private func control(_ id: String, _ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .buttonStyle(HarborButtonStyle(.secondary, compact: Studio.on))
            .focused($focus, equals: .menu(id))
    }

    /// The next or previous chapter of the contents, or part when the book lists none there.
    private func step(_ by: Int) {
        let entries = model.reading.contents
        if let at = model.currentEntry, entries.indices.contains(at + by) { model.go(to: entries[at + by].part, anchor: entries[at + by].anchor) }
        else { model.go(to: model.part + by) }
    }
    private func size(_ by: Int) {
        let sizes = BookLook.sizes, at = sizes.firstIndex { $0 >= model.look.size } ?? 3
        model.look.size = sizes[min(sizes.count - 1, max(0, at + by))]
    }
    private func following<T: CaseIterable & Equatable>(_ value: T) -> T where T.AllCases == [T] {
        let all = T.allCases
        return all[((all.firstIndex(of: value) ?? 0) + 1) % all.count]
    }

    private struct Line { var title: String; var level = 0; var pick: () -> Void }

    @ViewBuilder
    private func list(_ choice: Choice) -> some View {
        switch choice {
        case .contents:
            lines(model.reading.contents.map { entry in
                Line(title: entry.title, level: entry.level) {
                    model.go(to: entry.part, anchor: entry.anchor)
                    toggleMenu()
                }
            }, current: model.currentEntry)
        case .voice:
            let language = model.language, voices = BookNarrator.voices(for: language)
            let automatic = BookNarrator.voice(for: language, chosen: nil)?.name
            lines([Line(title: automatic.map { "Automatic (\($0))" } ?? "Automatic") { pickVoice(nil, language) }]
                  + voices.map { voice in Line(title: BookNarrator.label(voice)) { pickVoice(voice.identifier, language) } },
                  current: model.aloud.voices[language].flatMap { held in voices.firstIndex { $0.identifier == held } }.map { $0 + 1 } ?? 0)
        }
    }
    private func pickVoice(_ id: String?, _ language: String) {
        model.aloud.voices[language] = id
        closeList()
    }

    private func lines(_ entries: [Line], current: Int?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(entries.indices, id: \.self) { i in
                        Button(action: entries[i].pick) {
                            ListRowLabel(title: entries[i].title, checked: i == current).padding(.leading, CGFloat(entries[i].level) * 40)
                        }
                        .buttonStyle(ListRowButtonStyle(selected: i == current))
                        .focused($focus, equals: .entry(i))
                        .id(i)
                    }
                }
                .padding(.vertical, 30)
                .frame(maxWidth: 1240)
                .frame(maxWidth: .infinity)
            }
            .frame(height: 780)
            .focusSection()
            .onAppear {
                guard let current else { return }
                proxy.scrollTo(current, anchor: .center)
                DispatchQueue.main.async { focus = .entry(current) }
            }
        }
    }
}

/// One page of text.
private struct BookPageCanvas: UIViewRepresentable {
    let layout: BookLayout
    let page: Int
    /// The sentence being read aloud.
    var mark: NSRange?
    var ink: UIColor

    func makeUIView(context: Context) -> Canvas { Canvas() }
    func updateUIView(_ view: Canvas, context: Context) {
        guard view.layout !== layout || view.page != page || view.mark != mark else { return }
        view.mark = mark
        view.ink = ink
        view.layout = layout
        view.page = page
        view.setNeedsDisplay()
    }

    final class Canvas: UIView {
        var layout: BookLayout?
        var page = -1
        var mark: NSRange?
        var ink = UIColor.white
        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            backgroundColor = .clear
            contentMode = .redraw
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ rect: CGRect) {
            guard let context = UIGraphicsGetCurrentContext() else { return }
            if let mark, let boxes = layout?.boxes(mark, on: page) {
                context.setFillColor(ink.withAlphaComponent(0.2).cgColor)
                for box in boxes { context.addPath(UIBezierPath(roundedRect: box.insetBy(dx: -8, dy: -3), cornerRadius: 8).cgPath) }
                context.fillPath()
            }
            layout?.draw(page, in: context)
        }
    }
}

private struct BookPicture: View {
    let model: BookReaderModel
    let address: String
    let part: Int
    let ink: Color
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failed { Image(systemName: "photo").font(.system(size: 80, weight: .light)).foregroundStyle(ink.opacity(0.4)) }
        }
        .task(id: "\(part)|\(address)") {
            image = nil
            failed = false
            let reading = model.reading
            let found = await Task.detached { await reading.image(address, part: part).flatMap { ImageLoader.downsample($0, maxPixel: 1600) } }.value
            guard !Task.isCancelled else { return }
            image = found
            failed = found == nil
        }
    }
}
