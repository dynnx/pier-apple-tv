import SwiftUI

// MARK: - Titles

/// The title at the top of a room, with room for buttons or chips on the right. `RoomTitle` looks like this in Studio.
///
///     StudioPageHeader(title: "Library", subtitle: "128 titles") { StudioIconButton(symbol: "arrow.up.arrow.down", label: "Sort") { … } }
struct StudioPageHeader<Actions: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var actions: () -> Actions
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.studioTitle(Studio.titleSize)).foregroundStyle(theme.ink)
                if let subtitle { Text(subtitle).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 20)
            actions()
        }
        .padding(.horizontal, Metrics.gutter)
    }
}

extension StudioPageHeader where Actions == EmptyView {
    init(title: String, subtitle: String? = nil) { self.init(title: title, subtitle: subtitle) { EmptyView() } }
}

/// The title over a row of cards. `RowHeader` looks like this in Studio.
struct StudioRowHeader: View {
    let title: String
    var subtitle: String? = nil
    /// The margin of the rows it stands with, unless given.
    var inset: CGFloat? = nil
    @Environment(\.rowGutter) private var gutter
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).font(.studioTitle(Studio.sectionSize)).foregroundStyle(theme.ink)
            if let subtitle { Text(subtitle).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted) }
        }
        .lineLimit(1)
        .padding(.horizontal, inset ?? gutter)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A titled rail of any cards, with room for their focus ring. (`MediaRow` and `CardRow` do the same for lists of data.)
///
///     StudioRow(title: "Continue watching") { ForEach(items) { StudioWideCard(…) } }
struct StudioRow<Cards: View>: View {
    var title: String? = nil
    var subtitle: String? = nil
    var spacing: CGFloat = Studio.cardGap
    @ViewBuilder var cards: () -> Cards
    @Environment(\.rowGutter) private var gutter

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.headerGap) {
            if let title { StudioRowHeader(title: title, subtitle: subtitle) }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: spacing, content: cards)
                    .padding(.horizontal, gutter)
                    .padding(.vertical, 34)
            }
            .scrollClipDisabled(gutter == Metrics.gutter)
            .padding(.vertical, -34)
        }
        .focusSection()
    }
}

// MARK: - Hero

/// Wide artwork that melts into the page at the left and bottom. `HeroBackdrop` looks like this in Studio.
struct StudioHeroArt: View {
    let url: URL?
    var height: CGFloat = Metrics.heroHeight
    /// For words that start further in, such as next to a poster.
    var wideText = false
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            RemoteImage(url: url, maxPixel: 1920) { Color.clear }
                .id(url)
                .transition(.opacity)
                .mask {
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.5),
                                           .init(color: .black.opacity(0.45), location: 0.76), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
            // Keeps the words on the left readable on bright artwork.
            LinearGradient(stops: wideText
                           ? [.init(color: theme.canvas.opacity(0.88), location: 0), .init(color: theme.canvas.opacity(0.76), location: 0.55),
                              .init(color: theme.canvas.opacity(0.6), location: 0.75), .init(color: theme.canvas.opacity(0), location: 0.97)]
                           : [.init(color: theme.canvas.opacity(0.85), location: 0), .init(color: theme.canvas.opacity(0.55), location: 0.32),
                              .init(color: theme.canvas.opacity(0), location: 0.66)], startPoint: .leading, endPoint: .trailing)
                .mask { LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipped()
        .padding(.horizontal, -Metrics.roomInset)
        .animation(.studio(0.4), value: url)
        .accessibilityHidden(true)
    }
}

/// The top of a room: artwork, a quiet line, the title or its logo, facts, buttons, and dots when there are several.
/// Changing `item` is up to the page.
///
///     StudioHero(item: item, eyebrow: "Continue watching", detail: "Season 1, Episode 4", progress: 0.4, index: i, count: 5) {
///         Button { … } label: { Label("Resume", systemImage: "play.fill") }.buttonStyle(.studio(.primary, size: .large))
///     }
struct StudioHero<Actions: View>: View {
    let item: MediaItem
    var eyebrow: String? = nil
    var detail: String? = nil
    var progress: Double? = nil
    var overviewLines = 2
    var index = 0
    var count = 0
    var height: CGFloat = 720
    @ViewBuilder var actions: () -> Actions
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Spacer(minLength: 0)
            StudioHeroText(item: item, eyebrow: eyebrow, detail: detail, progress: progress, overviewLines: overviewLines)
                .id(item.id)
                .transition(.opacity)
            HStack(spacing: 20) {
                actions()
                Spacer(minLength: 0)
                if count > 1 {
                    HStack(spacing: 8) {
                        ForEach(0..<count, id: \.self) { i in
                            Capsule().fill(theme.ink.opacity(i == index ? 0.95 : 0.35)).frame(width: i == index ? 28 : 8, height: 8)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .focusSection()
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.bottom, 24)
        .frame(height: height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { StudioHeroArt(url: item.backdrop ?? item.poster, height: height) }
    }
}

/// The words of a hero. `HeroInfo` looks like this in Studio.
struct StudioHeroText: View {
    let item: MediaItem
    /// "Continue watching", and after a slash `detail`, "Season 1, Episode 4".
    var eyebrow: String? = nil
    var detail: String? = nil
    var progress: Double? = nil
    var overviewLines = 3
    var maxWidth: CGFloat = 820
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if eyebrow != nil || detail != nil {
                HStack(spacing: 12) {
                    if let eyebrow { Text(eyebrow).foregroundStyle(theme.ink.opacity(0.88)) }
                    if eyebrow != nil, detail != nil { Text("/").foregroundStyle(theme.ink.opacity(0.35)) }
                    if let detail { Text(detail).foregroundStyle(theme.ink.opacity(0.7)) }
                }
                .font(.studio(Studio.metaSize, .medium)).lineLimit(1)
            }
            if let logo = item.logo {
                StudioLogo(url: logo, box: CGSize(width: 560, height: 170)) { name }
                    .accessibilityLabel(item.title)
            } else {
                name
            }
            FactsLine(item: item)
            if let overview = item.overview, !overview.isEmpty, overviewLines > 0 {
                Text(overview).font(.studio(Studio.bodySize)).foregroundStyle(theme.ink.opacity(0.74)).lineLimit(overviewLines).lineSpacing(4)
            }
            if let progress, progress > 0 { StudioProgress(fraction: progress, height: 6).frame(width: 340).padding(.top, 4) }
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
    }

    private var name: some View {
        Text(item.title).font(.studioTitle(Studio.heroSize)).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.6)
    }
}

/// A title's logo, as large as its box allows; the name until it is there, or when it can't be had.
struct StudioLogo<Name: View>: View {
    let url: URL
    let box: CGSize
    var alignment: Alignment = .bottomLeading
    @ViewBuilder var name: () -> Name
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: alignment) {
            if let image = image ?? TitleLogos.cached(url) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: box.width, maxHeight: box.height, alignment: alignment)
            } else {
                name()
            }
        }
        .task(id: url) {
            image = nil
            image = await TitleLogos.load(url)
        }
    }
}

/// Logos made ready for a dark page: empty edges cut off, so they line up with the text and don't end up tiny,
/// and black letters turned white.
@MainActor
enum TitleLogos {
    private static let maxPixel: CGFloat = 900
    private static let ready: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 80
        return cache
    }()

    static func cached(_ url: URL) -> UIImage? { ready.object(forKey: url as NSURL) }

    static func load(_ url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        guard let image = await ImageLoader.shared.load(url, maxPixel: maxPixel) else { return nil }
        let logo = await Task.detached(priority: .userInitiated) { prepared(image) }.value
        ready.setObject(logo, forKey: url as NSURL)
        return logo
    }

    nonisolated private static func prepared(_ image: UIImage) -> UIImage {
        guard let picture = image.cgImage else { return image }
        let width = picture.width, height = picture.height
        guard width > 8, height > 8, width * height < 4_000_000,
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        canvas.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let bytes = canvas.data?.assumingMemoryBound(to: UInt8.self) else { return image }
        var left = width, right = -1, top = height, bottom = -1, solid = 0, bright = 0
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4, alpha = bytes[i + 3]
                guard alpha > 24 else { continue }
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                guard alpha > 140 else { continue }
                solid += 1
                if max(bytes[i], bytes[i + 1], bytes[i + 2]) > 90 { bright += 1 }
            }
        }
        guard right - left > 8, bottom - top > 8 else { return image }
        let box = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        // Letters only: a solid dark plate would become a white one.
        if bright * 25 < solid, solid < Int(box.width * box.height) * 7 / 10 {
            canvas.setBlendMode(.sourceIn)
            canvas.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard let out = canvas.makeImage()?.cropping(to: box) else { return image }
        return UIImage(cgImage: out)
    }
}

// MARK: - Groups and rows

extension EnvironmentValues {
    /// Inside a `StudioGroup` a row has no fill of its own.
    @Entry var studioGrouped = false
}

/// A titled flat card around rows, with hairlines between them. Put `ToggleRow`, `PickerRow`, `SettingsLinkRow` or any
/// button with `ListRowButtonStyle` inside.
///
///     StudioGroup("Playback", footer: "Applies to every profile.") { ToggleRow(title: "Play the next episode", isOn: $next) }
struct StudioGroup<Rows: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var rows: () -> Rows
    @Environment(\.theme) private var theme

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder rows: @escaping () -> Rows) {
        self.title = title; self.footer = footer; self.rows = rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title { Text(title).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(theme.ink).padding(.leading, 8).accessibilityAddTraits(.isHeader) }
            VStack(spacing: 0) {
                Group(subviews: rows()) { subviews in
                    ForEach(Array(subviews.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Rectangle().fill(theme.edgeSoft).frame(height: 1).padding(.horizontal, 28) }
                        row
                    }
                }
            }
            .environment(\.studioGrouped, true)
            .padding(8)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: Studio.groupRadius, style: .continuous))
            if let footer {
                Text(footer).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What lies in a row: anything on the left, two lines, anything on the right. Use it as the label of a button with
/// `ListRowButtonStyle`; its texts turn dark by themselves when the row has focus.
///
///     StudioRowLabel(title: "Chapter 12", detail: "Yesterday") { cover } trailing: { StudioSwitch(isOn: read) }
struct StudioRowLabel<Leading: View, Trailing: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 22) {
            leading()
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.studio(Studio.labelSize, .medium)).lineLimit(1)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.studio(20)).lineLimit(2).foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkMuted)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 16)
            trailing()
        }
    }
}

struct StudioListRowBody: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.studioGrouped) private var grouped
    @Environment(\.theme) private var theme

    var body: some View {
        configuration.label
            .foregroundStyle(focused ? theme.canvas : theme.ink)
            .environment(\.rowIsFocused, focused)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .background(focused ? theme.ink : (selected ? theme.raised : (grouped ? .clear : theme.surface)),
                        in: RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(focused && !Studio.reduceMotion ? 1.012 : 1)
            .animation(.studio(0.15), value: focused)
    }
}

// MARK: - Empty, dialogs, panels

/// Nothing here, an error, or a sign-in that is needed. `StatusView` looks like this in Studio.
struct StudioEmpty: View {
    let symbol: String
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 36, weight: .regular)).foregroundStyle(theme.inkMuted)
                .frame(width: 96, height: 96).background(theme.elevated, in: Circle()).padding(.bottom, 12)
            Text(title).font(.studio(30, .semibold)).foregroundStyle(theme.ink)
            if let message { Text(message).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted).lineSpacing(4).frame(maxWidth: 820) }
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(.studio(.primary)).padding(.top, 20) }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(60)
    }
}

extension View {
    /// The surface of menus, dialogs and panels: flat, one step lighter than the page, with a hairline.
    func studioPanel(radius: CGFloat = Studio.panelRadius) -> some View { modifier(StudioPanel(radius: radius)) }
}

private struct StudioPanel: ViewModifier {
    let radius: CGFloat
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(theme.elevated, in: shape)
            .overlay { shape.strokeBorder(theme.edge, lineWidth: 1) }
            .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
    }
}

/// A dialog or menu in the middle of a dimmed page: title, message, then rows or buttons. Show it in a `fullScreenCover`
/// with `.presentationBackground(.clear)`, so focus stays inside and Back closes it.
///
///     StudioDialog(title: "Remove from Library?", message: "Your progress stays.") {
///         Button("Remove", role: .destructive) { … }.buttonStyle(.studio(.danger))
///         Button("Cancel") { dismiss() }.buttonStyle(.studio())
///     }
struct StudioDialog<Content: View>: View {
    var title: String? = nil
    var message: String? = nil
    var width: CGFloat = 760
    @ViewBuilder var content: () -> Content
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            Studio.scrim.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                if let title { Text(title).font(.studioTitle(34)).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader) }
                if let message {
                    Text(message).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 16, content: content)
                    .environment(\.studioGrouped, true)
                    .padding(.top, title == nil && message == nil ? 0 : 20)
            }
            .padding(44)
            .frame(width: width, alignment: .leading)
            .studioPanel()
        }
    }
}
