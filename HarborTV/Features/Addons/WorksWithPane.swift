import SwiftUI

/// Which apps' add-ons and libraries Pier can use, as plain lines.
struct WorksWithPane: View {
    @Environment(\.theme) private var theme

    private let kinds: [(title: String, names: String)] = [
        ("Films, shows and anime", "Stremio, Nuvio, Seanime, Sora, Luna"),
        ("Manga", "Seanime, Mangayomi, Aidoku, Suwayomi"),
        ("Novels and books", "LNReader, Pier"),
        ("Video sites", "Grayjay"),
        ("Your own servers", "Plex, Jellyfin, Emby, Komga, Kavita, OPDS, Audiobookshelf"),
        ("Bring your library from", "Mihon, Tachiyomi, Suwayomi, Aidoku, Paperback, Kotatsu, Mangayomi, Tachimanga"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(kinds, id: \.title) { kind in
                HStack(alignment: .firstTextBaseline, spacing: 30) {
                    Text(kind.title).foregroundStyle(theme.inkMuted).frame(width: 400, alignment: .leading)
                    Text(kind.names).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                }
                .font(.harborBody)
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Browse has the public lists for all of these. Anything else can be added by link, under Extensions.")
                Text("To bring a library over, import it on the iPhone, the Mac or in the browser. With sync on, it shows up here too.")
                Text("Extensions made for Mihon and Tachiyomi don't work in Pier. CloudStream extensions only work in the Mac app.")
            }
            .font(.harborCaption)
            .foregroundStyle(theme.inkMuted)
            .padding(.top, 14)
        }
        .frame(maxWidth: 1500, alignment: .leading)
        .padding(.horizontal, Metrics.gutter)
    }
}
