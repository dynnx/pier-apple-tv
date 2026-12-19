import SwiftUI

/// Version, credit, license and third-party notices.
struct SettingsAboutSection: View {
    @Environment(\.theme) private var theme

    private static let mit = """
    MIT License

    Copyright (c) 2026 Harbor

    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated \
    documentation files (the "Software"), to deal in the Software without restriction, including without limitation the \
    rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit \
    persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE \
    WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR \
    COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR \
    OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """

    private static let notices: [(String, String)] = [
        ("MPVKit", "Video playback is built on MPVKit, which packages libmpv and FFmpeg for Apple platforms. MPVKit is distributed under the GNU Lesser General Public License (LGPL) version 3."),
        ("libmpv", "mpv, copyright the mpv developers, is used as a library under the GNU Lesser General Public License version 2.1 or later."),
        ("FFmpeg", "FFmpeg, copyright the FFmpeg developers, is used under the GNU Lesser General Public License version 2.1 or later. FFmpeg is a trademark of Fabrice Bellard."),
        ("Your rights under the LGPL", "These libraries are linked as separate frameworks. Their source code is available from their projects (github.com/mpvkit/MPVKit, mpv.io, ffmpeg.org), and you may replace them with your own builds."),
        ("Torrents", "Torrents are played with librqbit by Igor Katson (github.com/ikatson/rqbit), in places changed, under the Apache License 2.0 (apache.org/licenses/LICENSE-2.0)."),
        ("Anime4K", "Upscaling shaders by bloc97 (github.com/bloc97/Anime4K), MIT license."),
        ("Data and artwork", "Metadata and images come from the services you connect: TMDB, Cinemeta, Fanart.tv, OMDb, MDBList, Trakt, Simkl, Kitsu, AniList and the addons you install. This product uses the TMDB API but is not endorsed or certified by TMDB."),
        ("Addons", "Pier shows what the addons you install provide. It hosts no content and is not affiliated with Stremio or any addon author."),
    ]

    var body: some View {
        SettingsStack {
            HStack(alignment: .center, spacing: 50) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 20) {
                        Image(decorative: "HarborMark").renderingMode(.template).resizable().scaledToFit()
                            .frame(width: Studio.on ? 72 : 84, height: Studio.on ? 72 : 84).foregroundStyle(Studio.on ? theme.ink : theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Pier for Apple TV").font(.harborRowTitle).foregroundStyle(theme.ink)
                            Text("Version \(SettingsAppInfo.version) (\(SettingsAppInfo.build))").font(.harborLabel).foregroundStyle(theme.inkMuted)
                        }
                    }
                    Text("Pier is based on Harbor by HarborCommunity (MIT license). It is not the official Harbor.")
                        .font(Studio.on ? .studio(Studio.labelSize) : .harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                    Text("github.com/HarborCommunity/Harbor").font(.harborLabel).foregroundStyle(theme.ink)
                }
                Spacer(minLength: 0)
                VStack(spacing: 10) {
                    QRCodeView(string: SettingsAppInfo.discordURL, size: 210)
                    Text("Pier on Discord").font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
                }
                VStack(spacing: 10) {
                    QRCodeView(string: SettingsAppInfo.upstreamURL, size: 210)
                    Text("The Harbor project").font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
                }
            }
            .settingsPanel()
            .padding(.bottom, 12)
            .settingsBlock()

            SettingsHeading("License")
            SettingsLinkRow(symbol: "doc.text", title: "MIT license", detail: "The license Pier and Harbor are released under") {
                Route(id: "settings-license") { SettingsLongTextScreen(title: "MIT license", paragraphs: [("", Self.mit)]) }
            }
            SettingsLinkRow(symbol: "shippingbox", title: "Third-party notices", detail: "MPVKit, libmpv, FFmpeg and data sources") {
                Route(id: "settings-notices") { SettingsLongTextScreen(title: "Third-party notices", paragraphs: Self.notices) }
            }
        }
    }
}

/// A scrolling page of text. Each paragraph is focusable so the remote can move through it.
struct SettingsLongTextScreen: View {
    let title: String
    let paragraphs: [(String, String)]
    @Environment(\.theme) private var theme

    private var blocks: [(String, String)] {
        paragraphs.flatMap { heading, text -> [(String, String)] in
            let parts = text.components(separatedBy: "\n\n")
            return parts.enumerated().map { index, part in (index == 0 ? heading : "", part) }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if Studio.on {
                    SettingsTitle(title)
                } else {
                    Text(title).font(.harborTitle).foregroundStyle(theme.ink).padding(.bottom, 14)
                }
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    Button {} label: {
                        VStack(alignment: .leading, spacing: 8) {
                            if !block.0.isEmpty { Text(block.0).font(.harborLabel) }
                            Text(block.1).font(.harborCaption).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .buttonStyle(ListRowButtonStyle())
                }
            }
            .frame(maxWidth: 1300, alignment: .leading)
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 40)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
