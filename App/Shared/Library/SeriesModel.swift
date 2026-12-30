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
    @ObservationIgnored private let service: LibraryService

    init(series: BaseItem, service: LibraryService) {
        self.series = series
        self.service = service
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

    /// Opens on `seasonId`, else on the season of the next episode. Not knowing the next episode (offline, say) still
    /// shows the seasons.
    func load(seasonId: String? = nil) async {
        do {
            async let next = try? service.nextUp(limit: 1, seriesId: series.id)
            seasons = Self.ordered(try await service.seasons(seriesId: series.id))
            readWatched()
            nextUp = await next?.first
            error = nil
            if let start = seasons.first(where: { $0.id == seasonId }) ?? seasons.first(where: { $0.id == nextUp?.seasonId }) ?? seasons.first {
                await select(start)
            }
            if nextUp == nil { nextUp = episodes.first { $0.userData?.played != true } ?? episodes.first }
        } catch {
            self.error = describe(error)
        }
    }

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
    func refresh() async {
        if let season { await select(season) }
        if let fresh = try? await service.seasons(seriesId: series.id) { seasons = Self.ordered(fresh); readWatched() }
        nextUp = (try? await service.nextUp(limit: 1, seriesId: series.id))?.first ?? nextUp
    }

    /// From the seasons (Specials aside): a series reached by a link says nothing about itself, and
    /// playing the last episode completes one.
    private func readWatched() {
        let numbered = seasons.filter { $0.indexNumber != 0 }
        let counted = numbered.isEmpty ? seasons : numbered
        guard !counted.isEmpty, counted.allSatisfy({ $0.userData != nil }) else { return }
        watched = counted.allSatisfy { $0.userData?.played == true }
    }

    func mark(_ played: Bool) async {
        do {
            _ = try await service.markPlayed(series.id, played: played)
            watched = played
            markError = nil
            await refresh()
        } catch {
            markError = describe(error)
        }
    }
}
