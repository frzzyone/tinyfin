import AVFoundation
import Foundation
import JellyfinKit
import PlayerCore
@testable import TinyJellyfin

final class FakeEngine: PlaybackEngine, @unchecked Sendable {
    let displayLayer = AVSampleBufferDisplayLayer()
    var state: EngineState = .idle
    var currentTime: Double = 0
    var duration: Double? = 600
    var videoSize: CGSize? = CGSize(width: 1920, height: 800)
    var videoFormatDescription: CMVideoFormatDescription?
    var frameRate: Double?
    var tracks: [MediaTrack] = []
    var isPlaying = false
    var volume: Float = 1
    var isMuted = false
    var speed: Float = 1
    var onEvent: (@MainActor (EngineEvent) -> Void)?

    var prepared: [(MediaSource, Double)] = []
    var switches: [(MediaSource, Double)] = []
    var seeks: [Double] = []
    var embeddedSubtitle: Int?
    var externalCues: [SubtitleCue]?
    var stopped = false
    var prepareError: Error?
    var switchError: Error?
    var switchDelay: TimeInterval = 0
    /// The switch finishes even when it is cancelled meanwhile.
    var switchLandsAnyway = false
    var prepareDelay: TimeInterval = 0

    func prepare(source: MediaSource, startAt: Double) async throws {
        prepared.append((source, startAt))
        if prepareDelay > 0 { try await Task.sleep(nanoseconds: UInt64(prepareDelay * 1_000_000_000)) }
        if let prepareError { throw prepareError }
        currentTime = startAt
        state = .paused
    }

    func play() { isPlaying = true; state = .playing }
    func pause() { isPlaying = false; state = .paused }

    func seek(to time: Double) async {
        seeks.append(time)
        currentTime = time
    }

    var audioTrackChanges: [Int] = []
    func selectAudioTrack(_ id: Int) async { audioTrackChanges.append(id) }

    func switchSource(_ source: MediaSource, startAt: Double) async throws {
        switches.append((source, startAt))
        if switchDelay > 0, switchLandsAnyway {
            // Like the real engine once the new stream has taken over: giving the switch up comes too late.
            let delay = switchDelay
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done.resume() }
            }
        } else if switchDelay > 0 {
            try await Task.sleep(nanoseconds: UInt64(switchDelay * 1_000_000_000))
        }
        if let switchError { throw switchError }
    }

    func selectEmbeddedSubtitle(trackId: Int?) { embeddedSubtitle = trackId }
    func setExternalSubtitles(_ cues: [SubtitleCue]?) { externalCues = cues }
    func subtitleText(at time: Double) -> String? { nil }
    func subtitleBitmap(at time: Double) -> SubtitleBitmap? { nil }
    var displayedFrame: CVPixelBuffer?
    private(set) var framesCopied = 0
    func copyDisplayedFrame() -> CVPixelBuffer? { framesCopied += 1; return displayedFrame }
    func stop() { stopped = true; state = .idle }
    var debugSummary: String { "fake state=\(state)" }

    @MainActor func send(_ event: EngineEvent) { onEvent?(event) }
}

final class FakeService: PlaybackService, @unchecked Sendable {
    let lock = NSLock()
    var streamHeaders: [String: String] = ["Authorization": "MediaBrowser Token=\"t\""]
    var serverURL = URL(string: "https://jf.test")!
    var item: BaseItem
    var resolveCalls: [(quality: QualityPreset, start: Double, subtitle: Int?)] = []
    var audioRequests: [Int?] = []
    var nextMethod: PlayMethod = .directPlay
    var resolveError: Error?
    /// The picture subtitle the server burns in when the request names none (its default).
    var serverDefaultBurnIn: Int?
    var srt = "1\n00:00:01,000 --> 00:00:02,000\nServer cue\n"
    private(set) var events: [String] = []
    private var counter = 0

    init(item: BaseItem) { self.item = item }

    func record(_ event: String) { lock.lock(); events.append(event); lock.unlock() }
    var recorded: [String] { lock.lock(); defer { lock.unlock() }; return events }

    func item(id: String) async throws -> BaseItem { item }

    func resolveStream(itemId: String, quality: QualityPreset, capabilities: PlaybackCapabilities, startSeconds: Double,
                       mediaSourceId: String?, subtitleStreamIndex: Int?, audioStreamIndex: Int?) async throws -> ResolvedStream {
        let n = lock.withLock {
            resolveCalls.append((quality, startSeconds, subtitleStreamIndex))
            audioRequests.append(audioStreamIndex)
            counter += 1
            return counter
        }
        if let resolveError { throw resolveError }
        // Like Jellyfin with our profile: a picture subtitle is embedded (drawn by the app) when the
        // file is sent as is, and burnt in when it is transcoded.
        let directPlay = quality.isOriginal && nextMethod == .directPlay
        let burned = directPlay ? nil : (subtitleStreamIndex ?? serverDefaultBurnIn).flatMap { $0 >= 0 ? $0 : nil }
        let method: PlayMethod = burned != nil ? .transcode : (quality.isOriginal ? nextMethod : .transcode)
        return ResolvedStream(url: URL(string: "https://jf.test/stream\(n)")!, playMethod: method,
                              mediaSource: item.mediaSources![0], mediaSourceId: "src",
                              playSessionId: "ps\(n)", timelineOffset: 0, burnedInSubtitle: burned)
    }

    /// The subtitle file's download fails with this, after `subtitleDelay` (which cannot be cancelled: a late
    /// answer really arrives).
    var subtitleError: Error?
    var subtitleDelay: TimeInterval = 0
    func subtitleData(itemId: String, mediaSourceId: String, streamIndex: Int) async throws -> Data {
        record("subtitle:\(streamIndex)")
        if subtitleDelay > 0 {
            let delay = subtitleDelay
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done.resume() }
            }
        }
        if let subtitleError { throw subtitleError }
        return Data(srt.utf8)
    }

    /// The server's extracted copy of a picture track; nil: it hasn't extracted it.
    var sup: Data?
    /// How long the server takes to answer for a picture track (it gives up after a wait when it has no copy).
    var supDelay: TimeInterval = 0
    func pictureSubtitleData(itemId: String, mediaSourceId: String, streamIndex: Int, wait: TimeInterval) async throws -> Data {
        record("sup:\(streamIndex)")
        if supDelay > 0 { try await Task.sleep(nanoseconds: UInt64(supDelay * 1_000_000_000)) }
        guard let sup else { throw URLError(.timedOut) }
        return sup
    }

    func primaryImageURL(for item: BaseItem) -> URL? { nil }

    var downloaded = false
    var isDownloaded: Bool { downloaded }
    func trickplaySheet(itemId: String, mediaSourceId: String, width: Int, index: Int) async throws -> Data {
        record("trickplay:\(mediaSourceId):\(width):\(index)")
        return try trickplaySheetFixture()
    }

    func reportStart(_ report: PlaybackReport) async throws { record("start:\(report.playSessionId ?? "-")") }
    /// Where each progress report said playback was, in whole seconds.
    var progressPositions: [Int] { lock.withLock { positions } }
    private var positions: [Int] = []
    func reportProgress(_ report: PlaybackReport) async throws {
        lock.withLock { positions.append(Int(Ticks.seconds(report.positionTicks))) }
        record("progress:\(report.playSessionId ?? "-"):\(report.isPaused ? "paused" : "playing")")
    }
    /// The subtitle track named in each stop report, which Jellyfin remembers for the title.
    var stoppedSubtitles: [Int?] = []
    func reportStopped(_ report: PlaybackReport) async throws {
        lock.withLock { stoppedSubtitles.append(report.subtitleStreamIndex) }
        record("stopped:\(report.playSessionId ?? "-"):\(Int(Ticks.seconds(report.positionTicks)))")
    }
    func endEncoding(playSessionId: String) async throws { record("endEncoding:\(playSessionId)") }

    /// What follows the item (the next episode), how late the answer is, or the error instead. The wait
    /// cannot be cancelled: a late answer really arrives.
    var nextEpisode: BaseItem?
    var followingDelay: TimeInterval = 0
    var followingError: Error?
    func following(_ item: BaseItem) async throws -> BaseItem? {
        record("following:\(item.id):\(item.seriesId ?? "-")")
        if followingDelay > 0 {
            let delay = followingDelay
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done.resume() }
            }
        }
        if let followingError { throw followingError }
        return nextEpisode
    }

    /// The server's segments for the item (its intro, credits…), how late the answer is, or the error instead.
    /// The wait cannot be cancelled: a late answer really arrives.
    var segmentList: [MediaSegment] = []
    var segmentsDelay: TimeInterval = 0
    var segmentsError: Error?
    func segments(_ item: BaseItem) async throws -> [MediaSegment] {
        record("segments:\(item.id)")
        if segmentsDelay > 0 {
            let delay = segmentsDelay
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done.resume() }
            }
        }
        if let segmentsError { throw segmentsError }
        return segmentList
    }
}

/// PGS shown from 1 to 3 s and from 4 s on (`scripts/make-fixtures.sh`).
let supFixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../Packages/PlayerCore/Tests/PlayerCoreTests/Fixtures/subs.sup").standardizedFileURL

func movie(height: Int = 1080, resumeAt seconds: Double? = nil, defaultSubtitle: Int? = nil, defaultAudio: Int = 1) -> BaseItem {
    let json = """
    {"Id":"m1","Name":"Movie","Type":"Movie","RunTimeTicks":6000000000,
     "Chapters":[{"StartPositionTicks":0,"Name":"Opening"},{"StartPositionTicks":1200000000,"Name":""},
                 {"StartPositionTicks":3000000000,"Name":"Finale"}],
     "UserData":{"PlaybackPositionTicks":\(Int64((seconds ?? 0) * 10_000_000))},
     "MediaSources":[{"Id":"src","DefaultSubtitleStreamIndex":\(defaultSubtitle ?? -1),"DefaultAudioStreamIndex":\(defaultAudio),"MediaStreams":[
       {"Type":"Video","Index":0,"Codec":"hevc","Height":\(height)},
       {"Type":"Audio","Index":1,"Codec":"eac3"},
       {"Type":"Subtitle","Index":2,"Codec":"subrip","Language":"eng","DisplayTitle":"English","IsTextSubtitleStream":true},
       {"Type":"Subtitle","Index":3,"Codec":"PGSSUB","Language":"spa","DisplayTitle":"Spanish","IsTextSubtitleStream":false},
       {"Type":"Subtitle","Index":4,"Codec":"subrip","Language":"fra","DisplayTitle":"French","IsExternal":true,"IsTextSubtitleStream":true},
       {"Type":"Audio","Index":5,"Codec":"aac","Language":"spa","DisplayTitle":"Spanish"}
     ]}]}
    """
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .custom { path in
        let key = path.last!
        struct K: CodingKey { var stringValue: String; var intValue: Int?; init(stringValue: String) { self.stringValue = stringValue }; init?(intValue: Int) { nil } }
        return K(stringValue: key.stringValue.prefix(1).lowercased() + key.stringValue.dropFirst())
    }
    return try! decoder.decode(BaseItem.self, from: Data(json.utf8))
}

@MainActor
func eventually(_ timeout: TimeInterval = 3, _ condition: @escaping () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

/// An 8-bit 4:2:0 frame that is video black except for mid-grey picture rows between the bars.
func letterboxedFrame(width: Int, height: Int, top: Int, bottom: Int) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer)
    let frame = buffer!
    CVPixelBufferLockBaseAddress(frame, [])
    let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
    let luma = CVPixelBufferGetBaseAddressOfPlane(frame, 0)!.assumingMemoryBound(to: UInt8.self)
    for row in 0..<height {
        let value: UInt8 = row >= top && row < height - bottom ? 128 : 16
        for x in 0..<width { luma[row * stride + x] = value }
    }
    CVPixelBufferUnlockBaseAddress(frame, [])
    return frame
}

/// Canned library answers. `onItems` decides what any `/Items` query returns.
final class FakeLibraryService: LibraryService, @unchecked Sendable {
    let lock = NSLock()
    var libraryList: [BaseItem] = []
    var resume: [BaseItem] = []
    var nextUpItems: [BaseItem] = []
    var nextUpBySeries: [String: [BaseItem]] = [:]
    var latestItems: [BaseItem] = []
    var similarItems: [BaseItem] = []
    var genreList: [NameGuidPair] = []
    var seasonList: [BaseItem] = []
    var episodesBySeason: [String: [BaseItem]] = [:]
    var onItems: (ItemQuery) -> [BaseItem] = { _ in [] }
    var errors: Set<String> = []
    /// What a call named in `errors` throws.
    var failure: (String) -> Error = { JellyfinError.network("\($0) failed") }
    /// How long a call takes, by name: "nextUp" (no series), "nextUp:<seriesId>", "seasons",
    /// "episodes:<seasonId>". Zero (the default) answers at once and is not counted below.
    var delay: (String) -> Duration = { _ in .zero }
    /// The most slow calls that were waiting at the same moment.
    private(set) var peakWaiting = 0
    private var waiting = 0

    func resetPeak() { lock.withLock { peakWaiting = 0 } }

    private func wait(_ name: String) async {
        let time = delay(name)
        guard time > .zero else { return }
        lock.withLock { waiting += 1; peakWaiting = max(peakWaiting, waiting) }
        try? await Task.sleep(for: time)
        lock.withLock { waiting -= 1 }
    }
    private(set) var queries: [ItemQuery] = []

    func libraries() async throws -> [BaseItem] { libraryList }
    func resumeItems() async throws -> [BaseItem] { try check("resume"); return resume }
    func nextUp(limit: Int, seriesId: String?) async throws -> [BaseItem] {
        await wait(seriesId.map { "nextUp:\($0)" } ?? "nextUp")
        try check("nextUp")
        if let seriesId { return nextUpBySeries[seriesId] ?? [] }
        return Array(nextUpItems.prefix(limit))
    }
    func latest(limit: Int) async throws -> [BaseItem] { await wait("latest"); try check("latest"); return Array(latestItems.prefix(limit)) }
    func items(_ query: ItemQuery) async throws -> ItemsResult {
        try check("items")
        lock.withLock { queries.append(query) }
        let all = onItems(query)
        let page = Array(all.dropFirst(query.startIndex).prefix(query.limit))
        return ItemsResult(items: page, totalRecordCount: all.count, startIndex: query.startIndex)
    }
    func similar(to itemId: String, limit: Int) async throws -> [BaseItem] { try check("similar"); return similarItems }
    func genres(libraryId: String?) async throws -> [NameGuidPair] { await wait("genres"); try check("genres"); return genreList }
    func seasons(seriesId: String) async throws -> [BaseItem] { await wait("seasons"); try check("seasons"); return seasonList }
    func episodes(seriesId: String, seasonId: String) async throws -> [BaseItem] { await wait("episodes:\(seasonId)"); try check("episodes"); return episodesBySeason[seasonId] ?? [] }
    func item(id: String) async throws -> BaseItem { BaseItem(id: id) }
    func markPlayed(_ itemId: String, played: Bool) async throws -> UserItemData {
        await wait("markPlayed")
        try check("markPlayed")
        return UserItemData(played: played)
    }
    func primaryImageURL(for item: BaseItem, maxHeight: Int) -> URL? { nil }
    func backdropImageURL(for item: BaseItem, maxWidth: Int) -> URL? { nil }

    /// Every call that reached the server, by name, in order.
    private(set) var asked: [String] = []

    private func check(_ name: String) throws {
        lock.withLock { asked.append(name) }
        if errors.contains(name) { throw failure(name) }
    }
}

func item(_ id: String, type: ItemKind = .movie, minutes: Int? = nil, year: Int? = nil, created: String? = nil,
          unplayed: Int? = nil, lastPlayed: String? = nil, position: Double? = nil) -> BaseItem {
    var item = BaseItem(id: id, name: id.capitalized, type: type)
    item.runTimeTicks = minutes.map { Int64($0) * 60 * 10_000_000 }
    item.productionYear = year
    item.dateCreated = created
    if unplayed != nil || lastPlayed != nil || position != nil {
        item.userData = UserItemData(playbackPositionTicks: position.map { Int64($0 * 10_000_000) },
                                     unplayedItemCount: unplayed, lastPlayedDate: lastPlayed)
    }
    return item
}
