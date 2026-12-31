import Foundation
import ImageIO
import JellyfinKit
import Observation
import PlayerCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Moves the bytes: on the iPhone a background `URLSession` (`DownloadManager`). It saves a
/// finished file at `destination` before calling `Downloads.finished`, since the system deletes
/// its temporary file afterwards.
protocol DownloadTransfer: AnyObject {
    func begin(id: String, request: URLRequest, resumeData: Data?, destination: URL)
    func cancel(id: String)
    func cancelAll()
}

/// The server calls downloads need.
protocol DownloadServer: ProgressServer {
    /// The account this server speaks for, "address|user id"; nil without a signed-in user.
    var account: String? { get }
    /// What PlaybackInfo offers at the download quality: the original (Direct Play) or a copy.
    func resolveDownload(_ item: BaseItem) async throws -> ResolvedStream
    func item(id: String) async throws -> BaseItem
    func nextUp(limit: Int, seriesId: String?) async throws -> [BaseItem]
    func episodes(seriesId: String, from startItemId: String, limit: Int) async throws -> [BaseItem]
    func resumeItems(limit: Int) async throws -> [BaseItem]
    func endEncoding(playSessionId: String) async throws
    /// A request for one of the server's URLs, signed in.
    func request(_ url: URL) -> URLRequest
    func subtitleURL(itemId: String, mediaSourceId: String, streamIndex: Int, picture: Bool) -> URL
    func posterURL(for item: BaseItem) -> URL?
    /// The title's intro, recap and credits (`GET /MediaSegments/{itemId}`), for the skip button offline.
    func segmentsURL(itemId: String) -> URL
    /// One sheet of the scrub previews.
    func previewURL(itemId: String, mediaSourceId: String, width: Int, index: Int) -> URL
    /// Tinyfin's own strings on the server: the queue the Mac fills (`SendToPhone`).
    func customPreferences(id: String) async throws -> [String: String]
    func setCustomPreferences(_ preferences: [String: String], id: String) async throws
    /// The subtitle language in the user's Jellyfin profile, if set.
    func subtitlePreferences() async throws -> SubtitlePreferences
    /// When the user last watched any episode of the series (Jellyfin's date text), if ever.
    func seriesLastPlayedDate(seriesId: String) async throws -> String?
}

extension DownloadServer {
    func subtitlePreferences() async throws -> SubtitlePreferences { SubtitlePreferences() }
    func seriesLastPlayedDate(seriesId: String) async throws -> String? { nil }
}

/// Films and episodes on the phone: starting, finishing, retrying and deleting downloads, sending
/// back what was watched, Smart Downloads and Downloads for you.
@MainActor
@Observable
final class Downloads {
    private(set) var records: [DownloadRecord] = []
    /// Bytes received so far, for downloads under way.
    private(set) var received: [String: Int64] = [:]
    /// No Wi-Fi: downloads wait (the session only uses Wi-Fi).
    var waitingForWiFi = false
    /// Any network at all; without one the app opens on Downloads.
    var isOnline = true
    /// The download being played: never deleted from under the player.
    var playingId: String?
    /// Counts posters saved: a row shows its poster by the file being there, which SwiftUI can't
    /// watch, so it reads this to redraw when one arrives.
    private(set) var postersArrived = 0

    @ObservationIgnored let store: DownloadStore
    @ObservationIgnored private var queue: ProgressQueue
    @ObservationIgnored weak var transfer: DownloadTransfer?
    @ObservationIgnored var server: () -> DownloadServer?
    @ObservationIgnored var freeBytes: () -> Int64 = { Downloads.volumeFreeBytes() }
    /// Reads a finished file's start and length (`MediaFileInfo.read` in the app).
    @ObservationIgnored var probe: (URL) throws -> (start: Double, duration: Double?)
    /// The device's languages, most preferred first (`Locale.preferredLanguages` in the app).
    /// Called when a download is done, wherever the app is (iOS also finishes downloads with the
    /// app in the background): the iPhone sends it on to the car.
    @ObservationIgnored var onFinished: (() -> Void)?
    @ObservationIgnored var preferredLanguages: () -> [String] = { Locale.preferredLanguages }

    /// The subtitle languages worth keeping: the device's and the one in the user's Jellyfin profile.
    var subtitleLanguages: Set<String> {
        SubtitleLanguages.codes(preferredLanguages: preferredLanguages(), jellyfinPreference: store.subtitleLanguage)
    }
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var beginning: Set<String> = []
    /// Titles asked for whose record isn't saved yet: the server is being asked about them.
    @ObservationIgnored private var adding: Set<String> = []
    /// When unfinished downloads were last checked for being watched (internal for tests).
    @ObservationIgnored var lastWatchedCheck: Date?
    /// Downloads whose missing subtitles were asked for this launch: a track the server never
    /// sends would otherwise hold every sync for its timeout, and each ask re-reads the whole file.
    @ObservationIgnored private var subtitlesAsked: Set<String> = []
    /// Titles whose scrub previews are all here, or that have none.
    @ObservationIgnored private var previewsSettled: Set<String> = []
    /// The pass fetching them, if one is under way (internal for tests).
    @ObservationIgnored private(set) var previewsTask: Task<Void, Never>?
    @ObservationIgnored private var lastProgressRefresh: Date?
    /// Counts sign-outs, so work started before one doesn't write after it.
    @ObservationIgnored private var accountGeneration = 0
    /// Tries for a server copy before giving up: each is a full new encode.
    static let copyAttempts = 3

    init(store: DownloadStore, server: @escaping () -> DownloadServer?,
         probe: @escaping (URL) throws -> (start: Double, duration: Double?)) {
        self.store = store
        self.server = server
        self.probe = probe
        queue = ProgressQueue(url: store.root.appendingPathComponent("progress.json"))
        records = store.records()
    }

    func record(_ id: String) -> DownloadRecord? { records.first { $0.id == id } }

    /// 0...1 for a download under way. A copy's size is an estimate, so it stops at 99% until done.
    func fraction(_ record: DownloadRecord) -> Double {
        if record.isDone { return 1 }
        guard record.expectedBytes > 0 else { return 0 }
        return min(0.99, Double(received[record.id] ?? record.receivedBytes) / Double(record.expectedBytes))
    }

    /// The service the player uses for a finished download, with the newer of the card's position
    /// and the phone's own (kept on the record, so it outlasts sending it to the server).
    func playbackService(for item: BaseItem) -> LocalPlaybackService? {
        guard var record = record(item.id), record.isDone else { return nil }
        // The subtitle settings as they are now, not as they were when it was downloaded.
        if let source = record.source {
            record.item.mediaSources![0].defaultSubtitleStreamIndex = SubtitleSelection.offlineTrack(
                for: source, preferences: SubtitlePreferences(language: store.subtitleLanguage, mode: store.subtitleMode),
                isCopy: record.isCopy)?.index
        }
        let watched = { (data: UserItemData?) in data?.lastPlayedDate.flatMap(ProgressQueue.date) ?? .distantPast }
        let userData = watched(item.userData) > watched(record.item.userData) ? item.userData : record.item.userData
        return LocalPlaybackService(record: record, folder: store.folder(record.id), userData: userData,
                                    whatFollows: { [weak self] item in await self?.following(item) ?? nil }) { [weak self] id, position, stopped in
            Task { @MainActor in self?.played(id, position: position, stopped: stopped) }
        }
    }

    /// The episode after a downloaded one, for the player's Next Episode. The server's order when it answers:
    /// the next one need not be on the phone. Offline, or when the server doesn't answer, the next one that is.
    func following(_ item: BaseItem) async -> BaseItem? {
        guard item.type == .episode else { return nil }
        if isOnline, let server = server(), let seriesId = item.seriesId {
            if let list = try? await server.episodes(seriesId: seriesId, from: item.id, limit: 2) {
                return list.first { $0.id != item.id }
            }
        }
        return DownloadPlanner.nextOnPhone(after: item, in: records)
    }

    // MARK: Starting

    func download(_ item: BaseItem, kind: DownloadRecord.Kind = .user) async {
        // The record is saved once the server has answered: a second ask meanwhile (a double tap) must not
        // put a fresh record over the one whose download has begun by then.
        guard record(item.id) == nil, !adding.contains(item.id), let server = server() else { return }
        adopt(server)
        adding.insert(item.id)
        let full = (try? await server.item(id: item.id)) ?? item
        adding.remove(item.id)
        // What it will be is settled by the server when the download begins.
        let record = DownloadRecord(item: full, kind: kind, isCopy: !DownloadSize.isOriginal(full),
                                    mediaFile: "media", expectedBytes: DownloadSize.estimate(full) ?? 0)
        save(record)
        await startNext()
    }

    /// Begins queued downloads: originals at once, server copies one at a time (each is a full
    /// encode on the server).
    func startNext() async {
        guard let server = server(), let transfer else { return }
        for record in records where record.status == .queued {
            // One server copy at a time, counting one whose PlaybackInfo is still out.
            if record.isCopy && records.contains(where: { $0.isCopy && ($0.status == .downloading || beginning.contains($0.id)) }) { continue }
            await begin(record, server: server, transfer: transfer)
        }
        startPreviews()
    }

    private func begin(_ queued: DownloadRecord, server: DownloadServer, transfer: DownloadTransfer, resumeData: Data? = nil) async {
        // A record stays queued while its PlaybackInfo is out: a second startNext then must not
        // begin it again (two transfers, two finishes).
        guard !beginning.contains(queued.id) else { return }
        beginning.insert(queued.id)
        var done = false
        defer { if !done { beginning.remove(queued.id) } }
        var record = queued
        do {
            let stream = try await server.resolveDownload(record.item)
            guard self.record(record.id) != nil else {   // deleted meanwhile
                if let session = stream.playSessionId { try? await server.endEncoding(playSessionId: session) }
                return
            }
            record.isCopy = stream.playMethod != .directPlay
            record.playSessionId = record.isCopy ? stream.playSessionId : nil
            let container = (stream.mediaSource.container ?? "mkv").split(separator: ",").first.map(String.init) ?? "mkv"
            record.mediaFile = "media." + (record.isCopy ? "ts" : container)
            let subtitles = Self.subtitlesToFetch(stream.mediaSource, isCopy: record.isCopy, languages: subtitleLanguages)
            record.item.mediaSources = [DownloadedSource.make(stream.mediaSource, isCopy: record.isCopy, audio: nil,
                                                              subtitles: Set(subtitles.map(\.index)))]
            record.expectedBytes = record.isCopy ? (DownloadSize.copy(record.item) ?? record.expectedBytes)
                                                 : (stream.mediaSource.size ?? record.expectedBytes)
            guard freeBytes() > record.expectedBytes + 500_000_000 else {
                record.status = .failed("Not enough space on this iPhone")
                save(record)
                return
            }
            record.status = .downloading
            save(record)
            PlayerLog.network("Download: \(record.id) \(record.isCopy ? "server copy" : "original"), ~\(record.expectedBytes / 1_000_000) MB")
            transfer.begin(id: record.id, request: server.request(stream.url), resumeData: resumeData,
                           destination: store.file(record.id, record.mediaFile))
            // Begun: from here a failure (resumed by `failed`) may begin it again.
            beginning.remove(record.id)
            done = true
            await fetchExtras(record, subtitles: subtitles, server: server)
        } catch where Self.isOffline(error) {
            // The connection dropped before the transfer began (common on cellular), or iOS ended
            // the background time: stay queued, and the next sync or launch begins it again. Only a
            // real answer from the server fails it.
            guard self.record(record.id) != nil else { return }   // deleted meanwhile
            PlayerLog.network("Download: \(record.id) waits, the server was out of reach: \(error)")
            record.status = .queued
            save(record)
        } catch {
            guard self.record(record.id) != nil else { return }
            record.status = .failed(Self.describe(error))
            save(record)
        }
    }

    /// No usable answer from the server (connection lost, offline, timed out, a proxy's 408, 429,
    /// 502–504, or the request cancelled when iOS ended the background time): worth trying
    /// again later, unlike a real refusal.
    static func isOffline(_ error: Error) -> Bool {
        if error is URLError || error is CancellationError { return true }
        switch error as? JellyfinError {
        case .network?: return true
        case .server(let status, _)?: return [408, 429, 502, 503, 504].contains(status)
        default: return false
        }
    }

    /// Where the user is in each download, as Jellyfin knows it: watching on the TV or the Mac
    /// moves a download's resume point too, so the phone and the car pick up there. Viewing the
    /// phone hasn't sent yet wins, and so does a newer one already on the download. One request
    /// per download, so at most every 15 minutes.
    private func refreshProgress(_ server: DownloadServer, now: Date = Date()) async {
        if let last = lastProgressRefresh, now.timeIntervalSince(last) < 15 * 60 { return }
        lastProgressRefresh = now
        for record in records where record.isDone && queue.entries[record.id] == nil {
            guard let remote = try? await server.userData(itemId: record.id),
                  let remoteDate = remote.lastPlayedDate.flatMap(ProgressQueue.date) else { continue }
            // Read again after the request: the user may have watched on the phone meanwhile.
            guard queue.entries[record.id] == nil, var updated = self.record(record.id) else { continue }
            let local = updated.item.userData?.lastPlayedDate.flatMap(ProgressQueue.date) ?? .distantPast
            guard remoteDate > local else { continue }
            updated.item.userData = remote
            save(updated)
        }
        // And each downloaded series as a whole: its watched episodes may be gone from the phone.
        let generation = accountGeneration
        let series = Set(records.filter(\.isDone).compactMap(\.item.seriesId))
        var known = store.seriesLastPlayed.filter { series.contains($0.key) }   // only series still downloaded
        for seriesId in series {
            do { known[seriesId] = try await server.seriesLastPlayedDate(seriesId: seriesId) }   // nil: never watched (or marked unwatched)
            catch { continue }   // keep the last answer
        }
        // A sign-out meanwhile: these dates were the previous user's.
        guard generation == accountGeneration else { return }
        store.seriesLastPlayed = known
    }

    /// When the user last watched any episode of a series: the latest of what the server said and
    /// what the phone has seen since (its downloads, and viewing not sent yet).
    func seriesLastPlayed(_ seriesId: String) -> Date? {
        seriesLastPlayedLookup()(seriesId)
    }

    /// `seriesLastPlayed` for many series at once: the store is read once.
    func seriesLastPlayedLookup() -> (String) -> Date? {
        let stored = store.seriesLastPlayed
        let records = self.records
        let entries = queue.entries
        return { seriesId in
            let episodes = records.filter { $0.item.seriesId == seriesId }
            let dates = [stored[seriesId].flatMap(ProgressQueue.date)]
                + episodes.map { $0.item.userData?.lastPlayedDate.flatMap(ProgressQueue.date) }
                + episodes.map { entries[$0.id]?.watched }
            return dates.compactMap { $0 }.max()
        }
    }

    /// Downloads from before the language rule (or a language the user dropped) keep only the
    /// subtitle files in the user's languages; the others are deleted with their tracks. The car
    /// mirrors what the phone holds, so it follows.
    func pruneSubtitles() {
        let languages = subtitleLanguages
        guard !languages.isEmpty else { return }
        for record in records where record.isDone {
            guard var updated = self.record(record.id), let streams = updated.source?.mediaStreams else { continue }
            let dropped = streams.filter { $0.type == .subtitle && !SubtitleLanguages.keep($0, languages: languages) }
                .filter { stream in [false, true].contains { picture in
                    FileManager.default.fileExists(atPath: store.file(record.id, LocalPlaybackService.subtitleFile(stream.index, picture: picture)).path)
                } }
            guard !dropped.isEmpty else { continue }
            for stream in dropped {
                for picture in [false, true] {
                    try? FileManager.default.removeItem(at: store.file(record.id, LocalPlaybackService.subtitleFile(stream.index, picture: picture)))
                }
            }
            let gone = Set(dropped.map(\.index))
            updated.item.mediaSources![0].mediaStreams?.removeAll { $0.type == .subtitle && gone.contains($0.index) }
            if let index = updated.source?.defaultSubtitleStreamIndex, gone.contains(index) {
                updated.item.mediaSources![0].defaultSubtitleStreamIndex = nil
            }
            save(updated)
        }
    }

    /// The tracks the downloaded file doesn't carry: all of them for a copy (picture ones too, the
    /// ones the server has extracted, or a film with only PGS has none), the external text ones for
    /// an original.
    /// Only the user's languages (`SubtitleLanguages`): a remux can carry dozens of tracks, and each
    /// picture one is ~30 MB.
    static func subtitlesToFetch(_ source: MediaSourceInfo, isCopy: Bool, languages: Set<String> = []) -> [(index: Int, picture: Bool)] {
        source.subtitleStreams.compactMap { stream in
            if !isCopy && stream.isExternal != true { return nil }
            if !SubtitleLanguages.keep(stream, languages: languages) { return nil }
            if !stream.isImageSubtitle { return (stream.index, false) }
            return isCopy ? (stream.index, true) : nil
        }
    }

    /// The poster, the segments and the subtitle files: small, fetched while the app is open. A
    /// picture track the server hasn't extracted yet is simply left out. The poster goes first: each
    /// subtitle can take its whole timeout, and the app may be suspended by then.
    private func fetchExtras(_ record: DownloadRecord, subtitles: [(index: Int, picture: Bool)], server: DownloadServer) async {
        let urls: [(URL, String)] = subtitles.map { sub in
            (server.subtitleURL(itemId: record.id, mediaSourceId: record.source?.id ?? record.id, streamIndex: sub.index, picture: sub.picture),
             LocalPlaybackService.subtitleFile(sub.index, picture: sub.picture))
        }
        if let poster = server.posterURL(for: record.item) {
            await fetch(poster, to: LocalPlaybackService.posterFile, of: record.id, server: server)
        }
        // Where the intro, recap and credits are, for the skip button offline.
        _ = await fetchFile(server.segmentsURL(itemId: record.id), to: LocalPlaybackService.segmentsFile, of: record.id,
                            server: server, accept: { (try? MediaSegment.list(from: $0)) != nil })
        for (url, name) in urls { await fetch(url, to: name, of: record.id, server: server) }
        if var updated = self.record(record.id), updated.item.mediaSources != nil {
            // Keep only the subtitle tracks whose files arrived.
            let fetched = Set(subtitles.filter { FileManager.default.fileExists(atPath: store.file(record.id, LocalPlaybackService.subtitleFile($0.index, picture: $0.picture)).path) }.map(\.index))
            let missing = Set(subtitles.map(\.index)).subtracting(fetched)
            if !missing.isEmpty {
                updated.item.mediaSources![0].mediaStreams?.removeAll { $0.type == .subtitle && missing.contains($0.index) }
            }
            save(updated)
        }
    }

    private enum Fetched { case saved, refused, unreachable, gone }

    @discardableResult
    private func fetch(_ url: URL, to name: String, of id: String, server: DownloadServer) async -> Bool {
        await fetchFile(url, to: name, of: id, server: server) == .saved
    }

    /// `gone`: the download was deleted meanwhile.
    private func fetchFile(_ url: URL, to name: String, of id: String, server: DownloadServer,
                           accept: (Data) -> Bool = { _ in true }) async -> Fetched {
        var request = server.request(url)
        request.timeoutInterval = 15
        request.allowsCellularAccess = false   // like the downloads; a remux's picture tracks are hundreds of MB
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return .unreachable }
        guard record(id) != nil else { return .gone }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        // A proxy's answer while the server restarts is no refusal.
        if Self.isOffline(JellyfinError.server(status: status, message: nil)) { return .unreachable }
        guard status == 200, accept(data) else { return .refused }
        guard (try? data.write(to: store.file(id, name), options: .atomic)) != nil else { return .refused }
        if name == LocalPlaybackService.posterFile { postersArrived += 1 }
        return .saved
    }

    /// Posters that didn't come with their download (the app was suspended, the server was slow
    /// or offline) are asked for again whenever the downloads sync.
    private func fetchMissingPosters(_ server: DownloadServer) async {
        for record in records where !FileManager.default.fileExists(atPath: store.file(record.id, LocalPlaybackService.posterFile).path) {
            if let url = server.posterURL(for: record.item) { await fetch(url, to: LocalPlaybackService.posterFile, of: record.id, server: server) }
        }
    }

    /// Fetches the scrub previews still missing, one pass at a time and beside everything else: a
    /// film's sheets are megabytes, and neither the next download nor a sync waits for them.
    private func startPreviews() {
        guard previewsTask == nil, let server = server() else { return }
        previewsTask = Task {
            await fetchMissingPreviews(server)
            previewsTask = nil
        }
    }

    /// The previews of every title downloading or here, also ones from before they were saved. The
    /// pass ends when the server can't be reached; a title it refuses, or has no pictures for, is
    /// left until the app starts again.
    private func fetchMissingPreviews(_ server: DownloadServer) async {
        var seen: Set<String> = []
        while !Task.isCancelled, let record = records.first(where: {
            ($0.isDone || $0.status == .downloading) && !previewsSettled.contains($0.id) && !seen.contains($0.id)
        }) {
            let id = record.id
            seen.insert(id)
            if record.item.trickplay(for: record.source?.id) == nil {
                guard record.isDone else { continue }   // its record is still being written
                // Made since, or the record is older than the pictures: the server knows.
                let full: BaseItem
                do { full = try await server.item(id: id) } catch {
                    if Self.isOffline(error) { return }
                    previewsSettled.insert(id)
                    continue
                }
                guard var current = self.record(id) else { continue }
                guard full.trickplay(for: current.source?.id) != nil else { previewsSettled.insert(id); continue }
                current.item.trickplay = full.trickplay
                save(current)
            }
            guard await fetchPreviews(id, server: server) else { return }
        }
    }

    /// Saves a title's sheets that aren't here yet (about 1 MB for each 16 minutes of film). False
    /// when the server couldn't be reached; the next pass goes on from there.
    private func fetchPreviews(_ id: String, server: DownloadServer) async -> Bool {
        guard let record = record(id), let info = record.item.trickplay(for: record.source?.id) else { return true }
        for index in 0..<info.sheetCount {
            let name = LocalPlaybackService.previewFile(width: info.width, index: index)
            if FileManager.default.fileExists(atPath: store.file(id, name).path) { continue }
            let url = server.previewURL(itemId: id, mediaSourceId: record.source?.id ?? id, width: info.width, index: index)
            switch await fetchFile(url, to: name, of: id, server: server, accept: Self.isImage) {
            case .saved: continue
            case .refused: previewsSettled.insert(id); return true
            case .unreachable: return false
            case .gone: return true
            }
        }
        if self.record(id) != nil { previewsSettled.insert(id) }
        return true
    }

    /// Not a login page from a hotel's Wi-Fi, which would be kept in the picture's place.
    static func isImage(_ data: Data) -> Bool {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType) != nil
    }

    /// Downloads not finished yet that were marked watched (or watched elsewhere) since they
    /// began: cancelled. Finished ones stay; Downloads for you deletes its own when the plan moves
    /// on. Failed ones aren't asked about; the rest are asked at once, at most every 5 minutes.
    private func cancelWatched(_ server: DownloadServer, now: Date = Date()) async {
        if let last = lastWatchedCheck, now.timeIntervalSince(last) < 5 * 60 { return }
        lastWatchedCheck = now
        let unfinished = records.filter { record in
            if case .failed = record.status { return false }
            return !record.isDone && record.id != playingId
        }
        let answers = await withTaskGroup(of: (String, UserItemData?).self) { group in
            for record in unfinished { group.addTask { (record.id, try? await server.userData(itemId: record.id)) } }
            var all: [String: UserItemData] = [:]
            for await (id, data) in group { all[id] = data }
            return all
        }
        for record in unfinished {
            guard let remote = answers[record.id] else { continue }
            var item = record.item
            item.userData = remote
            guard SendToPhone.watched(item, since: record.added), self.record(record.id)?.isDone == false,
                  record.id != playingId else { continue }
            PlayerLog.network("Download: \(record.id) watched since it began, cancelled")
            delete(record.id, byUser: false)
        }
    }

    /// Titles the Mac queued (`SendToPhone`), downloaded as if tapped here. One already here, or
    /// gone from the server, leaves the queue too; any other failure leaves the rest for next time.
    /// Before Smart Downloads and Downloads for you, so they count against those.
    private func takeSent(_ server: DownloadServer) async -> (prefs: [String: String], taken: [String])? {
        guard let prefs = try? await server.customPreferences(id: SendToPhone.recordId) else { return nil }
        var taken: [String] = []
        for id in SendToPhone.queued(prefs) {
            if record(id) == nil {
                do {
                    let item = try await server.item(id: id)
                    // Marked watched since the Mac queued it: taken off the queue, not downloaded.
                    if let queued = SendToPhone.queuedAt(id, in: prefs), SendToPhone.watched(item, since: queued) {
                        PlayerLog.network("Download: \(id) watched since it was queued, not downloaded")
                    } else {
                        await download(item)
                    }
                } catch JellyfinError.server(status: 404, _) {
                } catch {
                    break
                }
            }
            taken.append(id)
        }
        return (prefs, taken)
    }

    /// At the end of a sync, one write: what was taken off the queue, and what the phone now holds
    /// (the Mac shows those as On phone). Nothing is written when neither changed.
    /// ponytail: a delete on the phone reaches the Mac at the next sync, not at once.
    private func tellTheMac(_ sent: (prefs: [String: String], taken: [String])?, server: DownloadServer) async {
        guard let sent else { return }
        let held = Set(records.map(\.id))
        guard !sent.taken.isEmpty || !SendToPhone.hasPhone(sent.prefs) || SendToPhone.held(sent.prefs) != held else { return }
        // Read again just before writing: the Mac may have queued something meanwhile.
        let fresh = (try? await server.customPreferences(id: SendToPhone.recordId)) ?? sent.prefs
        try? await server.setCustomPreferences(SendToPhone.taking(sent.taken, holding: held, from: fresh), id: SendToPhone.recordId)
    }

    /// Subtitle tracks that didn't come with their download, asked for again whenever the downloads
    /// sync. Jellyfin pulls a track out of the file only when asked, reading the whole file, which
    /// for a 4K remux takes minutes: the first request gives up, but it starts the extraction.
    /// Last in the sync, since a track still being extracted holds each request for its timeout.
    private func fetchMissingSubtitles(_ server: DownloadServer) async {
        for record in records where record.isDone && !subtitlesAsked.contains(record.id) {
            guard let full = try? await server.item(id: record.id),
                  let source = full.mediaSources?.first(where: { $0.id == record.source?.id }) ?? full.mediaSources?.first
            else { continue }
            subtitlesAsked.insert(record.id)
            // From the disk, not the record: a record can list a track whose fetch was cut short.
            let wanted = Self.subtitlesToFetch(source, isCopy: record.isCopy, languages: subtitleLanguages).filter {
                !FileManager.default.fileExists(atPath: store.file(record.id, LocalPlaybackService.subtitleFile($0.index, picture: $0.picture)).path)
            }
            var arrived: Set<Int> = []
            for sub in wanted {
                let url = server.subtitleURL(itemId: record.id, mediaSourceId: record.source?.id ?? record.id,
                                             streamIndex: sub.index, picture: sub.picture)
                if await fetch(url, to: LocalPlaybackService.subtitleFile(sub.index, picture: sub.picture), of: record.id, server: server) {
                    arrived.insert(sub.index)
                }
            }
            guard !arrived.isEmpty, var current = self.record(record.id), current.source != nil else { continue }
            let listed = Set(current.source?.subtitleStreams.map(\.index) ?? [])
            let added = source.subtitleStreams.filter { arrived.contains($0.index) && !listed.contains($0.index) }.map { stream in
                var stream = stream
                stream.isExternal = true
                return stream
            }
            current.item.mediaSources![0].mediaStreams = ((current.source?.mediaStreams ?? []) + added).sorted { $0.index < $1.index }
            save(current)
        }
    }

    // MARK: Transfer events

    func progress(_ id: String, received bytes: Int64) { received[id] = bytes }

    /// The file is at its destination: check it, then mark it done.
    func finished(_ id: String) async {
        guard var record = record(id) else { return }
        received[id] = nil
        let url = store.file(id, record.mediaFile)
        let size = store.bytes(id)
        if let session = record.playSessionId, let server = server() {
            Task.detached { try? await server.endEncoding(playSessionId: session) }
        }
        record.playSessionId = nil
        do {
            // Probing reads megabytes of the file: off the main actor.
            let probe = self.probe
            let info = try await Task.detached { try probe(url) }.value
            // Deleted while the file was read (by the user, or cancelled as watched): stays deleted.
            guard self.record(id) != nil else { return }
            let runtime = Ticks.seconds(record.item.runTimeTicks ?? 0)
            // A copy the server stopped early can still end like a whole response. Not retried: its
            // encode failed (a full transcode disk cut The Tin Drum off twice at 8.1 GB), and each
            // retry is another full encode. A dropped connection is an error and does retry.
            if record.isCopy, runtime > 0, let duration = info.duration, duration < runtime * 0.99 {
                PlayerLog.engine("Download: \(id) ended at \(Int(duration)) s of \(Int(runtime)) s")
                try? FileManager.default.removeItem(at: url)
                record.status = .failed("The server stopped making the copy")
                save(record)
                await startNext()
                return
            }
            record.timelineOffset = -info.start
            record.receivedBytes = size
            record.status = .done
            record.finished = Date()
            save(record)
            PlayerLog.network(String(format: "Download: %@ done, %lld MB, starts at %.2f s", id, size / 1_000_000, info.start))
            onFinished?()
        } catch {
            await retry(record, reason: "The file can't be played")
            return
        }
        await startNext()
    }

    /// The transfer failed. An original resumes where it stopped; a copy starts again.
    func failed(_ id: String, error: Error, resumeData: Data?) async {
        guard var record = record(id) else { return }
        PlayerLog.network("Download: \(id) failed: \(error)\(resumeData != nil ? " (can resume)" : "")")
        received[id] = nil
        if (error as? URLError)?.code == .cancelled && resumeData == nil { return }   // deleted by the user
        if (error as NSError).code == NSURLErrorCannotWriteToFile || (error as NSError).code == NSFileWriteOutOfSpaceError {
            record.status = .failed("Not enough space on this iPhone")
            save(record)
            return
        }
        if !record.isCopy, let resumeData, let server = server(), let transfer, record.attempts < 5 {
            record.attempts += 1
            save(record)
            await begin(record, server: server, transfer: transfer, resumeData: resumeData)
            return
        }
        await retry(record, reason: Self.describe(error))
    }

    private func retry(_ failed: DownloadRecord, reason: String) async {
        var record = failed
        try? FileManager.default.removeItem(at: store.file(record.id, record.mediaFile))
        record.attempts += 1
        record.status = record.attempts < Self.copyAttempts ? .queued : .failed(reason)
        save(record)
        await startNext()
    }

    /// Try again after a failure: from the start, with fresh attempts.
    func tryAgain(_ id: String) async {
        guard var record = record(id) else { return }
        record.attempts = 0
        record.status = .queued
        save(record)
        await startNext()
    }

    /// Every failed download queued again from the start (the Downloads page's refresh).
    func tryAgainFailed() async {
        for var record in records {
            guard case .failed = record.status else { continue }
            record.attempts = 0
            record.status = .queued
            save(record)
        }
        await startNext()
    }

    // MARK: Deleting

    /// Deleted by the user: a pick of Downloads for you isn't picked again.
    func delete(_ id: String, byUser: Bool = true) {
        guard let record = record(id) else { return }
        transfer?.cancel(id: id)
        if let session = record.playSessionId, let server = server() {
            Task.detached { try? await server.endEncoding(playSessionId: session) }
        }
        if byUser && record.kind == .forYou { store.dismissed.insert(id) }
        if record.isDone && !store.carRemovals.contains(id) { store.carRemovals.append(id) }
        store.delete(id)
        previewsSettled.remove(id)
        records.removeAll { $0.id == id }
        received[id] = nil
    }

    /// Signing out: send what can be sent (briefly), then delete everything.
    func signOut() async {
        if let server = server() {
            _ = try? await withTimeout(5) { [queue] in await queue.flush(to: server) }
        }
        if let server = server() {
            for session in records.compactMap(\.playSessionId) {
                Task.detached { try? await server.endEncoding(playSessionId: session) }
            }
        }
        discardAll()
    }

    /// Everything on the phone goes, and nothing is sent: transfers, files, records, unsent viewing.
    private func discardAll() {
        transfer?.cancelAll()
        accountGeneration += 1
        lastProgressRefresh = nil
        previewsTask?.cancel()
        previewsSettled = []
        subtitlesAsked = []
        store.deleteAll()
        queue = ProgressQueue(url: store.root.appendingPathComponent("progress.json"))
        records = []
        received = [:]
    }

    /// The downloads belong to the account that made them. Another account signed in with no sign-out in
    /// between (the server ended the session, and someone else signed in): the first account's downloads
    /// and unsent viewing are not this one's to see or to send. An older install's downloads, saved before
    /// owners were written, go to whoever is signed in.
    private func adopt(_ server: DownloadServer) {
        guard let account = server.account, store.owner != account else { return }
        if store.owner != nil { discardAll() }
        store.owner = account
    }

    // MARK: Watching and keeping things ready

    /// From the player of a download: kept on the phone, then sent with the rest.
    func played(_ id: String, position: Double, stopped: Bool) {
        let runtime = record(id).map { Ticks.seconds($0.item.runTimeTicks ?? 0) }
        queue.record(itemId: id, positionSeconds: position, runtimeSeconds: runtime)
        showQueued(id, runtime: runtime)
        if stopped {
            if playingId == id { playingId = nil }
            Task { await sync() }
        }
    }

    /// Viewing in the car, in the order it happened: kept on the phone (stamped with the phone's
    /// time, as the car's clock can't be trusted) and sent to the server with the rest. The car's
    /// played flag is taken as it is. Stored before this returns, so the car can be told it's had.
    func carPlayed(_ events: [(itemId: String, positionSeconds: Double, played: Bool)], at date: Date = Date()) {
        for event in events {
            let runtime = record(event.itemId).map { Ticks.seconds($0.item.runTimeTicks ?? 0) }
            queue.record(itemId: event.itemId, positionSeconds: event.positionSeconds, runtimeSeconds: runtime,
                         ended: event.played, at: date)
            showQueued(event.itemId, runtime: runtime)
        }
    }

    /// The download's own copy of where the user is, for its row and the player.
    private func showQueued(_ id: String, runtime: Double?) {
        guard var record = record(id), let entry = queue.entries[id] else { return }
        record.item.userData = UserItemData(
            playbackPositionTicks: Ticks.from(seconds: entry.positionSeconds),
            playedPercentage: runtime.map { $0 > 0 ? entry.positionSeconds / $0 * 100 : 0 }, played: entry.played,
            lastPlayedDate: ISO8601DateFormatter().string(from: entry.watched))
        save(record)
    }

    /// Sends the progress waiting, then Smart Downloads and Downloads for you. Run at launch, on
    /// return to the foreground, when the network comes back, after a stop, and in the background.
    func sync() async {
        guard !syncing, let server = server() else { return }
        adopt(server)
        syncing = true
        defer { syncing = false }
        let generation = accountGeneration
        // Offline: keep the last ones. Signed out meanwhile: these were the previous user's.
        if let preferences = try? await server.subtitlePreferences(), generation == accountGeneration {
            // Another language: its tracks didn't come with the downloads, so ask for them now.
            if (preferences.language ?? "") != (store.subtitleLanguage ?? "") { subtitlesAsked = [] }
            store.subtitleLanguage = preferences.language
            store.subtitleMode = preferences.mode
        }
        pruneSubtitles()
        let settled = await queue.flush(to: server)
        await refreshProgress(server)
        await cancelWatched(server)
        let sent = await takeSent(server)
        await fetchMissingPosters(server)
        for (id, watched) in settled where watched {
            guard let finished = record(id), finished.isDone else { continue }
            let next = finished.item.seriesId == nil ? nil
                : try? await server.nextUp(limit: 1, seriesId: finished.item.seriesId).first
            let swap = DownloadPlanner.afterFinishing(finished, next: next, records: records)
            if let delete = swap.delete, delete != playingId { self.delete(delete, byUser: false) }
            if let (item, kind) = swap.download { await download(item, kind: kind) }
        }
        guard let nextUp = try? await server.nextUp(limit: DownloadPlanner.shows, seriesId: nil),
              let resume = try? await server.resumeItems(limit: 12) else {
            await startNext()
            await tellTheMac(sent, server: server)
            startPreviews()
            await fetchMissingSubtitles(server)
            return
        }
        var shows: [[BaseItem]] = []
        for episode in nextUp {
            var coming = [episode]
            if let seriesId = episode.seriesId,
               let list = try? await server.episodes(seriesId: seriesId, from: episode.id, limit: DownloadPlanner.episodes) {
                let unwatched = list.filter { $0.userData?.played != true }
                if !unwatched.isEmpty { coming = unwatched }
            }
            shows.append(coming)
        }
        store.dismissed = DownloadPlanner.stillDismissed(store.dismissed, shows: shows, resume: resume)
        let busy = Set(queue.entries.keys).union([playingId].compactMap { $0 })
        let plan = DownloadPlanner.forYou(shows: shows, resume: resume, records: records, dismissed: store.dismissed,
                                          busy: busy, freeBytes: freeBytes()) { DownloadSize.estimate($0) ?? 0 }
        for id in plan.delete { delete(id, byUser: false) }
        for item in plan.download { await download(item, kind: .forYou) }
        await startNext()
        await tellTheMac(sent, server: server)
        startPreviews()
        await fetchMissingSubtitles(server)
    }

    // MARK: Helpers

    private func save(_ record: DownloadRecord) {
        try? store.save(record)
        if let index = records.firstIndex(where: { $0.id == record.id }) { records[index] = record } else { records.append(record) }
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost: return "The connection was lost"
            case .timedOut: return "The server took too long"
            default: break
            }
        }
        if case JellyfinError.server(let status, _) = error { return "The server said \(status)" }
        return error.localizedDescription
    }

    static func volumeFreeBytes() -> Int64 {
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? Int64.max
    }
}

/// `DownloadServer` on the signed-in Jellyfin server.
struct JellyfinDownloadServer: DownloadServer {
    let client: JellyfinClient
    let capabilities: PlaybackCapabilities

    var account: String? { client.userId.map { "\(client.baseURL.absoluteString)|\($0)" } }

    func resolveDownload(_ item: BaseItem) async throws -> ResolvedStream {
        // Subtitle -1: nothing burnt in; the tracks come along as files.
        let response = try await client.playbackInfo(itemId: item.id, quality: .download, capabilities: capabilities,
                                                     startSeconds: 0, mediaSourceId: item.mediaSources?.first?.id,
                                                     subtitleStreamIndex: -1)
        return try client.resolveStream(itemId: item.id, response: response, startSeconds: 0)
    }

    func item(id: String) async throws -> BaseItem { try await client.item(id: id) }
    func nextUp(limit: Int, seriesId: String?) async throws -> [BaseItem] {
        try await client.nextUp(limit: limit, seriesId: seriesId, withMediaSources: true)
    }
    func episodes(seriesId: String, from startItemId: String, limit: Int) async throws -> [BaseItem] {
        try await client.episodes(seriesId: seriesId, from: startItemId, limit: limit)
    }
    func resumeItems(limit: Int) async throws -> [BaseItem] { try await client.resumeItems(limit: limit, withMediaSources: true) }
    func endEncoding(playSessionId: String) async throws { try await client.endEncoding(playSessionId: playSessionId) }
    func subtitlePreferences() async throws -> SubtitlePreferences { try await client.subtitlePreferences() }
    func seriesLastPlayedDate(seriesId: String) async throws -> String? { try await client.seriesLastPlayedDate(seriesId: seriesId) }
    func customPreferences(id: String) async throws -> [String: String] { try await client.customPreferences(id: id) }
    func setCustomPreferences(_ preferences: [String: String], id: String) async throws {
        try await client.setCustomPreferences(preferences, id: id)
    }
    func userData(itemId: String) async throws -> UserItemData? { try await client.userData(itemId: itemId) }
    func updateUserData(_ itemId: String, positionSeconds: Double, played: Bool, lastPlayed: Date) async throws -> UserItemData {
        try await client.updateUserData(itemId, positionSeconds: positionSeconds, played: played, lastPlayed: lastPlayed)
    }

    func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(client.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        return request
    }

    func subtitleURL(itemId: String, mediaSourceId: String, streamIndex: Int, picture: Bool) -> URL {
        client.externalSubtitleURL(itemId: itemId, mediaSourceId: mediaSourceId, streamIndex: streamIndex,
                                   format: picture ? "sup" : "srt")
    }

    func previewURL(itemId: String, mediaSourceId: String, width: Int, index: Int) -> URL {
        client.trickplaySheetURL(itemId: itemId, mediaSourceId: mediaSourceId, width: width, index: index)
    }

    func segmentsURL(itemId: String) -> URL { client.mediaSegmentsURL(itemId: itemId) }

    /// The series' poster for an episode (what the Downloads tab shows), else the item's.
    func posterURL(for item: BaseItem) -> URL? {
        if let series = item.seriesId { return client.url("/Items/\(series)/Images/Primary", query: ["maxHeight": "300"]) }
        return client.primaryImageURL(for: item, maxHeight: 300)
    }
}
