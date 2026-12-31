import Foundation

private let itemFields = "Overview,MediaSources,MediaStreams,PrimaryImageAspectRatio,PremiereDate,ProductionYear,DateCreated,Genres"
/// For lists of cards: no media sources or streams, which run to tens of kilobytes per title (a
/// remux lists every track, twice). The quick look, detail pages, player and downloads fetch the
/// full item; only the download planner asks lists for sizes (`withMediaSources`).
private let cardFields = "Overview,PrimaryImageAspectRatio,PremiereDate,ProductionYear,DateCreated,Genres"

extension JellyfinClient {
    // MARK: Server & auth

    public func publicSystemInfo() async throws -> PublicSystemInfo {
        let info: PublicSystemInfo
        do {
            info = try await get("/System/Info/Public")
        } catch JellyfinError.decoding {
            throw JellyfinError.notJellyfin
        } catch JellyfinError.server {
            throw JellyfinError.notJellyfin
        }
        guard info.id != nil || info.version != nil else { throw JellyfinError.notJellyfin }
        return info
    }

    private struct AuthRequest: Encodable { var username: String; var pw: String }

    public func authenticate(username: String, password: String) async throws -> AuthenticationResult {
        let result: AuthenticationResult = try await post("/Users/AuthenticateByName",
                                                           body: AuthRequest(username: username, pw: password))
        setCredentials(token: result.accessToken, userId: result.user.id)
        return result
    }

    // Quick Connect: the TV shows a code, the user approves it in another signed-in Jellyfin app.

    /// False when the server has Quick Connect turned off (it is off by default before 10.9).
    public func quickConnectEnabled() async throws -> Bool {
        try await get("/QuickConnect/Enabled")
    }

    public func initiateQuickConnect() async throws -> QuickConnectResult {
        try await post("/QuickConnect/Initiate", body: Empty())
    }

    /// The request's state; `authenticated` turns true once someone approves the code.
    public func quickConnectState(secret: String) async throws -> QuickConnectResult {
        try await get("/QuickConnect/Connect", query: ["secret": secret])
    }

    private struct QuickConnectAuthRequest: Encodable { var secret: String }

    public func authenticate(quickConnectSecret secret: String) async throws -> AuthenticationResult {
        let result: AuthenticationResult = try await post("/Users/AuthenticateWithQuickConnect",
                                                           body: QuickConnectAuthRequest(secret: secret))
        setCredentials(token: result.accessToken, userId: result.user.id)
        return result
    }

    public func logout() async throws {
        try await send("POST", "/Sessions/Logout")
    }

    // MARK: Browsing

    public static let supportedCollectionTypes: Set<String> = ["movies", "tvshows"]

    /// Video libraries the user can see, in server order (music, books, live TV removed).
    public func libraries() async throws -> [BaseItem] {
        let result: ItemsResult = try await get("/UserViews", query: ["userId": try requireUserId()])
        return result.items.filter { Self.supportedCollectionTypes.contains(($0.collectionType ?? "").lowercased()) }
    }

    public func resumeItems(limit: Int = 24, withMediaSources: Bool = false) async throws -> [BaseItem] {
        let result: ItemsResult = try await get("/UserItems/Resume", query: [
            "userId": try requireUserId(), "mediaTypes": "Video", "limit": String(limit),
            "fields": withMediaSources ? itemFields : cardFields, "enableUserData": "true",
        ])
        return result.items
    }

    /// One page of items matching the query (see `ItemQuery`).
    public func items(_ query: ItemQuery) async throws -> ItemsResult {
        try await get("/Items", query: query.parameters(userId: try requireUserId()))
    }

    /// The next unwatched episode of every series the user has started, most recently watched first.
    public func nextUp(limit: Int = 24, seriesId: String? = nil, withMediaSources: Bool = false) async throws -> [BaseItem] {
        let result: ItemsResult = try await get("/Shows/NextUp", query: [
            "userId": try requireUserId(), "limit": String(limit), "seriesId": seriesId,
            "fields": withMediaSources ? itemFields : cardFields, "enableUserData": "true",
        ])
        return result.items
    }

    /// Newest additions, newest first; new episodes are grouped into their series.
    public func latest(limit: Int = 24) async throws -> [BaseItem] {
        // The server applies the limit before it groups episodes into their series, so a busy series
        // can take most of it (24 asked, 5 titles back). Ask for more and keep `limit` titles.
        let items: [BaseItem] = try await get("/Items/Latest", query: [
            "userId": try requireUserId(), "limit": String(limit * Self.latestOverfetch),
            "includeItemTypes": "Movie,Series,Episode", "fields": cardFields, "enableUserData": "true",
        ])
        return Array(items.prefix(limit))
    }

    static let latestOverfetch = 8

    /// What the server thinks is like this item.
    public func similar(to itemId: String, limit: Int = 24) async throws -> [BaseItem] {
        let result: ItemsResult = try await get("/Items/\(itemId)/Similar", query: [
            "userId": try requireUserId(), "limit": String(limit), "fields": cardFields, "enableUserData": "true",
        ])
        return result.items
    }

    /// The item's intro, recap and credits, where the server knows them (10.10 and later; an older server answers
    /// 404, which callers take as none).
    public func mediaSegments(itemId: String) async throws -> [MediaSegment] {
        let result: MediaSegmentsAnswer = try await get("/MediaSegments/\(itemId)")
        return result.items
    }

    /// Where `mediaSegments(itemId:)` asks: a download fetches the answer as a file.
    public func mediaSegmentsURL(itemId: String) -> URL {
        url("/MediaSegments/\(itemId)")
    }

    /// Genres present in the video libraries (or one library), by name.
    public func genres(libraryId: String? = nil) async throws -> [NameGuidPair] {
        let result: ItemsResult = try await get("/Genres", query: [
            "userId": try requireUserId(), "parentId": libraryId, "includeItemTypes": "Movie,Series",
            "sortBy": "SortName", "sortOrder": "Ascending",
        ])
        return result.items.map { NameGuidPair(id: $0.id, name: $0.name) }
    }

    /// Marks the item watched (or not) and returns its new user data. Marked watched, its last
    /// played time becomes `now`: without `datePlayed` Jellyfin keeps the old time of an item
    /// already started, and the phone couldn't tell it was marked since it was queued.
    public func markPlayed(_ itemId: String, played: Bool) async throws -> UserItemData {
        try await markPlayed(itemId, played: played, now: Date())
    }

    public func markPlayed(_ itemId: String, played: Bool, now: Date) async throws -> UserItemData {
        var query = ["userId": try requireUserId()]
        if played {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            query["datePlayed"] = formatter.string(from: now)
        }
        let request = makeRequest(played ? "POST" : "DELETE", "/UserPlayedItems/\(itemId)", query: query)
        return try decode(await send(request))
    }

    /// Sets where the user is in an item, whether they finished it, and when they watched it: how
    /// viewing done offline reaches the server. Same 10.9 API generation as `/UserPlayedItems`.
    @discardableResult
    public func updateUserData(_ itemId: String, positionSeconds: Double, played: Bool,
                               lastPlayed: Date) async throws -> UserItemData {
        struct Body: Encodable {
            var playbackPositionTicks: Int64
            var played: Bool
            var lastPlayedDate: String
        }
        let body = Body(playbackPositionTicks: Ticks.from(seconds: positionSeconds), played: played,
                        lastPlayedDate: ISO8601DateFormatter().string(from: lastPlayed))
        return try await post("/UserItems/\(itemId)/UserData", query: ["userId": try requireUserId()], body: body)
    }

    public func seasons(seriesId: String) async throws -> [BaseItem] {
        let result: ItemsResult = try await get("/Shows/\(seriesId)/Seasons", query: [
            "userId": try requireUserId(), "enableUserData": "true",
        ])
        return result.items
    }

    public func episodes(seriesId: String, seasonId: String) async throws -> [BaseItem] {
        let result: ItemsResult = try await get("/Shows/\(seriesId)/Episodes", query: [
            "userId": try requireUserId(), "seasonId": seasonId, "fields": cardFields, "enableUserData": "true",
        ])
        return result.items.sorted { ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0) }
    }

    /// Up to `limit` episodes of a series in order, from `startItemId` on and across seasons,
    /// leaving out the ones missing from the library.
    public func episodes(seriesId: String, from startItemId: String, limit: Int) async throws -> [BaseItem] {
        let result: ItemsResult = try await get("/Shows/\(seriesId)/Episodes", query: [
            "userId": try requireUserId(), "startItemId": startItemId, "limit": String(limit), "isMissing": "false",
            "fields": itemFields, "enableUserData": "true",
        ])
        return result.items
    }

    /// The episode after this one in its series, across seasons; nil for the last one, and for anything that
    /// isn't an episode of a known series (asked nothing then).
    public func episode(after item: BaseItem) async throws -> BaseItem? {
        guard item.type == .episode, let seriesId = item.seriesId else { return nil }
        // The server's list starts with the episode itself.
        return try await episodes(seriesId: seriesId, from: item.id, limit: 2).first { $0.id != item.id }
    }

    /// All of a series' episodes, every season, in order, with the user's data; episodes missing
    /// from the library left out.
    public func allEpisodes(seriesId: String) async throws -> [BaseItem] {
        let result: ItemsResult = try await get("/Shows/\(seriesId)/Episodes", query: [
            "userId": try requireUserId(), "isMissing": "false", "fields": itemFields, "enableUserData": "true",
        ])
        return result.items
    }

    /// When the user last watched any episode of a series, on any device: its most recently played
    /// episode's date (Jellyfin's text, up to seven fraction digits), or nil when none was watched.
    /// Not only finished episodes: one watched halfway last night counts.
    public func seriesLastPlayedDate(seriesId: String) async throws -> String? {
        let result: ItemsResult = try await get("/Items", query: [
            "userId": try requireUserId(), "parentId": seriesId, "recursive": "true", "includeItemTypes": "Episode",
            "sortBy": "DatePlayed", "sortOrder": "Descending", "limit": "1", "enableUserData": "true",
        ])
        return result.items.first?.userData?.lastPlayedDate
    }

    /// Tinyfin's own strings on the server, per user: Jellyfin's display preferences for client
    /// `Tinyfin` under `id`, which no library view or other client shows. Read with
    /// JSONSerialization, as the key strategy would change the keys' case.
    public func customPreferences(id: String) async throws -> [String: String] {
        let data = try await send(makeRequest("GET", "/DisplayPreferences/\(id)",
                                              query: ["userId": try requireUserId(), "client": JellyfinKitInfo.clientName]))
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (object?["CustomPrefs"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
    }

    /// The subtitle settings in the user's Jellyfin profile.
    public func subtitlePreferences() async throws -> SubtitlePreferences {
        let data = try await send(makeRequest("GET", "/Users/\(try requireUserId())"))
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let configuration = object?["Configuration"] as? [String: Any]
        let language = configuration?["SubtitleLanguagePreference"] as? String
        return SubtitlePreferences(language: language.flatMap { $0.isEmpty ? nil : $0 },
                                   mode: (configuration?["SubtitleMode"] as? String).flatMap(SubtitlePreferences.Mode.init))
    }

    /// Replaces the whole set under `id` (Jellyfin keeps no other part of it).
    public func setCustomPreferences(_ preferences: [String: String], id: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["Id": id, "Client": JellyfinKitInfo.clientName,
                                                               "CustomPrefs": preferences], options: [.sortedKeys])
        _ = try await send(makeRequest("POST", "/DisplayPreferences/\(id)",
                                       query: ["userId": try requireUserId(), "client": JellyfinKitInfo.clientName], body: body))
    }

    public func item(id: String) async throws -> BaseItem {
        try await get("/Items/\(id)", query: ["userId": try requireUserId()])
    }

    /// One sheet of an item's trickplay pictures (a JPEG); needs the Authorization header.
    public func trickplaySheet(itemId: String, mediaSourceId: String?, width: Int, index: Int) async throws -> Data {
        try await send(makeRequest("GET", "/Videos/\(itemId)/Trickplay/\(width)/\(index).jpg",
                                   query: ["mediaSourceId": mediaSourceId]))
    }

    /// The same sheet's address, for a download that saves it.
    public func trickplaySheetURL(itemId: String, mediaSourceId: String?, width: Int, index: Int) -> URL {
        url("/Videos/\(itemId)/Trickplay/\(width)/\(index).jpg", query: ["mediaSourceId": mediaSourceId])
    }

    /// Primary image URL. Images are public for authenticated sessions via the tag.
    public func primaryImageURL(for item: BaseItem, maxHeight: Int = 450) -> URL? {
        guard let tag = item.imageTags?["Primary"] else { return nil }
        return url("/Items/\(item.id)/Images/Primary", query: ["maxHeight": String(maxHeight), "tag": tag, "quality": "90"])
    }

    /// Backdrop (wide artwork) of the item, or of its series for an episode.
    public func backdropImageURL(for item: BaseItem, maxWidth: Int = 1600) -> URL? {
        if let tag = item.backdropImageTags?.first {
            return url("/Items/\(item.id)/Images/Backdrop", query: ["maxWidth": String(maxWidth), "tag": tag, "quality": "90"])
        }
        if let parent = item.parentBackdropItemId, let tag = item.parentBackdropImageTags?.first {
            return url("/Items/\(parent)/Images/Backdrop", query: ["maxWidth": String(maxWidth), "tag": tag, "quality": "90"])
        }
        return nil
    }
}

/// A `/Items` query: which items, filtered and sorted how, one page at a time.
public struct ItemQuery: Equatable, Sendable {
    public enum Sort: String, Sendable { case name = "SortName", dateCreated = "DateCreated", datePlayed = "DatePlayed",
                                        random = "Random", premiereDate = "PremiereDate" }
    public enum Filter: String, Sendable { case unplayed = "IsUnplayed", played = "IsPlayed", resumable = "IsResumable" }

    public var parentId: String?
    public var types: [ItemKind] = [.movie, .series]
    public var filters: [Filter] = []
    public var sort: Sort = .name
    public var descending = false
    public var genreIds: [String] = []
    public var years: [Int] = []
    public var personIds: [String] = []
    public var searchTerm: String?
    public var startIndex = 0
    public var limit = 60

    public init(parentId: String? = nil, types: [ItemKind] = [.movie, .series], filters: [Filter] = [],
                sort: Sort = .name, descending: Bool = false, limit: Int = 60) {
        self.parentId = parentId
        self.types = types
        self.filters = filters
        self.sort = sort
        self.descending = descending
        self.limit = limit
    }

    func parameters(userId: String) -> [String: String?] {
        let term = searchTerm?.trimmingCharacters(in: .whitespaces)
        return [
            "userId": userId, "parentId": parentId, "recursive": "true",
            "includeItemTypes": types.map(\.rawValue).joined(separator: ","),
            "filters": filters.isEmpty ? nil : filters.map(\.rawValue).joined(separator: ","),
            "sortBy": sort.rawValue, "sortOrder": descending ? "Descending" : "Ascending",
            "genreIds": genreIds.isEmpty ? nil : genreIds.joined(separator: ","),
            "years": years.isEmpty ? nil : years.map(String.init).joined(separator: ","),
            "personIds": personIds.isEmpty ? nil : personIds.joined(separator: ","),
            "searchTerm": (term?.isEmpty ?? true) ? nil : term,
            "startIndex": String(startIndex), "limit": String(limit),
            "fields": cardFields, "enableUserData": "true",
        ]
    }
}
