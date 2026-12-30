import Foundation
import JellyfinKit

/// The titles a link leads to: a person's, a genre's, or the ones like another title.
enum TitleList: Hashable {
    case person(id: String, name: String)
    case genre(id: String, name: String)
    case similar(id: String, name: String)

    var title: String {
        switch self {
        case .person(_, let name), .genre(_, let name): name
        case .similar(_, let name): "More Like \(name)"
        }
    }

    /// The grid's query narrowed to this list, across every library.
    func fetch(_ query: ItemQuery, from service: LibraryService) async throws -> ItemsResult {
        var query = query
        switch self {
        case .genre(let id, _):
            query.genreIds = [id]
            return try await service.items(query)
        case .person(let id, _):
            query.personIds = [id]
            let titles = try await service.items(query)
            if titles.totalRecordCount ?? titles.items.count > 0 { return titles }
            // A guest star is credited on episodes only, not on the series.
            query.types = [.episode]
            return try await service.items(query)
        case .similar(let id, _):
            let items = try await service.similar(to: id, limit: 24)
            return ItemsResult(items: items, totalRecordCount: items.count, startIndex: 0)
        }
    }
}

/// A page opened above a tab.
enum BrowserPage: Hashable {
    /// `seasonId`: the season to open on, instead of the next episode's.
    case series(BaseItem, seasonId: String?)
    case titles(TitleList)

    private static let scheme = "tinyfin-page"

    var seriesID: String? {
        if case .series(let series, _) = self { series.id } else { nil }
    }

    /// The page as a link in running text.
    var url: URL {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        func set(_ kind: String, _ id: String, _ name: String, season: String? = nil) {
            parts.host = kind
            parts.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "name", value: name)]
                + (season.map { [URLQueryItem(name: "season", value: $0)] } ?? [])
        }
        switch self {
        case .series(let item, let season): set("series", item.id, item.displayName, season: season)
        case .titles(.person(let id, let name)): set("person", id, name)
        case .titles(.genre(let id, let name)): set("genre", id, name)
        case .titles(.similar(let id, let name)): set("similar", id, name)
        }
        return parts.url!
    }

    /// Nil for any other URL: a web page.
    init?(url: URL) {
        guard url.scheme == Self.scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let values = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard let id = values["id"], let name = values["name"] else { return nil }
        switch parts.host {
        case "series": self = .series(BaseItem(id: id, name: name, type: .series), seasonId: values["season"])
        case "person": self = .titles(.person(id: id, name: name))
        case "genre": self = .titles(.genre(id: id, name: name))
        case "similar": self = .titles(.similar(id: id, name: name))
        default: return nil
        }
    }
}

extension [BrowserPage] {
    /// With `page` opened on top. A series already on top isn't opened again: only another season
    /// asked for changes it.
    func opening(_ page: BrowserPage) -> [BrowserPage] {
        if case .series(let new, let season) = page, case .series(let shown, _)? = last, new.id == shown.id {
            guard let season else { return self }
            return dropLast() + [.series(shown, seasonId: season)]
        }
        return last == page ? self : self + [page]
    }
}

extension BaseItem {
    /// An episode's series, open at its season.
    var seriesPage: BrowserPage? {
        seriesId.map { .series(BaseItem(id: $0, name: seriesName, type: .series), seasonId: seasonId) }
    }
}

/// A word in the quick look or on a series page that leads somewhere.
struct TitleLink: Equatable {
    let text: String
    let url: URL
}

extension BaseItem {
    var genreLinks: [TitleLink] {
        (genreItems ?? []).prefix(3).compactMap { genre in
            genre.name.map { TitleLink(text: $0, url: BrowserPage.titles(.genre(id: genre.id, name: $0)).url) }
        }
    }

    var directorLinks: [TitleLink] { links(to: ["Director"], limit: 2) }
    var castLinks: [TitleLink] { links(to: ["Actor", "GuestStar"], limit: 4) }

    private func links(to types: Set<String>, limit: Int) -> [TitleLink] {
        var seen = Set<String>()
        // The server lists someone once per role.
        let people = (people ?? []).filter { types.contains($0.type ?? "") && seen.insert($0.id).inserted }
        return people.prefix(limit).compactMap { person in
            person.name.map { TitleLink(text: $0, url: BrowserPage.titles(.person(id: person.id, name: $0)).url) }
        }
    }

    /// More Like This (films and series), then the trailer and IMDb, which open in the web browser.
    var seeAlsoLinks: [TitleLink] {
        var links: [TitleLink] = []
        if type == .movie || type == .series {
            links.append(TitleLink(text: "More Like This", url: BrowserPage.titles(.similar(id: id, name: displayName)).url))
        }
        func web(_ text: String, _ link: WebLink?) {
            // Whatever the server's metadata holds, only a web address is opened.
            guard let url = link?.url.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
            links.append(TitleLink(text: text + "\u{00A0}↗", url: url))
        }
        web("Trailer", remoteTrailers?.first)
        web("IMDb", externalUrls?.first { $0.name == "IMDb" })
        return links
    }
}

extension ItemLabels {
    /// "2010–2011" for a series that ended, "2010–" for one still running, else the year.
    static func years(_ item: BaseItem) -> String? {
        guard let start = item.productionYear else { return nil }
        guard item.type == .series else { return String(start) }
        if item.status == "Continuing" { return "\(start)–" }
        guard let end = item.endDate.flatMap({ Int($0.prefix(4)) }), end > start else { return String(start) }
        return "\(start)–\(end)"
    }

    /// "28 Apr 2011", in the reader's own format; the server's dates are days, in UTC.
    static func airDate(_ item: BaseItem, locale: Locale = .current) -> String? {
        guard let text = item.premiereDate?.prefix(10),
              let date = try? Date(String(text), strategy: .iso8601.year().month().day()) else { return nil }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)
        style.timeZone = TimeZone(identifier: "UTC")!
        return date.formatted(style)
    }
}
