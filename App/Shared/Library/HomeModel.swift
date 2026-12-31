import Foundation
import JellyfinKit
import Observation

/// How a row draws its items: 2:3 posters, or 16:9 stills (episodes, things in progress).
enum RowShape { case poster, still }

/// One row of Home. `items` is empty while loading or when there is nothing to show.
struct HomeRow: Identifiable, Equatable {
    let id: String
    var title: String
    var subtitle: String?
    var shape: RowShape
    var items: [BaseItem] = []
    var error: String?
    /// The genre row only: the genres to switch between and the one shown.
    var genres: [NameGuidPair] = []
    var genreId: String?

    var isEmpty: Bool { items.isEmpty && error == nil }
}

/// The rows that find something without typing. Each is one query; see `HomeModel`.
enum DiscoveryKind: String, CaseIterable {
    case shortTonight, becauseYouWatched, almostDone, shelf, decade

    /// Three of the five, rotating daily so the page changes without becoming random.
    static func rotation(day: Int) -> [DiscoveryKind] {
        Array(order(day: day).prefix(3))
    }

    /// Today's rows for one library tab: two that suit it (films or series), the ones Home isn't
    /// showing today first, so the tab adds to Home rather than repeating it.
    static func forLibrary(day: Int, shows: Bool) -> [DiscoveryKind] {
        let suits: Set<DiscoveryKind> = shows ? [.almostDone, .shelf, .decade] : [.shortTonight, .becauseYouWatched, .shelf, .decade]
        let today = order(day: day)
        let onHome = Set(rotation(day: day))
        return Array((today.filter { !onHome.contains($0) } + today.filter(onHome.contains)).filter(suits.contains).prefix(2))
    }

    private static func order(day: Int) -> [DiscoveryKind] {
        let all = allCases
        let offset = ((day % all.count) + all.count) % all.count
        return (0..<all.count).map { all[(offset + $0) % all.count] }
    }
}

enum HomeRules {
    static let shortMinutes = 100
    static let almostDoneRange = 1...2

    static func isShort(_ item: BaseItem) -> Bool {
        guard let minutes = item.runtimeMinutes else { return false }
        return minutes < shortMinutes
    }

    /// A series the user has started that has one or two episodes left.
    static func isAlmostDone(_ series: BaseItem) -> Bool {
        guard let left = series.userData?.unplayedItemCount, almostDoneRange.contains(left) else { return false }
        return series.userData?.lastPlayedDate != nil || (series.userData?.playedPercentage ?? 0) > 0
    }

    /// The decade to show today, from the oldest year in the library to the current one.
    static func decade(day: Int, earliestYear: Int, now: Date) -> Int {
        let calendar = Calendar(identifier: .gregorian)
        let thisDecade = (calendar.component(.year, from: now) / 10) * 10
        let first = min((earliestYear / 10) * 10, thisDecade)
        let count = (thisDecade - first) / 10 + 1
        return first + 10 * (((day % count) + count) % count)
    }

    static func dayNumber(_ now: Date) -> Int { Int(now.timeIntervalSince1970 / 86_400) }
}

/// Home's first rows offline, from the finished downloads with the positions the phone keeps:
/// what was started and not finished, and per series that was watched, its next downloaded episode.
struct OfflineHome {
    var continueWatching: [BaseItem] = []
    var nextUp: [BaseItem] = []

    init(downloads items: [BaseItem]) {
        // ISO 8601 in UTC from both the server and the phone, so the text sorts as the date does.
        let lastPlayed = { (item: BaseItem) in item.userData?.lastPlayedDate ?? "" }
        continueWatching = items.filter { $0.resumePositionSeconds != nil && $0.userData?.played != true }
            .sorted { lastPlayed($0) > lastPlayed($1) }
        let shows = Dictionary(grouping: items.filter { $0.type == .episode && $0.seriesId != nil }) { $0.seriesId! }
        nextUp = shows.values.compactMap { episodes -> (BaseItem, String)? in
            let started = episodes.filter { $0.userData?.played == true || $0.resumePositionSeconds != nil }
            guard let latest = started.map(lastPlayed).max(),
                  let next = episodes.filter({ $0.userData?.played != true })
                      .min(by: { ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0) < ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0) }),
                  next.resumePositionSeconds == nil   // started: it is in Continue watching
            else { return nil }
            return (next, latest)
        }
        .sorted { $0.1 > $1.1 }.map(\.0)
    }
}

/// Home: the hero, the fixed rows, and today's discovery rows, each loaded on its own. Given a
/// library, it is that tab's discovery rows instead (`DiscoveryKind.forLibrary`), drawn from it alone.
@MainActor
@Observable
final class HomeModel {
    private(set) var hero: BaseItem?
    private(set) var heroError: String?
    private(set) var rows: [HomeRow] = []
    private(set) var isLoading = false
    @ObservationIgnored private let service: LibraryService
    @ObservationIgnored private let now: () -> Date
    /// A library tab's rows rather than Home's.
    @ObservationIgnored private let library: (id: String, shows: Bool)?
    /// Offline (the iPhone): the rows that lead Home, from the downloads.
    @ObservationIgnored private let offline: @MainActor () -> OfflineHome?
    /// The answers the phone saved last time (the iPhone's `CachedLibrary.saved`).
    @ObservationIgnored private let saved: LibraryService?
    /// The shuffled rows showing last time's picks (`showSaved`), until the first `load()` has asked for each.
    @ObservationIgnored private var keptPicks: Set<String> = []
    /// The hero on screen is last time's (`showSaved()`), until the server has answered for it.
    @ObservationIgnored private var heroIsSaved = false

    static let continueID = "continue", nextUpID = "nextUp", latestID = "latest", genreID = "genre"

    /// The rows whose items are random picks: asking again gives other titles, not newer ones.
    static let shuffledRows: Set<String> = [DiscoveryKind.shortTonight.rawValue, DiscoveryKind.decade.rawValue, genreID]

    init(service: LibraryService, library: BaseItem? = nil, saved: LibraryService? = nil,
         now: @escaping () -> Date = Date.init,
         offline: @escaping @MainActor () -> OfflineHome? = { nil }) {
        self.service = service
        self.library = library.map { ($0.id, $0.collectionType?.lowercased() == "tvshows") }
        self.saved = saved
        self.now = now
        self.offline = offline
    }

    /// Rows this page shows, in order, before anything is loaded.
    var plannedRows: [HomeRow] {
        let day = HomeRules.dayNumber(now())
        if let library { return DiscoveryKind.forLibrary(day: day, shows: library.shows).map(Self.row) }
        return [
            HomeRow(id: Self.continueID, title: "Continue watching", shape: .still),
            HomeRow(id: Self.nextUpID, title: "Next up", subtitle: "the next episode of every series you're into", shape: .still),
            HomeRow(id: Self.latestID, title: "Recently added", subtitle: "newest first", shape: .poster),
        ] + DiscoveryKind.rotation(day: day).map(Self.row)
            + [HomeRow(id: Self.genreID, title: "Tonight, a genre", subtitle: "unwatched only", shape: .poster)]
    }

    private static func row(_ kind: DiscoveryKind) -> HomeRow {
        switch kind {
        case .shortTonight:
            HomeRow(id: kind.rawValue, title: "Short tonight", subtitle: "unwatched, under \(HomeRules.shortMinutes) minutes", shape: .poster)
        case .becauseYouWatched:
            HomeRow(id: kind.rawValue, title: "Because you watched", shape: .poster)
        case .almostDone:
            HomeRow(id: kind.rawValue, title: "Almost done", subtitle: "series with one or two episodes left", shape: .still)
        case .shelf:
            HomeRow(id: kind.rawValue, title: "Been on the shelf a while", subtitle: "the oldest things you added and never played", shape: .poster)
        case .decade:
            HomeRow(id: kind.rawValue, title: "From the decade", subtitle: "a different decade each day", shape: .poster)
        }
    }

    /// Rows with something in them (or an error to show), in planned order, without the hero:
    /// it is already at the top, and Next up often holds the same episode.
    var visibleRows: [HomeRow] {
        rows.map { row in
            var row = row
            row.items.removeAll { $0.id == hero?.id }
            return row
        }
        .filter { !$0.isEmpty }
    }

    /// Loaded, and the server had nothing for any row: an empty or unreadable library.
    var isEmpty: Bool { !isLoading && !rows.isEmpty && hero == nil && heroError == nil && visibleRows.isEmpty }

    static let emptyMessage = "Nothing to show yet. Add films or series to a Jellyfin library this account can see."

    func load() async {
        isLoading = true
        keepShowing()
        await withTaskGroup(of: Void.self) { group in
            if library == nil { group.addTask { await self.loadHeroAndContinue() } }
            for row in rows where row.id != Self.continueID {
                group.addTask { await self.load(rowID: row.id) }
            }
        }
        isLoading = false
    }

    /// A reload keeps what is showing until the new answers arrive: each planned row takes over
    /// the current row with the same id; an old error goes at once, the row is asked for again.
    private func keepShowing() {
        let showing = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        rows = plannedRows.map { planned in
            var row = planned
            if let old = showing[planned.id] {
                row.title = old.title
                row.subtitle = old.subtitle
                row.items = old.items
                row.genres = old.genres
                row.genreId = old.genreId
            }
            return row
        }
    }

    /// At launch: what the phone saved last time, on screen before the server has been asked anything.
    /// `load()` then replaces each row as its fresh answer arrives, except a shuffled row it fills: that
    /// keeps those picks through that `load()`. Only for Home's first look: not once rows
    /// exist, not for a library tab, not without saved answers.
    /// Always followed by `load()`, which ends the loading this starts.
    func showSaved() async {
        guard let saved, library == nil, rows.isEmpty else { return }
        // Until `load()` has asked the server, Home is loading (a spinner where nothing was saved), not empty.
        isLoading = true
        rows = plannedRows
        do {
            let items = try await saved.resumeItems()
            hero = items.first
            set(Self.continueID, items: Array(items.dropFirst()))
        } catch {
            // Nothing saved: the hero falls back below, no error shown.
        }
        // Nothing in progress: lead with the next episode, or the newest title.
        if hero == nil {
            if let next = try? await saved.nextUp(limit: 1, seriesId: nil).first {
                hero = next
            } else if let newest = try? await saved.latest(limit: 1).first {
                hero = newest
            }
        }
        heroIsSaved = hero != nil
        for row in rows where row.id != Self.continueID {
            if let fetched = try? await fetch(rowID: row.id, ask: saved) {
                set(row.id, items: fetched.0, subtitle: fetched.1)
                if Self.shuffledRows.contains(row.id), !fetched.0.isEmpty { keptPicks.insert(row.id) }
            }
        }
    }

    private func loadHeroAndContinue() async {
        // Offline, lead with what can play; nothing downloaded to lead with means no hero.
        if let offline = offline() {
            hero = offline.continueWatching.first ?? offline.nextUp.first
            heroError = nil
            set(Self.continueID, items: offline.continueWatching)
            return
        }
        do {
            let items = try await service.resumeItems()
            hero = items.first
            heroIsSaved = false
            heroError = nil
            set(Self.continueID, items: Array(items.dropFirst()))
        } catch is CancellationError {
        } catch {
            // Last time's hero does not stand in for a server that can't be reached: its error shows.
            if heroIsSaved { hero = nil }
            heroIsSaved = false
            heroError = describe(error)
            set(Self.continueID, error: describe(error))
        }
        // Nothing in progress: lead with the next episode, or the newest title.
        if hero == nil {
            if let next = try? await service.nextUp(limit: 1, seriesId: nil).first {
                hero = next
            } else if let newest = try? await service.latest(limit: 1).first {
                hero = newest
            }
        }
    }

    private func load(rowID: String) async {
        // Last time's picks, on screen since launch, are not swapped for other random ones: the server is asked
        // all the same (the phone saves the answer for the next launch), and its picks are only taken when it
        // has none left, or the genre row's genre changed. Once: the next reload shuffles as usual.
        let kept = keptPicks.remove(rowID) != nil
        let genreBefore = genreShown
        func keeps() -> Bool { kept && (rowID != Self.genreID || genreShown == genreBefore) }
        do {
            let (items, subtitle) = try await fetch(rowID: rowID)
            if keeps(), !items.isEmpty { return }
            set(rowID, items: items, subtitle: subtitle)
        } catch is CancellationError {
        } catch OfflineError.notSaved {
            if !keeps() { set(rowID) }   // offline, a row never loaded is left out rather than shown as an error
        } catch {
            if !keeps() { set(rowID, error: describe(error)) }
        }
    }

    private func fetch(rowID: String) async throws -> ([BaseItem], String?) {
        try await fetch(rowID: rowID, ask: service)
    }

    private func fetch(rowID: String, ask: LibraryService) async throws -> ([BaseItem], String?) {
        // In a library tab every query stays inside it, and asks for what that library holds.
        let parentId = library?.id
        let titles: [ItemKind] = library.map { $0.shows ? [.series] : [.movie] } ?? [.movie]
        switch rowID {
        case Self.nextUpID:
            if let offline = offline() { return (offline.nextUp, nil) }
            return (try await ask.nextUp(limit: 24, seriesId: nil), nil)
        case Self.latestID:
            // However old: a quiet server still shows what arrived last, as Jellyfin's own home does.
            return (try await ask.latest(limit: 24), nil)
        case DiscoveryKind.shortTonight.rawValue:
            let query = ItemQuery(parentId: parentId, types: [.movie], filters: [.unplayed], sort: .random, limit: 60)
            let items = try await ask.items(query).items.filter(HomeRules.isShort)
            return (Array(items.prefix(24)), nil)
        case DiscoveryKind.becauseYouWatched.rawValue:
            let last = ItemQuery(parentId: parentId, types: [.movie], filters: [.played], sort: .datePlayed, descending: true, limit: 1)
            guard let watched = try await ask.items(last).items.first else { return ([], nil) }
            let similar = try await ask.similar(to: watched.id, limit: 24)
            return (similar, "because you watched \(watched.displayName)")
        case DiscoveryKind.almostDone.rawValue:
            let recent = ItemQuery(parentId: parentId, types: [.series], sort: .datePlayed, descending: true, limit: 50)
            let series = try await ask.items(recent).items.filter(HomeRules.isAlmostDone).prefix(8)
            // All the series are asked at once: one wait instead of up to eight, and the answers stay in the series' order.
            let answers = try await withThrowingTaskGroup(of: (Int, BaseItem?).self) { group in
                for (index, show) in series.enumerated() {
                    group.addTask { [ask] in (index, try await ask.nextUp(limit: 1, seriesId: show.id).first) }
                }
                var ordered: [BaseItem?] = Array(repeating: nil, count: series.count)
                for try await (index, next) in group { ordered[index] = next }
                return ordered.compactMap { $0 }
            }
            return (answers, nil)
        case DiscoveryKind.shelf.rawValue:
            let query = ItemQuery(parentId: parentId, types: library == nil ? [.movie, .series] : titles,
                                  filters: [.unplayed], sort: .dateCreated, limit: 24)
            return (try await ask.items(query).items, nil)
        case DiscoveryKind.decade.rawValue:
            let oldest = ItemQuery(parentId: parentId, types: titles, sort: .premiereDate, limit: 1)
            guard let earliest = try await ask.items(oldest).items.first?.productionYear else { return ([], nil) }
            let decade = HomeRules.decade(day: HomeRules.dayNumber(now()), earliestYear: earliest, now: now())
            var query = ItemQuery(parentId: parentId, types: titles, sort: .random, limit: 24)
            query.years = Array(decade...(decade + 9))
            return (try await ask.items(query).items, "From the \(decade)s")
        case Self.genreID:
            let genres = try await ask.genres(libraryId: nil)
            // The genre showing stays (a chip tapped while this was out, or a reload), while the server
            // still lists it; otherwise the first.
            guard let genre = genres.first(where: { $0.id == genreShown }) ?? genres.first else { return ([], nil) }
            replaceGenres(genres, selected: genre.id)
            return (try await genreItems(genre.id, ask: ask), nil)
        default:
            return ([], nil)
        }
    }

    private func genreItems(_ genreId: String) async throws -> [BaseItem] {
        try await genreItems(genreId, ask: service)
    }

    private func genreItems(_ genreId: String, ask: LibraryService) async throws -> [BaseItem] {
        var query = ItemQuery(types: [.movie, .series], filters: [.unplayed], sort: .random, limit: 24)
        query.genreIds = [genreId]
        return try await ask.items(query).items
    }

    /// After playback: the hero, Continue watching and Next up follow the server's new positions;
    /// the other rows stay as they are so the page does not reshuffle.
    func refreshProgress() async {
        guard !rows.isEmpty, library == nil else { return }
        async let resume: Void = loadHeroAndContinue()
        async let next: Void = load(rowID: Self.nextUpID)
        _ = await (resume, next)
    }

    /// Switches the genre row in place.
    func selectGenre(_ genreId: String) async {
        guard let index = rows.firstIndex(where: { $0.id == Self.genreID }) else { return }
        rows[index].genreId = genreId
        do {
            let items = try await genreItems(genreId)
            guard rows.indices.contains(index), rows[index].genreId == genreId else { return }
            rows[index].items = items
            rows[index].error = nil
        } catch is CancellationError {
        } catch {
            rows[index].error = describe(error)
        }
    }

    /// One random film the user has not watched.
    func surprise() async throws -> BaseItem? {
        try await service.items(ItemQuery(types: [.movie], filters: [.unplayed], sort: .random, limit: 1)).items.first
    }

    /// After Mark watched / unwatched: the card shows the new state at once.
    func update(_ item: BaseItem) {
        if hero?.id == item.id { hero = item }
        for index in rows.indices {
            if let i = rows[index].items.firstIndex(where: { $0.id == item.id }) { rows[index].items[i] = item }
        }
    }

    private func set(_ rowID: String, items: [BaseItem] = [], error: String? = nil, subtitle: String? = nil) {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        // Once each: Latest can list a series twice, and a repeated card draws blank.
        var seen = Set<String>()
        rows[index].items = items.filter { seen.insert($0.id).inserted }
        rows[index].error = error
        if rowID == DiscoveryKind.decade.rawValue, let subtitle { rows[index].title = subtitle }
        else if let subtitle, rowID == DiscoveryKind.becauseYouWatched.rawValue { rows[index].title = subtitle.prefix(1).uppercased() + subtitle.dropFirst() }
    }

    /// The genre the genre row shows now.
    private var genreShown: String? { rows.first { $0.id == Self.genreID }?.genreId }

    private func replaceGenres(_ genres: [NameGuidPair], selected: String) {
        guard let index = rows.firstIndex(where: { $0.id == Self.genreID }) else { return }
        rows[index].genres = genres
        rows[index].genreId = selected
        rows[index].title = "Tonight, " + (genres.first { $0.id == selected }?.name.map(Self.article) ?? "a genre")
    }

    static func article(_ genre: String) -> String {
        let lower = genre.lowercased()
        return ("aeiou".contains(lower.first ?? " ") ? "an " : "a ") + lower
    }
}
