import SwiftUI

/// Games of the viewer's own teams and sports on Home: live first, then the coming ones. Nothing is drawn (or asked for)
/// until a team or a sport has been picked in Sports.
struct HomeSportsRow: View {
    private static let maximum = 16

    var title: String? = nil

    @State private var board = SportsBoardStore.shared
    @State private var favorites = SportsFavoritesStore.shared
    @State private var esports = SportsEsportsStore.shared
    @Environment(\.navigate) private var navigate

    private enum Slot: Identifiable {
        case game(SportsGame), match(SportsEsportsMatch)
        var id: String {
            switch self {
            case .game(let game): return game.uid
            case .match(let match): return "esports:" + match.id
            }
        }
    }

    /// Harbor starts everyone on a few leagues; those are not a choice, so only followed teams count until one is made.
    private var hasOwnSports: Bool { Self.hasOwnSports }
    private static var hasOwnSports: Bool { SportsFavoritesStore.shared.favorites.personalized && !SportsFavoritesStore.shared.leagues.isEmpty }
    static var isWanted: Bool { hasOwnSports || !SportsFavoritesStore.shared.teams.isEmpty || !SportsEsportsStore.shared.teams.isEmpty }

    private var slots: [Slot] {
        let open = board.today.filter { $0.state != .post } + board.upcoming
        let ordered = open.sorted { ($0.state.sortRank, $0.startMs) < ($1.state.sortRank, $1.startMs) }
        let mine = ordered.filter(favorites.involvesFollowedTeam)
        let others = hasOwnSports && !favorites.showsOnlyMine ? SportsTaste.current.sorted(ordered.filter { !favorites.involvesFollowedTeam($0) }) : []
        let matches = board.esportsMatches.filter { esports.follows($0) && $0.state != .recent }.sorted { $0.start < $1.start }
        let live = mine.filter(\.isLive).map(Slot.game) + matches.filter { $0.state == .live }.map(Slot.match) + others.filter(\.isLive).map(Slot.game)
        let coming = mine.filter { !$0.isLive }.map(Slot.game) + matches.filter { $0.state != .live }.map(Slot.match) + others.filter { !$0.isLive }.map(Slot.game)
        var seen = Set<String>()
        return Array((live + coming).filter { seen.insert($0.id).inserted }.prefix(Self.maximum))
    }

    var body: some View {
        if Self.isWanted {
            let slots = slots
            Group {
                if slots.isEmpty {
                    // Keeps the refresh below alive without leaving a gap in the page.
                    Color.clear.frame(height: 0)
                } else {
                    CardRow(title: title ?? HomeLayout.name(HomeRowID.sports) ?? "Your games", items: slots, id: \.id, spacing: Studio.on ? Studio.cardGap : 34) { slot in
                        switch slot {
                        case .game(let game):
                            SportsGameCard(game: game, followed: favorites.involvesFollowedTeam(game)) { navigate(SportsRoutes.match(game)) }
                        case .match(let match):
                            SportsEsportsCard(match: match) { navigate(SportsRoutes.esports(match)) }
                        }
                    }
                }
            }
            .task(id: favorites.leagueKeys) { if hasOwnSports || !favorites.teams.isEmpty { await board.autoRefresh() } }
            .task(id: esports.teams.map(\.id)) { if !esports.teams.isEmpty { await board.autoRefreshEsports() } }
        }
    }
}
