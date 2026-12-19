import SwiftUI

// MARK: - On top of artwork

/// A dark translucent pill on artwork ("24 min left", "New", "8.9").
struct StudioBadge: View {
    let text: String
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .semibold)) }
            Text(text).font(.studio(Studio.microSize, .semibold)).monospacedDigit().lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 13)
        .frame(height: 34)
        .background(Studio.onArt, in: Capsule())
    }
}

/// The thin white progress line. White on purpose: it lies on artwork in every theme.
struct StudioProgress: View {
    /// 0…1.
    let fraction: Double
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(.white).frame(width: max(height, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Everything that can lie on a card's artwork. `CardMarks` looks like this in Studio.
struct StudioCardMarks: View {
    var progress: Double? = nil
    var timeLeft: String? = nil
    var badge: String? = nil
    var watched = false
    var rating: Double? = nil

    private var hasProgress: Bool { (progress ?? 0) > 0 }

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top) {
                if let badge { StudioBadge(text: badge) }
                Spacer(minLength: 0)
                if watched {
                    Image(systemName: "checkmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 34, height: 34).background(Studio.onArt, in: Circle())
                        .accessibilityLabel("Watched")
                } else if let rating, rating > 0 {
                    StudioBadge(text: String(format: "%.1f", rating), symbol: "star.fill")
                }
            }
            Spacer(minLength: 0)
            if let timeLeft { HStack { Spacer(minLength: 0); StudioBadge(text: timeLeft) } }
            if hasProgress, let progress { StudioProgress(fraction: progress) }
        }
        .padding(12)
    }
}

// MARK: - Cards

/// Artwork as a button: clipped, no border, ring and lift on focus. `CardButtonStyle` looks like this in Studio.
struct StudioCardStyle: ButtonStyle {
    var radius: CGFloat = Studio.cardRadius
    var scale: CGFloat = Studio.cardLift
    func makeBody(configuration: Configuration) -> some View { StudioCardBody(configuration: configuration, radius: radius, scale: scale) }
}

private struct StudioCardBody: View {
    let configuration: ButtonStyle.Configuration
    let radius: CGFloat
    let scale: CGFloat
    @Environment(\.isFocused) private var focused

    var body: some View {
        configuration.label
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .studioFocus(focused, pressed: configuration.isPressed, radius: radius, scale: scale, shadow: true)
    }
}

/// A Top 10 numeral in Studio: large, solid and quiet, tucked behind the poster's left edge.
struct StudioRank: ViewModifier {
    /// Numbered posters are a little smaller, so ten of them don't outgrow the rows around them.
    static let poster = CGSize(width: 210, height: 315)

    let rank: Int
    let size: CGSize
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let text = size.height * 0.56, room = size.width * (rank >= 10 ? 0.74 : 0.44)
        content
            .padding(.leading, room)
            .background(alignment: .topLeading) {
                Text("\(rank)")
                    .font(.system(size: text, weight: .bold)).tracking(-text * 0.08)
                    .foregroundStyle(theme.canvas.mix(with: theme.ink, by: 0.26, in: .device))
                    .lineLimit(1).fixedSize()
                    .frame(width: room + 12, height: size.height, alignment: .bottomTrailing)
                    .offset(y: text * 0.24)
                    .accessibilityHidden(true)
            }
    }
}

/// Artwork in a fixed frame. The picture fills and is cropped, so a wide one never stretches a poster card.
/// `fallback` shows when there is no `image` or it can't be loaded; then the name on a flat tile.
struct StudioArt: View {
    let title: String
    let image: URL?
    var fallback: URL? = nil
    /// When `image` is this episode's picture: another source is asked for one before `fallback` is left standing.
    var episode: Episode? = nil
    let size: CGSize
    @Environment(\.theme) private var theme

    var body: some View {
        theme.elevated
            .overlay {
                RemoteImage(url: image ?? fallback, maxPixel: max(size.width, size.height) * 2) {
                    if image != nil, let fallback {
                        RemoteImage(url: fallback, maxPixel: max(size.width, size.height) * 2) { name }
                    } else {
                        name
                    }
                }
                .still(of: episode)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
    }

    private var name: some View {
        Text(title).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted)
            .multilineTextAlignment(.center).lineLimit(4).padding(16)
    }
}

/// The two lines under a card: name, and a quieter line whose first word (`tag`, "S2 E4") is a little brighter.
struct StudioCardText: View {
    let title: String
    var tag: String? = nil
    var detail: String? = nil
    let width: CGFloat
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.studio(22, .medium)).foregroundStyle(theme.ink)
            if tag != nil || !(detail ?? "").isEmpty {
                HStack(spacing: 10) {
                    if let tag { Text(tag).foregroundStyle(theme.ink.opacity(0.8)).fixedSize() }
                    if let detail, !detail.isEmpty { Text(detail).foregroundStyle(theme.inkMuted) }
                }
                .font(.studio(Studio.metaSize))
            }
        }
        .lineLimit(1)
        .frame(width: width, alignment: .leading)
    }
}

/// A 2:3 poster. `PosterCard` looks like this in Studio; use this one for things that are no `MediaItem`.
///
///     StudioPosterCard(title: book.title, detail: book.author, image: book.cover) { open(book) }
struct StudioPosterCard: View {
    let title: String
    var detail: String? = nil
    let image: URL?
    var fallback: URL? = nil
    var progress: Double? = nil
    var timeLeft: String? = nil
    var badge: String? = nil
    var watched = false
    var rating: Double? = nil
    var size: CGSize = Metrics.posterSize
    /// Name and detail under the artwork.
    var showsTitle = true
    var onFocus: (() -> Void)? = nil
    let action: () -> Void

    var body: some View {
        StudioCard(title: title, detail: detail, image: image, fallback: fallback, size: size, showsTitle: showsTitle,
                   marks: StudioCardMarks(progress: progress, timeLeft: timeLeft, badge: badge, watched: watched, rating: rating),
                   onFocus: onFocus, action: action)
    }
}

/// The 16:9 card of Continue Watching, episodes, channels and videos. `LandscapeCard` looks like this in Studio.
///
///     StudioWideCard(title: "Severance", tag: "S2 E4", detail: "Woe's Hollow", image: still, progress: 0.4, timeLeft: "23 min left") { play() }
struct StudioWideCard: View {
    let title: String
    var tag: String? = nil
    var detail: String? = nil
    let image: URL?
    var fallback: URL? = nil
    var progress: Double? = nil
    var timeLeft: String? = nil
    var badge: String? = nil
    var watched = false
    var rating: Double? = nil
    var size: CGSize = Metrics.landscapeSize
    var onFocus: (() -> Void)? = nil
    let action: () -> Void

    var body: some View {
        StudioCard(title: title, tag: tag, detail: detail, image: image, fallback: fallback, size: size, showsTitle: true,
                   marks: StudioCardMarks(progress: progress, timeLeft: timeLeft, badge: badge, watched: watched, rating: rating),
                   onFocus: onFocus, action: action)
    }
}

private struct StudioCard: View {
    let title: String
    var tag: String? = nil
    var detail: String? = nil
    let image: URL?
    let fallback: URL?
    let size: CGSize
    let showsTitle: Bool
    let marks: StudioCardMarks
    let onFocus: (() -> Void)?
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Button(action: action) {
                StudioArt(title: title, image: image, fallback: fallback, size: size).overlay { marks }
            }
            .buttonStyle(StudioCardStyle())
            .focused($focused)
            .accessibilityLabel([title, tag, detail, marks.timeLeft, marks.badge].compactMap { $0 }.joined(separator: ", "))
            if showsTitle { StudioCardText(title: title, tag: tag, detail: detail, width: size.width).accessibilityHidden(true) }
        }
        .onChange(of: focused) { _, now in if now { onFocus?() } }
    }
}

// MARK: - Loading

/// A flat block that breathes while something loads.
struct StudioSkeleton: View {
    var radius: CGFloat = Studio.cardRadius
    @Environment(\.theme) private var theme
    @State private var dim = false

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(theme.elevated)
            .opacity(dim ? 0.5 : 1)
            .onAppear {
                guard !Studio.reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
            }
            .accessibilityHidden(true)
    }
}

/// A row of cards loading. `RowSkeleton` looks like this in Studio.
struct StudioRowSkeleton: View {
    var title: String? = nil
    var size: CGSize = Metrics.posterSize
    /// Lines under the cards, for rows that show names.
    var showsTitles = false
    @Environment(\.rowGutter) private var gutter

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.headerGap) {
            if let title {
                StudioRowHeader(title: title)
            } else {
                StudioSkeleton(radius: 8).frame(width: 280, height: 32).padding(.horizontal, gutter)
            }
            HStack(alignment: .top, spacing: Studio.cardGap) {
                ForEach(0..<max(2, Int(1900 / size.width) + 1), id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 20) {
                        StudioSkeleton().frame(width: size.width, height: size.height)
                        if showsTitles { StudioSkeleton(radius: 6).frame(width: size.width * 0.6, height: 20) }
                    }
                }
            }
            .padding(.horizontal, gutter)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }
}
