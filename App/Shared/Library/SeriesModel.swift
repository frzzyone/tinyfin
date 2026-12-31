import Foundation
import JellyfinKit
import Observation

/// A series page: its seasons (Specials last), the episodes of the one picked, and the episode
/// Resume or Play starts (the server's next up, else the opening season's first unplayed episode).
@MainActor
@Observable
final class SeriesModel {
    let series: BaseItem
    private(set) var seasons: [BaseItem] = []
    private(set) var season: BaseItem?
    private(set) var episodes: [BaseItem] = []
    private(set) var nextUp: BaseItem?
    private(set) var error: String?
    /// The whole series marked watched; and why marking failed.
    private(set) var watched: Bool
    private(set) var markError: String?
    /// The next-up episode while its season is the one shown: the page scrolls to it. Not when it
    /// is the season's first, so a show not yet started opens at the top, header in view.
    var scrollTarget: String? {
        guard let id = nextUp?.id, episodes.first?.id != id, episodes.contains(where: { $0.id == id }) else { return nil }
        return id
    }
    /// Where a page opens instead of its top, decided once when it has loaded: the next episode,
    /// unless it is among the season's first three, which show under the page's header.
    private(set) var opensAt: String?
    /// `load` has finished, one way or the other: what Resume and Mark as Watched say is settled.
    private(set) var loaded = false
    @ObservationIgnored private let service: LibraryService
    /// The phone's saved answers (iPhone), served without asking the server. nil on the Mac and Apple TV.
    @ObservationIgnored private let saved: LibraryService?
    /// Where the page opens has been decided, by the saved copy or by the server: it is not moved again.
    @ObservationIgnored private var openingDecided = false

    init(series: BaseItem, service: LibraryService, saved: LibraryService? = nil) {
        self.series = series
        self.service = service
        self.saved = saved
        watched = series.userData?.played == true
    }

    /// "Resume S2 E4" or "Play S1 E1".
    var playLabel: String? {
        guard let next = nextUp else { return nil }
        let episode = next.episodeLabel?.replacingOccurrences(of: " · ", with: " ") ?? next.displayName
        return "\(next.resumePositionSeconds != nil ? "Resume" : "Play") \(episode)"
    }

    private static func ordered(_ seasons: [BaseItem]) -> [BaseItem] {
        seasons.filter { $0.indexNumber != 0 } + seasons.filter { $0.indexNumber == 0 }
    }

    /// What the phone saved of this series last time, on screen before the server has answered: its seasons
    /// and the episodes of the season it would open on. All of it or nothing. `loaded` stays false, so
    /// Resume and Mark as Watched wait for `load`: the next episode may have moved on since.
    func showSaved(seasonId: String? = nil) async {
        guard let saved, !loaded, seasons.isEmpty else { return }
        guard let list = try? await saved.seasons(seriesId: series.id), !list.isEmpty else { return }
        let ordered = Self.ordered(list)
        let next = (try? await saved.nextUp(limit: 1, seriesId: series.id))?.first
        guard let start = ordered.first(where: { $0.id == seasonId }) ?? ordered.first(where: { $0.id == next?.seasonId }) ?? ordered.first,
              let shown = try? await saved.episodes(seriesId: series.id, seasonId: start.id) else { return }
        // The server answered meanwhile: its answer stands.
        guard !loaded, seasons.isEmpty else { return }
        seasons = ordered
        readWatched()
        season = start
        episodes = shown
        nextUp = next ?? firstUnplayed
        decideOpening()
    }

    /// Where the page opens instead of its top, decided once: by the saved copy when there is one.
    private func decideOpening() {
        guard !openingDecided else { return }
        openingDecided = true
        if let target = scrollTarget, let index = episodes.firstIndex(where: { $0.id == target }), index > 2 { opensAt = target }
    }

    /// Opens on `seasonId`, else on the season of the next episode. Not knowing the next episode (offline, say) still
    /// shows the seasons.
    func load(seasonId: String? = nil) async {
        // The season the saved copy showed: one picked since, while the server was asked, stays picked.
        let shownBefore = season?.id
        do {
            async let next = try? service.nextUp(limit: 1, seriesId: series.id)
            seasons = Self.ordered(try await service.seasons(seriesId: series.id))
            readWatched()
            nextUp = await next?.first
            error = nil
            let picked = season?.id != shownBefore ? seasons.first(where: { $0.id == season?.id }) : nil
            if let start = picked ?? seasons.first(where: { $0.id == seasonId }) ?? seasons.first(where: { $0.id == nextUp?.seasonId }) ?? seasons.first {
                await select(start)
            }
            if nextUp == nil { nextUp = firstUnplayed }
            decideOpening()
        } catch {
            self.error = describe(error)
        }
        loaded = true
    }

    private var firstUnplayed: BaseItem? { episodes.first { $0.userData?.played != true } ?? episodes.first }

    func select(_ season: BaseItem) async {
        self.season = season
        do {
            let list = try await service.episodes(seriesId: series.id, seasonId: season.id)
            // A slower answer for a season picked earlier must not replace this one's.
            guard self.season?.id == season.id else { return }
            episodes = list
            error = nil
        } catch {
            self.error = describe(error)
        }
    }

    /// An episode played or marked: refresh it, the seasons' checks, and what Resume points at.
    /// The three are asked at once, then applied in order.
    func refresh() async {
        async let seasonsCall = try? service.seasons(seriesId: series.id)
        async let nextCall = try? service.nextUp(limit: 1, seriesId: series.id)
        if let season { await select(season) }
        if let fresh = await seasonsCall { seasons = Self.ordered(fresh); readWatched() }
        // `firstUnplayed` reads `episodes`, so it is only read once `select` has finished.
        if let answer = await nextCall {
            // Nothing next (all watched): as on opening, not the episode Resume pointed at before.
            nextUp = answer.first ?? firstUnplayed
        } else if let fresh = episodes.first(where: { $0.id == nextUp?.id }) {
            nextUp = fresh
        }
    }

    /// From the seasons (Specials aside): a series reached by a link says nothing about itself, and
    /// playing the last episode completes one.
    private func readWatched() {
        let numbered = seasons.filter { $0.indexNumber != 0 }
        let counted = numbered.isEmpty ? seasons : numbered
        guard !counted.isEmpty, counted.allSatisfy({ $0.userData != nil }) else { return }
        watched = counted.allSatisfy { $0.userData?.played == true }
    }

    /// A title marked just now, as the screen shows it before the server has answered: its row, and
    /// Resume when it is the next episode. The server is not asked.
    func update(_ item: BaseItem) {
        if let index = episodes.firstIndex(where: { $0.id == item.id }) { episodes[index] = item }
        if nextUp?.id == item.id { nextUp = item }
    }

    func mark(_ played: Bool) async {
        let was = watched
        watched = played
        do {
            _ = try await service.markPlayed(series.id, played: played)
            markError = nil
            await refresh()
        } catch {
            watched = was
            markError = describe(error)
        }
    }
}
