import SwiftUI

enum PlayPickerFocus: Hashable {
    case row(String)
    case autoPrimary
    case autoSecondary
    case emptyAction
}

enum PlayPickerFormat {
    /// "43:10", "1:02:33"
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// The facts of a stream as short badges, leaving out what its title line already says.
    static func badges(for stream: RankedStream, configured: [DebridService]) -> [String] {
        if stream.offer.youtubeVideo != nil { return [StreamDisplay.youTubeNote] }
        let facts = stream.facts
        var out: [String] = [facts.resolution.rawValue]
        if let hdr = facts.hdr { out.append(hdr.displayName) }
        if facts.source != .other { out.append(facts.source.rawValue) }
        if facts.videoCodec != .other { out.append(facts.videoCodec.rawValue) }
        if facts.audio.codec != .other {
            out.append([facts.audio.codec.rawValue, facts.audio.channelLayout].compactMap { $0 }.joined(separator: " "))
        } else if let layout = facts.audio.channelLayout {
            out.append(layout)
        }
        if let edition = facts.edition?.nilIfEmpty { out.append(edition.capitalized) }
        if !facts.languages.isEmpty {
            let shown = facts.languages.prefix(2).joined(separator: ", ")
            out.append(facts.languages.count > 2 ? "\(shown) +\(facts.languages.count - 2)" : shown)
        }
        if let size = facts.size { out.append(StreamFormat.bytes(size)) }
        if stream.isTorrent, let seeders = facts.seeders { out.append(seeders == 1 ? "1 seed" : "\(seeders) seeds") }
        out.append(stream.isTorrent ? "Torrent" : "Direct link")
        let title = stream.titleLine.lowercased()
        var seen: Set<String> = []
        return out.filter { !title.contains($0.lowercased()) && seen.insert($0).inserted }
    }

    /// Studio: the same facts as one quiet line, without what has its own place in the row.
    static func words(for stream: RankedStream, configured: [DebridService]) -> String {
        let placed = [stream.facts.resolution.rawValue, stream.facts.hdr?.displayName, stream.facts.size.map { StreamFormat.bytes($0) }]
        return badges(for: stream, configured: configured).filter { !placed.contains($0) }.joined(separator: ", ")
    }

    /// "Real-Debrid" when a configured service holds the torrent, "Instant" for other instant streams.
    static func cachedLabel(for stream: RankedStream, configured: [DebridService]) -> String? {
        guard stream.isCached else { return nil }
        guard stream.isTorrent else { return "Instant" }
        let holders = configured.filter { stream.facts.cached[$0] == true || stream.facts.cacheVerified.contains($0) }
        return holders.first.map { "Cached on \($0.name)" } ?? "Cached"
    }
}

/// A small non-interactive capsule.
struct PlayBadge: View {
    let text: String
    var symbol: String? = nil
    var emphasized = false
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .medium)) }
            Text(text).font(.studio(Studio.microSize, .medium)).lineLimit(1)
        }
        .foregroundStyle(focused ? theme.canvas : theme.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background((focused ? theme.canvas : theme.ink).opacity(0.12), in: Capsule())
    }

    private var classic: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 15, weight: .bold)) }
            Text(text).font(.harborTiny).lineLimit(1)
        }
        .foregroundStyle(focused ? theme.canvas : (emphasized ? theme.accent : theme.inkMuted))
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background((focused ? theme.canvas.opacity(0.14) : (emphasized ? theme.accentSoft : theme.raised.opacity(0.9))),
                    in: Capsule(style: .continuous))
    }
}

extension View {
    /// Studio: the sources are one flat list with hairlines instead of a card each.
    @ViewBuilder func playListRow(isFirst: Bool) -> some View {
        if Studio.on { modifier(PlayListRow(isFirst: isFirst)) } else { self }
    }
}

private struct PlayListRow: ViewModifier {
    let isFirst: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .environment(\.studioGrouped, true)
            .padding(.vertical, 2)
            .background(alignment: .top) {
                if !isFirst { Rectangle().fill(theme.edgeSoft).frame(height: 1).padding(.horizontal, 24) }
            }
    }
}

/// Studio's source: the quality on the left, what the file is in the middle, its size and how fast it starts on the right.
private struct PlayStudioRowLabel: View {
    var quality: String? = nil
    var qualityDetail: String? = nil
    /// In place of the quality.
    var symbol: String? = nil
    let title: String
    var badge: (text: String, symbol: String)? = nil
    var facts = ""
    let footnote: String
    var footnoteSymbol: String? = nil
    var footnoteLines = 1
    var hasFailed = false
    var size: String? = nil
    var ready: String? = nil
    var playable = true
    /// Opens another app instead of playing here.
    var leaves = false
    let isResolving: Bool
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    private var secondary: Color { focused ? theme.canvas.opacity(0.72) : theme.inkMuted }

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 2) {
                if let symbol { Image(systemName: symbol).font(.system(size: 28, weight: .regular)).foregroundStyle(secondary) }
                if let quality { Text(quality).font(.studio(Studio.bodySize, .semibold)) }
                if let qualityDetail { Text(qualityDetail).font(.studio(Studio.microSize)).foregroundStyle(secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: 116, alignment: .leading)
            .opacity(playable ? 1 : 0.55)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 12) {
                    Text(title).font(.studio(Studio.labelSize, .semibold)).lineLimit(1)
                    if let badge { PlayBadge(text: badge.text, symbol: badge.symbol).fixedSize() }
                }
                .opacity(playable ? 1 : 0.55)
                if !facts.isEmpty {
                    Text(facts).font(.studio(Studio.metaSize)).foregroundStyle(secondary).lineLimit(1).opacity(playable ? 1 : 0.55)
                }
                if !footnote.isEmpty { note }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                if let size { Text(size).font(.studio(Studio.metaSize, .medium)).monospacedDigit() }
                if let ready {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.fill").font(.system(size: 14))
                        Text(ready).font(.studio(Studio.microSize, .medium))
                    }
                }
            }
            .lineLimit(1)
            .fixedSize()

            Group {
                if isResolving {
                    PlayerRowSpinner()
                } else {
                    Image(systemName: leaves ? "arrow.up.forward" : playable ? "play.fill" : "lock.fill").font(.system(size: 20, weight: .medium))
                        .foregroundStyle(focused ? theme.canvas : theme.inkMuted)
                }
            }
            .frame(width: 36)
        }
    }

    private var note: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let footnoteSymbol { Image(systemName: footnoteSymbol).font(.system(size: 17)) }
            Text(footnote).lineLimit(footnoteLines).truncationMode(.middle)
        }
        .font(.studio(Studio.microSize))
        .foregroundStyle(hasFailed && !focused ? theme.danger : secondary)
    }
}

/// One stream in the picker.
struct PlayStreamRow: View {
    let stream: RankedStream
    let model: StreamPickerModel
    var focus: FocusState<PlayPickerFocus?>.Binding
    let onRemedy: (String) -> Void
    @Environment(\.navigate) private var navigate

    var body: some View {
        let playable = stream.playability.isPlayable
        Button {
            if let video = stream.offer.youtubeVideo {
                model.cancelAuto()
                SportsHandoff.youtube(id: video, start: 0, title: model.item.title) { navigate($0) }
            } else if !playable, let reason = stream.playability.reason, let remedy = StreamPickerModel.remedy(for: reason) {
                onRemedy(remedy.section)
            } else {
                model.select(stream)
            }
        } label: {
            PlayStreamRowLabel(stream: stream,
                               configured: model.feed?.preferences.activeDebrids ?? [],
                               isResolving: model.resolvingID == stream.id,
                               resolvingCaption: model.resolvingCaption,
                               hasFailed: model.failedIDs.contains(stream.id),
                               playedLast: model.wasPlayedLast(stream))
        }
        .buttonStyle(ListRowButtonStyle(selected: stream.isBestPick))
        .focused(focus, equals: .row(stream.id))
    }
}

private struct PlayStreamRowLabel: View {
    let stream: RankedStream
    let configured: [DebridService]
    let isResolving: Bool
    let resolvingCaption: String?
    let hasFailed: Bool
    let playedLast: Bool
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    private var secondary: Color { focused ? theme.canvas.opacity(0.72) : theme.inkMuted }

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let isYouTube = stream.offer.youtubeVideo != nil
        let playable = stream.playability.isPlayable || isYouTube
        let note = self.note(playable: playable)
        return PlayStudioRowLabel(quality: isYouTube ? nil : stream.facts.resolution.rawValue, qualityDetail: stream.facts.hdr?.displayName,
                                  symbol: isYouTube ? "play.rectangle" : nil,
                                  title: stream.titleLine, badge: playedLast ? ("Played last", "clock.arrow.circlepath") : nil,
                                  facts: PlayPickerFormat.words(for: stream, configured: configured),
                                  footnote: note.text, footnoteSymbol: note.symbol, footnoteLines: playable ? 1 : 2,
                                  hasFailed: hasFailed && !isResolving, size: stream.facts.size.map { StreamFormat.bytes($0) },
                                  ready: PlayPickerFormat.cachedLabel(for: stream, configured: configured),
                                  playable: playable, leaves: isYouTube, isResolving: isResolving)
    }

    private func note(playable: Bool) -> (text: String, symbol: String?) {
        if isResolving, let resolvingCaption { return (resolvingCaption, nil) }
        if hasFailed { return ("Unavailable, try another", "exclamationmark.triangle.fill") }
        if !playable, let reason = stream.playability.reason { return (reasonText(reason), "exclamationmark.circle") }
        return ([stream.addon.name, stream.facts.releaseGroup, stream.filename].compactMap { $0?.nilIfEmpty }.joined(separator: " · "), nil)
    }

    private func reasonText(_ reason: String) -> String {
        guard let remedy = StreamPickerModel.remedy(for: reason) else { return reason }
        return "\(reason). Select to \(remedy.label.prefix(1).lowercased() + remedy.label.dropFirst())."
    }

    private var classic: some View {
        let isYouTube = stream.offer.youtubeVideo != nil
        let playable = stream.playability.isPlayable || isYouTube
        return HStack(alignment: .center, spacing: 24) {
            Text(stream.offer.youtubeVideo == nil ? stream.tier.label : "YouTube")
                .font(.harborCaption).fontWeight(.bold).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 132)
                .padding(.vertical, 10)
                .background((focused ? theme.canvas.opacity(0.14) : theme.raised), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text(stream.titleLine).font(.harborLabel).fontWeight(.semibold).lineLimit(1)
                    if stream.isBestPick { PlayBadge(text: "Best pick", symbol: "star.fill", emphasized: true) }
                    if playedLast { PlayBadge(text: "Played last", symbol: "clock.arrow.circlepath") }
                }
                HStack(spacing: 8) {
                    if let cached = PlayPickerFormat.cachedLabel(for: stream, configured: configured) {
                        PlayBadge(text: cached, symbol: "bolt.fill", emphasized: true)
                    }
                    ForEach(PlayPickerFormat.badges(for: stream, configured: configured), id: \.self) { PlayBadge(text: $0) }
                }
                footnote(playable: playable)
            }
            .opacity(playable ? 1 : 0.5)

            Spacer(minLength: 12)
            if isResolving {
                ProgressView()
            } else {
                Image(systemName: isYouTube ? "arrow.up.forward" : playable ? "play.fill" : "lock.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkSubtle)
            }
        }
    }

    @ViewBuilder
    private func footnote(playable: Bool) -> some View {
        if isResolving, let resolvingCaption {
            Text(resolvingCaption).font(.harborCaption).foregroundStyle(secondary).lineLimit(1)
        } else if hasFailed {
            Label("Unavailable, try another", systemImage: "exclamationmark.triangle.fill")
                .font(.harborCaption).foregroundStyle(focused ? theme.canvas : theme.danger).lineLimit(1)
        } else if !playable, let reason = stream.playability.reason {
            let remedy = StreamPickerModel.remedy(for: reason)
            Label(remedy.map { "\(reason). Select to \($0.label.prefix(1).lowercased() + $0.label.dropFirst())." } ?? reason,
                  systemImage: "exclamationmark.circle")
                .font(.harborCaption).foregroundStyle(secondary).lineLimit(2)
        } else {
            Text([stream.addon.name, stream.facts.releaseGroup, stream.filename].compactMap { $0?.nilIfEmpty }.joined(separator: " · "))
                .font(.harborCaption).foregroundStyle(secondary).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// A copy of the title on one of the user's media servers.
struct PlayServerRow: View {
    let copy: MediaServerCopy
    let model: StreamPickerModel
    var focus: FocusState<PlayPickerFocus?>.Binding

    var body: some View {
        let id = StreamPickerModel.rowID(copy)
        Button { model.select(copy) } label: {
            PlayServerRowLabel(copy: copy, isResolving: model.resolvingID == id, resolvingCaption: model.resolvingCaption,
                               hasFailed: model.failedIDs.contains(id))
        }
        .buttonStyle(ListRowButtonStyle())
        .focused(focus, equals: .row(id))
    }
}

private struct PlayServerRowLabel: View {
    let copy: MediaServerCopy
    let isResolving: Bool
    let resolvingCaption: String?
    let hasFailed: Bool
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            let working = isResolving ? resolvingCaption : nil
            PlayStudioRowLabel(symbol: "server.rack", title: copy.title.nilIfEmpty ?? copy.connection.name,
                               footnote: working ?? (hasFailed ? "Unavailable, try another" : copy.detail),
                               footnoteSymbol: hasFailed && !isResolving ? "exclamationmark.triangle.fill" : nil,
                               hasFailed: hasFailed && !isResolving, ready: copy.willDirectPlay ? "Direct play" : "Transcode", isResolving: isResolving)
        } else {
            classic
        }
    }

    private var classic: some View {
        HStack(spacing: 24) {
            Image(systemName: "server.rack")
                .font(.system(size: 30, weight: .medium))
                .frame(width: 132)
                .padding(.vertical, 8)
                .background((focused ? theme.canvas.opacity(0.14) : theme.raised), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text(copy.title.nilIfEmpty ?? copy.connection.name).font(.harborLabel).fontWeight(.semibold).lineLimit(1)
                    PlayBadge(text: copy.willDirectPlay ? "Direct play" : "Transcode", symbol: "bolt.fill", emphasized: true)
                }
                Group {
                    if isResolving, let resolvingCaption {
                        Text(resolvingCaption)
                    } else if hasFailed {
                        Text("Unavailable, try another")
                    } else {
                        Text(copy.detail)
                    }
                }
                .font(.harborCaption).lineLimit(1)
                .foregroundStyle(focused ? theme.canvas.opacity(0.72) : (hasFailed ? theme.danger : theme.inkMuted))
            }
            Spacer(minLength: 12)
            if isResolving {
                ProgressView()
            } else {
                Image(systemName: "play.fill").font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkSubtle)
            }
        }
    }
}

/// "Torrentio  ·  24" / spinner / "none" / "failed" for one addon.
struct PlayAddonStatusChip: View {
    let status: StreamAddonStatus
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        HStack(spacing: 12) {
            Text(status.name).font(.studio(Studio.metaSize)).foregroundStyle(theme.ink)
            Spacer(minLength: 12)
            if case .failed = status.state { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 16)).foregroundStyle(theme.danger) }
            if status.state == .loading { ProgressView().scaleEffect(0.5).frame(width: 18, height: 18) }
            Text(detail).font(.studio(Studio.microSize)).foregroundStyle(theme.inkMuted).monospacedDigit()
        }
        .lineLimit(1)
        .frame(height: 30)
        .accessibilityElement(children: .combine)
    }

    private var classic: some View {
        HStack(spacing: 10) {
            switch status.state {
            case .loading:
                ProgressView().scaleEffect(0.6).frame(width: 22, height: 22)
            case .ok:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent)
            case .empty:
                Image(systemName: "minus.circle").foregroundStyle(theme.inkSubtle)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.danger)
            }
            Text(status.name).foregroundStyle(theme.ink).lineLimit(1)
            Spacer(minLength: 8)
            Text(detail).foregroundStyle(theme.inkMuted).lineLimit(1)
        }
        .font(.harborTiny)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(theme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var detail: String {
        switch status.state {
        case .loading: return "Loading"
        case .ok(let count): return count == 1 ? "1 stream" : "\(count) streams"
        case .empty: return "Nothing"
        case .failed(let failure): return failure.message
        }
    }
}

/// The same in Studio: the title over its artwork, what is about to play, and the way to the list.
struct PlayAutoStage: View {
    let model: StreamPickerModel
    var focus: FocusState<PlayPickerFocus?>.Binding
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            Spacer(minLength: 0)
            StudioHeroText(item: model.item, eyebrow: model.episode?.code, detail: model.episode?.title, overviewLines: 0)
            VStack(alignment: .leading, spacing: 10) { status }
                .frame(maxWidth: 980, alignment: .leading)
            HStack(spacing: 20) { buttons }.focusSection()
            if let resume = model.resumeSeconds { PlayResumeChoice(model: model, seconds: resume, sideBySide: true) }
        }
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    @ViewBuilder
    private var status: some View {
        switch model.auto {
        case .off:
            EmptyView()
        case .searching:
            HStack(spacing: 18) {
                ProgressView()
                headline("Finding the best source")
            }
            detail(model.summaryLine)
        case .starting(let target, _):
            let remaining = model.countdownRemaining
            headline(remaining > 0 ? "Playing in \(remaining)" : "Starting").monospacedDigit().contentTransition(.numericText())
            detail([target.title, target.detail].filter { !$0.isEmpty }.joined(separator: " · "))
        case .exhausted(let tried):
            headline("We could not find a working stream")
            detail("Pier tried \(tried) sources for \(model.item.title) and none of them played. Usually a debrid key has expired or nothing has this title cached.")
        }
    }

    private func headline(_ text: String) -> Text { Text(text).font(.studio(30, .semibold)).foregroundStyle(theme.ink) }
    private func detail(_ text: String) -> some View {
        Text(text).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted).lineSpacing(4).lineLimit(3)
    }

    @ViewBuilder
    private var buttons: some View {
        switch model.auto {
        case .off:
            EmptyView()
        case .searching:
            Button("Choose manually") { model.cancelAuto() }.buttonStyle(.studio(size: .large)).focused(focus, equals: .autoSecondary)
        case .starting:
            Button { model.playNow() } label: { Label("Play now", systemImage: "play.fill") }
                .buttonStyle(.studio(.primary, size: .large)).focused(focus, equals: .autoPrimary)
            Button("Choose manually") { model.cancelAuto() }.buttonStyle(.studio(size: .large)).focused(focus, equals: .autoSecondary)
        case .exhausted:
            Button("Browse sources") { model.browseManually() }.buttonStyle(.studio(.primary, size: .large)).focused(focus, equals: .autoSecondary)
        }
    }
}

/// "Resume from 43:10" or "Start over", for a title that was left half-way.
struct PlayResumeChoice: View {
    let model: StreamPickerModel
    let seconds: Double
    var sideBySide = false

    var body: some View {
        let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        layout {
            Chip(title: "Resume from \(PlayPickerFormat.clock(seconds))", symbol: "play.fill", selected: !model.startOver) { model.startOver = false }
            Chip(title: "Start over", symbol: "arrow.counterclockwise", selected: model.startOver) { model.startOver = true }
        }
        .focusSection()
    }
}

/// The card shown while auto-play is deciding or counting down.
struct PlayAutoCard: View {
    let model: StreamPickerModel
    var focus: FocusState<PlayPickerFocus?>.Binding
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 26) {
            switch model.auto {
            case .off:
                EmptyView()
            case .searching:
                ProgressView().scaleEffect(1.5).padding(.bottom, 6)
                Text("Finding the best source").font(.harborRowTitle).foregroundStyle(theme.ink)
                Text(model.summaryLine).font(.harborLabel).foregroundStyle(theme.inkMuted)
                Button("Choose manually") { model.cancelAuto() }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    .focused(focus, equals: .autoSecondary)
            case .starting(let target, _):
                let remaining = model.countdownRemaining
                Text(remaining > 0 ? "Playing in \(remaining)" : "Starting")
                    .font(.harborTitle).foregroundStyle(theme.ink).monospacedDigit()
                    .contentTransition(.numericText())
                VStack(spacing: 8) {
                    Text(target.title).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1)
                    Text(target.detail).font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(2).multilineTextAlignment(.center)
                }
                HStack(spacing: 24) {
                    Button { model.playNow() } label: { Label("Play now", systemImage: "play.fill") }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .focused(focus, equals: .autoPrimary)
                    Button("Choose manually") { model.cancelAuto() }
                        .buttonStyle(HarborButtonStyle(.secondary))
                        .focused(focus, equals: .autoSecondary)
                }
            case .exhausted(let tried):
                Image(systemName: "exclamationmark.triangle").font(.system(size: 64, weight: .light)).foregroundStyle(theme.inkSubtle)
                Text("We could not find a working stream").font(.harborRowTitle).foregroundStyle(theme.ink)
                Text("Pier tried \(tried) sources for \(model.item.title) and none of them played. Usually a debrid key has expired or nothing has this title cached.")
                    .font(.harborBody).foregroundStyle(theme.inkMuted).multilineTextAlignment(.center)
                Button("Browse sources") { model.browseManually() }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .focused(focus, equals: .autoSecondary)
            }
        }
        .padding(56)
        .frame(maxWidth: 900)
        .background(theme.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(theme.edgeSoft, lineWidth: 1))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusSection()
    }
}

/// An inline message above the list: a failed pick, an unplayable pick, a notice.
struct PlayPickerBanner<Actions: View>: View {
    let symbol: String
    let message: String
    var isError = false
    @ViewBuilder var actions: () -> Actions
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(isError ? theme.danger : theme.inkMuted)
                Text(message).font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.ink).lineLimit(3)
            }
            if Actions.self != EmptyView.self { HStack(spacing: 18) { actions() } }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: Studio.groupRadius, style: .continuous))
        .focusSection()
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(message, systemImage: symbol)
                .font(.harborLabel)
                .foregroundStyle(isError ? theme.danger : theme.ink)
                .lineLimit(3)
            HStack(spacing: 18) { actions() }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((isError ? theme.danger.opacity(0.12) : theme.surface.opacity(0.8)), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .focusSection()
    }
}
