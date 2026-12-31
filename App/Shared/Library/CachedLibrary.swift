import CryptoKit
import Foundation
import JellyfinKit
import Observation

enum OfflineError: LocalizedError {
    case notSaved
    var errorDescription: String? { "Not available offline" }
}

/// The iPhone's browsing calls: each answer is saved on the phone, and served from there when
/// the server can't be reached. Only what was browsed is saved; nothing is fetched ahead.
/// `saved` reads the same answers on their own: never asks the server, never changes reachability.
final class CachedLibrary: LibraryService, @unchecked Sendable {
    let base: LibraryService
    let folder: URL
    let reachability: ServerReachability
    /// The finished downloads' items: found by offline search, and their positions (kept on the
    /// phone) shown on saved cards.
    let downloaded: @MainActor () -> [BaseItem]
    /// Read only what was saved: no server call, no reachability change.
    private let savedOnly: Bool
    /// False on the Mac and Apple TV: answers are kept for the next launch's first look (`saved`), and never
    /// stand in for a server that can't be reached. That is an error there, as before.
    private let fallsBack: Bool

    init(base: LibraryService, folder: URL, reachability: ServerReachability,
         downloaded: @escaping @MainActor () -> [BaseItem], savedOnly: Bool = false, fallsBack: Bool = true) {
        self.base = base
        self.folder = folder
        self.reachability = reachability
        self.downloaded = downloaded
        self.savedOnly = savedOnly
        self.fallsBack = fallsBack
    }

    /// The same saved answers, on their own: what the phone saved last time, without asking
    /// the server or saying anything about it.
    var saved: CachedLibrary {
        CachedLibrary(base: base, folder: folder, reachability: reachability, downloaded: downloaded, savedOnly: true, fallsBack: fallsBack)
    }

    /// Under Caches: iOS may empty it, which loses only offline pages, never downloads.
    static let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("OfflineLibrary")

    /// A folder per server and user.
    static func folder(server: URL, userId: String, root: URL = root) -> URL {
        root.appendingPathComponent(hash(server.absoluteString + "|" + userId))
    }

    /// Sign-out: every saved page, for every server and user.
    static func clear(root: URL = root) {
        try? FileManager.default.removeItem(at: root)
    }

    func libraries() async throws -> [BaseItem] { try await cached("libraries") { try await base.libraries() } }
    /// The libraries as last answered, read on the spot (one small file): the iPhone's tab bar
    /// has its library tabs in its first frame, instead of gaining them when the server answers.
    var savedLibraries: [BaseItem] {
        (try? Data(contentsOf: file("libraries"))).flatMap { try? JSONDecoder().decode([BaseItem].self, from: $0) } ?? []
    }
    func resumeItems() async throws -> [BaseItem] { try await cached("resume") { try await base.resumeItems() } }
    func nextUp(limit: Int, seriesId: String?) async throws -> [BaseItem] {
        try await cached("nextUp|\(limit)|\(seriesId ?? "")") { try await base.nextUp(limit: limit, seriesId: seriesId) }
    }
    func latest(limit: Int) async throws -> [BaseItem] { try await cached("latest|\(limit)") { try await base.latest(limit: limit) } }
    func items(_ query: ItemQuery) async throws -> ItemsResult {
        guard let term = query.searchTerm, !term.isEmpty else { return try await cached("items|\(query)") { try await base.items(query) } }
        if savedOnly { return await search(query, term: term) }
        if await reachability.isOffline { return await search(query, term: term) }
        do {
            return try await cached("items|\(query)") { try await base.items(query) }
        } catch OfflineError.notSaved {
            return await search(query, term: term)
        }
    }
    func similar(to itemId: String, limit: Int) async throws -> [BaseItem] {
        try await cached("similar|\(itemId)|\(limit)") { try await base.similar(to: itemId, limit: limit) }
    }
    func genres(libraryId: String?) async throws -> [NameGuidPair] {
        try await cached("genres|\(libraryId ?? "")") { try await base.genres(libraryId: libraryId) }
    }
    func seasons(seriesId: String) async throws -> [BaseItem] {
        try await cached("seasons|\(seriesId)") { try await base.seasons(seriesId: seriesId) }
    }
    func episodes(seriesId: String, seasonId: String) async throws -> [BaseItem] {
        try await cached("episodes|\(seriesId)|\(seasonId)") { try await base.episodes(seriesId: seriesId, seasonId: seasonId) }
    }
    func item(id: String) async throws -> BaseItem { try await cached("item|\(id)") { try await base.item(id: id) } }

    /// Never from the phone: marking watched offline isn't offered.
    func markPlayed(_ itemId: String, played: Bool) async throws -> UserItemData {
        if savedOnly { throw OfflineError.notSaved }
        do {
            return try await base.markPlayed(itemId, played: played)
        } catch where Self.isNetwork(error) {
            await reachability.unreachable()
            throw error
        }
    }

    func primaryImageURL(for item: BaseItem, maxHeight: Int) -> URL? { base.primaryImageURL(for: item, maxHeight: maxHeight) }
    func backdropImageURL(for item: BaseItem, maxWidth: Int) -> URL? { base.backdropImageURL(for: item, maxWidth: maxWidth) }

    // MARK: Saving and serving

    /// Online: ask the server and save its answer. Offline, or when the server can't be reached:
    /// the saved answer. A server error (a 500) is shown as it is.
    private func cached<T: Codable & Sendable>(_ key: String, _ call: () async throws -> T) async throws -> T {
        if !savedOnly {
            let offline = fallsBack ? await reachability.isOffline : false
            if !offline {
                do {
                    let value = try await call()
                    if let data = try? JSONEncoder().encode(value) {
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try? data.write(to: file(key), options: .atomic)
                    }
                    return value
                } catch where fallsBack && Self.isNetwork(error) {
                    await reachability.unreachable()
                }
            }
        }
        guard let data = try? Data(contentsOf: file(key)), let saved = try? JSONDecoder().decode(T.self, from: data) else {
            throw OfflineError.notSaved
        }
        return await withDownloadPositions(saved)
    }

    private func file(_ key: String) -> URL { folder.appendingPathComponent(Self.hash(key) + ".json") }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func isNetwork(_ error: Error) -> Bool {
        if case JellyfinError.network = error { return true }
        return error is URLError
    }

    /// A saved card of a downloaded title shows where the phone is in it.
    private func withDownloadPositions<T>(_ value: T) async -> T {
        let positions = Dictionary(await downloaded().map { ($0.id, $0.userData) }, uniquingKeysWith: { a, _ in a })
        func fix(_ item: BaseItem) -> BaseItem {
            guard let data = positions[item.id] else { return item }
            var item = item
            item.userData = data
            return item
        }
        switch value {
        case let items as [BaseItem]: return items.map(fix) as! T
        case let result as ItemsResult: return ItemsResult(items: result.items.map(fix), totalRecordCount: result.totalRecordCount,
                                                           startIndex: result.startIndex) as! T
        case let item as BaseItem: return fix(item) as! T
        default: return value
        }
    }

    /// Offline search: titles in every saved answer and the downloads whose name matches,
    /// ignoring case and accents.
    /// ponytail: reads every saved file per search; keep an index in memory if it shows in a profile.
    private func search(_ query: ItemQuery, term: String) async -> ItemsResult {
        var all = await downloaded()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        for file in files {
            guard let data = try? Data(contentsOf: file) else { continue }
            if let result = try? decoder.decode(ItemsResult.self, from: data) { all += result.items }
            else if let items = try? decoder.decode([BaseItem].self, from: data) { all += items }
            else if let item = try? decoder.decode(BaseItem.self, from: data) { all.append(item) }
        }
        var seen = Set<String>()
        let titles: Set<ItemKind> = [.movie, .series, .episode]
        let matches = all.filter { item in
            guard let type = item.type, titles.contains(type), seen.insert(item.id).inserted else { return false }
            return item.name?.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        .sorted { ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending }
        return ItemsResult(items: Array(matches.dropFirst(query.startIndex).prefix(query.limit)),
                           totalRecordCount: matches.count, startIndex: query.startIndex)
    }
}

/// Whether the server can be reached. It goes offline when a call fails for want of a connection,
/// and comes back only once `/System/Info/Public` answers: checked at launch, when the network
/// changes, on return to the app, on Try again, and every minute while offline.
@MainActor
@Observable
final class ServerReachability {
    private(set) var isOffline = false
    /// True when the server answered in time.
    @ObservationIgnored var probe: () async -> Bool
    @ObservationIgnored var interval: Duration = .seconds(60)
    @ObservationIgnored private var loop: Task<Void, Never>?

    init(probe: @escaping () async -> Bool = { true }) {
        self.probe = probe
    }

    func check() async {
        if await probe() {
            isOffline = false
            loop?.cancel()
            loop = nil
        } else {
            unreachable()
        }
    }

    func unreachable() {
        isOffline = true
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.interval ?? .seconds(60))
                guard !Task.isCancelled, let self else { return }
                await self.check()
            }
        }
    }

    /// `GET /System/Info/Public`, given 4 s: a home server answers in milliseconds.
    nonisolated static func answers(_ client: JellyfinClient) async -> Bool {
        let request = URLRequest(url: client.url("/System/Info/Public"), timeoutInterval: 4)
        let response = try? await URLSession.shared.data(for: request)
        return (response?.1 as? HTTPURLResponse)?.statusCode == 200
    }
}
