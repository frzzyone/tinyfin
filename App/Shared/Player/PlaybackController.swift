import CoreVideo
import Foundation
import JellyfinKit
import Observation
import PlayerCore

/// A subtitle choice in the player menu.
struct SubtitleOption: Identifiable, Equatable {
    /// Jellyfin stream index.
    let id: Int
    let label: String
    let isImage: Bool
    let isExternal: Bool
}

/// An audio track in the player menu.
struct AudioOption: Identifiable, Equatable {
    /// Jellyfin stream index (the container's stream index during Direct Play).
    let id: Int
    let label: String
}

/// A chapter of the item, from the server.
struct ChapterMark: Identifiable, Equatable {
    let id: Int
    let start: Double
    let name: String
}

/// What is currently being delivered.
struct PlaybackSession: Equatable {
    var itemId: String
    var mediaSourceId: String
    var playSessionId: String?
    var playMethod: PlayMethod
    var quality: QualityPreset
    /// Image subtitle track the server burns in, if any.
    var burnInSubtitle: Int?
    var audio: Int?
    var stoppedReported = false
}

enum PlayerStatus: Equatable {
    case idle, loading, buffering, playing, paused, ended
    case failed(String)
}

/// Owns the engine for one playback at a time: start/resume, controls, server reporting,
/// subtitles, and quality switching (prepare-then-splice via the engine).
@MainActor
@Observable
final class PlaybackController {
    // Published state for the UI.
    private(set) var item: BaseItem?
    private(set) var status: PlayerStatus = .idle
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    /// Presentation size of the video, so the window can take its shape.
    private(set) var videoSize: CGSize?
    private(set) var session: PlaybackSession?
    private(set) var qualityOptions: [QualityPreset] = QualityPreset.all
    private(set) var isSwitching = false
    private(set) var switchError: String?
    private(set) var subtitleOptions: [SubtitleOption] = []
    private(set) var selectedSubtitle: Int?
    private(set) var audioOptions: [AudioOption] = []
    /// Empty when the file has fewer than two (a single "chapter" is no help).
    private(set) var chapters: [ChapterMark] = []
    /// The episode after the one playing, once the service has said; nil for a film, a last episode,
    /// and until the answer is in.
    private(set) var upNext: BaseItem?
    /// The skip on offer right now: playback is inside an intro, a recap or the credits. Nil otherwise.
    private(set) var skip: SkipOffer?
    /// Pictures to show while scrubbing; nil when the server has none for this title, or for a download.
    private(set) var previews: TrickplayPreviews?
    private(set) var selectedAudio: Int?
    private(set) var subtitleText: String?
    /// A picture subtitle (PGS, DVD, DVB) the app draws itself during Direct Play.
    private(set) var subtitleBitmap: SubtitleBitmap?
    private(set) var engine: PlaybackEngine?
    /// What the spinner is waiting for ("Getting stream…", "Opening video…").
    private(set) var loadingDetail: String?
    /// Engine internals, shown under the spinner when it has been spinning for a while.
    private(set) var diagnostics: String?
    @ObservationIgnored private var spinnerSince: Date?

    var volume: Float = 1 { didSet { engine?.volume = volume } }
    var isMuted = false { didSet { engine?.isMuted = isMuted } }
    /// Playback speed; back to 1× for each new item.
    var speed: Float = 1 { didSet { engine?.speed = speed; nowPlaying.update() } }
    static let speeds: [Float] = [0.75, 1, 1.25, 1.5, 2]
    /// Black bars encoded into the frames, once two looks at the picture agree; subtitles sit above them.
    private(set) var pictureBars: PictureBars?
    /// How often the displayed frame is examined for bars while playing.
    @ObservationIgnored var barSampleInterval: TimeInterval = 2
    /// Looks in a row that leave the bars unchanged before the app stops looking for the rest of the item.
    @ObservationIgnored var barSettledLooks = 10
    @ObservationIgnored private var barSamples: (count: Int, unchanged: Int, bars: PictureBars)?
    /// When the frame was last looked at, found anything or not: a dark scene finds nothing.
    @ObservationIgnored private var lastBarLook: Date?
    /// True once the bars have held long enough that the frames are no longer examined.
    @ObservationIgnored private(set) var barsSettled = false
    @ObservationIgnored private let letterbox = LetterboxDetector()
    @ObservationIgnored private var barsExplained = false

    /// "720p 4 Mbps · Transcode"
    var qualityLabel: String? {
        guard let session else { return nil }
        if service?.isDownloaded == true { return "Downloaded" }
        return "\(session.quality.label) · \(session.playMethod.label)"
    }

    var isPlaying: Bool { status == .playing || (status == .buffering && wantsToPlay) }

    // Dependencies.
    @ObservationIgnored private let engineFactory: () -> PlaybackEngine
    @ObservationIgnored private let preferences: AppPreferences
    @ObservationIgnored private let capabilities: PlaybackCapabilities
    @ObservationIgnored private var service: PlaybackService?
    @ObservationIgnored var progressInterval: TimeInterval = 10
    @ObservationIgnored var switchTimeout: TimeInterval = 20
    /// Start on the SDH track when there is one in the language picked: the iPhone's rule.
    #if os(iOS)
    @ObservationIgnored var prefersSDH = true
    #else
    @ObservationIgnored var prefersSDH = false
    #endif
    /// The server's pick while its SDH track is shown instead by the app's own rule. Reported in its
    /// place: Jellyfin remembers a title's track, and would start the Mac and the TV on it too.
    @ObservationIgnored private var pickReplacedBySDH: Int?
    @ObservationIgnored private var mediaSource: MediaSourceInfo?
    @ObservationIgnored private var lastKnownPosition: Double = 0
    @ObservationIgnored private var wantsToPlay = false
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var switchTask: Task<Void, Never>?
    /// Where the switch under way is going. Picks made meanwhile start from it, not from the stream
    /// still playing, so a quality and a track picked one after the other both hold.
    @ObservationIgnored private var pendingSwitch: (quality: QualityPreset, burnIn: Int?, audio: Int?, persistQuality: Bool)?
    @ObservationIgnored private var subtitleTask: Task<Void, Never>?
    @ObservationIgnored private var followingTask: Task<Void, Never>?
    @ObservationIgnored private var segments: [MediaSegment] = []
    @ObservationIgnored private var segmentsTask: Task<Void, Never>?
    @ObservationIgnored private var progressTimer: Timer?
    @ObservationIgnored private var uiTimer: Timer?
    @ObservationIgnored private var externalCues: [Int: [SubtitleCue]] = [:]
    /// The last picture subtitle track fetched from the server (`.sup`), kept across restarts of the
    /// same item; the tracks the server had not extracted are burnt in instead.
    @ObservationIgnored private var pictureFile: (index: Int, file: PictureSubtitleFile)?
    @ObservationIgnored private var pictureFileMissing: Set<Int> = []
    @ObservationIgnored private var drawnPictureFile: PictureSubtitleFile?
    /// How long the server may take to start sending a `.sup`: one it already extracted starts at once.
    @ObservationIgnored var pictureFileWait: TimeInterval = 5
    @ObservationIgnored let nowPlaying = NowPlayingPublisher()
    /// Runs once the stream is open, before the clock starts: the Apple TV switches the display
    /// to the video's frame rate and HDR mode here and waits for the TV to resync.
    @ObservationIgnored var beforePlay: (@MainActor (PlaybackEngine) async -> Void)?

    init(engineFactory: @escaping () -> PlaybackEngine, preferences: AppPreferences, capabilities: PlaybackCapabilities) {
        self.engineFactory = engineFactory
        self.preferences = preferences
        self.capabilities = capabilities
    }

    // MARK: Start / stop

    /// Where playback begins: from the server's saved position, from zero, or at a given time.
    enum StartPosition: Equatable {
        case resume, beginning, at(Double)
    }

    func start(item: BaseItem, resume: Bool, service: PlaybackService) {
        stop()
        self.service = service
        self.item = item
        speed = 1
        chapters = []
        previews = nil
        status = .loading
        startUITimer()
        startTask = Task { await begin(item: item, from: resume ? .resume : .beginning, quality: nil) }
    }

    /// Retry after a playback error, from the last known position.
    func retry() {
        guard let item, let service else { return }
        let quality = session?.quality
        let position = lastKnownPosition
        // A switch under way belongs to the stream that failed: whatever it ends with is not the retry's news.
        switchTask?.cancel()
        stopEngine(report: false)
        status = .loading
        self.service = service
        startUITimer()
        startTask = Task { await begin(item: item, from: .at(position), quality: quality) }
    }

    /// What a restart keeps from the stream it replaces (see `restart`).
    private struct Carryover {
        var burnIn: Int?
        var subtitle: Int?
        var audio: Int?
        var paused: Bool
    }

    private func begin(item: BaseItem, from position: StartPosition, quality requested: QualityPreset?,
                       carry: Carryover? = nil) async {
        guard let service else { return }
        // A transcode asked for but not yet playing: the server is encoding it for nobody if this
        // start is abandoned (the player closed while opening) or fails.
        var unadopted: ResolvedStream?
        do {
            // Always ask the server for the item: a card can be minutes old, and its saved
            // position is what Resume means.
            let full = try await service.item(id: item.id)
            try Task.checkCancellation()
            let start: Double
            switch position {
            case .resume: start = full.resumePositionSeconds ?? 0
            case .beginning: start = 0
            case .at(let time): start = time
            }
            chapters = Self.chapters(full)
            findWhatFollows(full)
            findSegments(full)
            let sourceHeight = full.mediaSources?.first?.videoStream?.height
            qualityOptions = service.isDownloaded ? [] : QualitySelection.visibleOptions(sourceHeight: sourceHeight)
            let quality = requested ?? QualitySelection.startingQuality(
                preferredId: preferences.preferredQualityId(server: service.serverURL), sourceHeight: sourceHeight)

            loadingDetail = "Getting stream from the server…"
            PlayerLog.engine("Capabilities: av1=\(capabilities.av1) hevc10=\(capabilities.hevc10Bit) "
                             + "dolbyVision=\(capabilities.dolbyVision)")
            PlayerLog.engine("Controller: requesting stream for \(item.id) at \(quality.label), start \(start)")
            var stream = try await service.resolveStream(itemId: item.id, quality: quality, capabilities: capabilities,
                                                         startSeconds: start,
                                                         mediaSourceId: full.mediaSources?.first?.id,
                                                         subtitleStreamIndex: carry.map { $0.burnIn ?? -1 },
                                                         audioStreamIndex: carry?.audio)
            let serverBurnIn = stream.burnedInSubtitle
            // The track selected once playing: the carried one, or the server's default for the user.
            let starting = carry == nil ? startingSubtitle(stream) : nil
            let firstSubtitle = carry != nil ? carry?.subtitle : starting?.shown
            if carry == nil { pickReplacedBySDH = starting?.pick == starting?.shown ? nil : starting?.pick }
            if carry == nil, let burnt = serverBurnIn, burnt != firstSubtitle || !pictureFileMissing.contains(burnt) {
                // The server's default picture subtitle would be burnt in. Ask again without it (no
                // transcode has started yet) and draw it from the server's extracted copy.
                stream = try await service.resolveStream(itemId: item.id, quality: quality, capabilities: capabilities,
                                                         startSeconds: start, mediaSourceId: full.mediaSources?.first?.id,
                                                         subtitleStreamIndex: -1, audioStreamIndex: nil)
            }
            unadopted = stream
            try Task.checkCancellation()
            mediaSource = stream.mediaSource
            if previews?.info != full.trickplay(for: stream.mediaSourceId) {
                previews = Self.previews(for: full, mediaSourceId: stream.mediaSourceId, service: service)
                PlayerLog.engine(previews.map { "Scrub previews: \($0.info.width) px, \($0.info.thumbnailCount) pictures every \($0.info.interval) ms" }
                                 ?? "Scrub previews: none (no trickplay on the server)")
            }
            subtitleOptions = Self.subtitleOptions(stream.mediaSource)
            audioOptions = Self.audioOptions(stream.mediaSource)
            // The server's pick for the user's language, which the file's own default may not be.
            let audio = carry?.audio ?? stream.mediaSource.defaultAudioStreamIndex ?? audioOptions.first?.id
            selectedAudio = audio

            PlayerLog.engine("Controller: \(stream.playMethod.label) \(stream.url.path)?\(Self.redactedQuery(stream.url))")
            loadingDetail = "Opening video (\(stream.playMethod.label))…"
            let engine = engineFactory()
            engine.volume = volume
            engine.isMuted = isMuted
            engine.speed = speed
            engine.onEvent = { [weak self] event in self?.handle(event) }
            self.engine = engine
            try await engine.prepare(source: MediaSource(url: stream.url, headers: service.streamHeaders,
                                                         timelineOffset: stream.timelineOffset,
                                                         audioTrack: stream.playMethod == .directPlay ? audio : nil,
                                                         // Told now, so a Direct Play stream decodes it from the start.
                                                         pictureSubtitle: embeddedPicture(firstSubtitle, stream.playMethod)),
                                     startAt: start)
            try Task.checkCancellation()
            loadingDetail = nil
            duration = engine.duration ?? Ticks.seconds(full.runTimeTicks ?? 0)
            videoSize = engine.videoSize.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
            session = PlaybackSession(itemId: item.id, mediaSourceId: stream.mediaSourceId,
                                      playSessionId: stream.playSessionId, playMethod: stream.playMethod,
                                      quality: quality, burnInSubtitle: stream.burnedInSubtitle, audio: audio)
            unadopted = nil   // the session reports its stop and ends its encoding from here
            lastKnownPosition = start
            currentTime = start
            await beforePlay?(engine)
            try Task.checkCancellation()
            // Not behind a locked screen: the app left the screen while this was opening, so it opens paused,
            // like anything that was playing then.
            if carry?.paused != true, !pausedForBackground {
                wantsToPlay = true
                engine.play()
            }
            send(.start)
            startTimers()
            nowPlaying.begin(controller: self, item: full, artworkURL: service.primaryImageURL(for: full))

            PlayerLog.engine("Controller: server's default subtitle \(stream.mediaSource.defaultSubtitleStreamIndex.map(String.init) ?? "none"), burnt in \(stream.burnedInSubtitle.map(String.init) ?? "none")")
            // The carried track, or the server's default for the user's preferences. A picture track it
            // burns in is already in the stream, so selecting it starts no second stream.
            if let firstSubtitle { showSubtitle(firstSubtitle) }
        } catch is CancellationError {
            Self.endEncoding(unadopted, service)
        } catch {
            Self.endEncoding(unadopted, service)
            PlayerLog.engine("Controller: playback failed to start: \(error)")
            loadingDetail = nil
            status = .failed(describe(error))
            engine?.stop()
        }
    }

    /// Asks once per title what follows it: a retry or a quality switch (which run `begin` again) keep the answer.
    private func findWhatFollows(_ item: BaseItem) {
        guard followingTask == nil, let service else { return }
        followingTask = Task { [weak self] in
            let next = try? await service.following(item)
            // Another title started meanwhile: its answer is not this one.
            guard !Task.isCancelled else { return }
            self?.upNext = next
        }
    }

    /// Asks once per title where its intro, recap and credits are; a retry or a quality switch keep the
    /// answer, and a failed call (a server before 10.10) means none.
    private func findSegments(_ item: BaseItem) {
        guard segmentsTask == nil, let service else { return }
        segmentsTask = Task { [weak self] in
            let found = try? await service.segments(item)
            // Another title started meanwhile: its answer is not this one.
            guard !Task.isCancelled else { return }
            self?.segments = found ?? []
        }
    }

    /// The server's pick for the user's preferences (the picture track it burns in, or its default),
    /// and the track to show: that one, or the SDH one beside it on the iPhone.
    private func startingSubtitle(_ stream: ResolvedStream) -> (pick: Int, shown: Int)? {
        let source = stream.mediaSource
        let burnt = stream.burnedInSubtitle.flatMap { index in source.subtitleStreams.first { $0.index == index } }
        guard let pick = burnt ?? SubtitleSelection.defaultTrack(for: source) else { return nil }
        return (pick.index, (prefersSDH ? SubtitleSelection.preferringSDH(pick, in: source) : pick).index)
    }

    /// Stops playback (window closed or a new item started): reports the stop and ends any
    /// server transcode for the session.
    func stop() {
        startTask?.cancel()
        switchTask?.cancel()
        subtitleTask?.cancel()
        // A title started after this one is not held back by this one's time away.
        backgroundTask?.cancel()
        backgroundTask = nil
        pausedForBackground = false
        followingTask?.cancel()
        followingTask = nil
        segmentsTask?.cancel()
        segmentsTask = nil
        stopEngine(report: true)
        item = nil
        previews = nil
        upNext = nil
        segments = []
        skip = nil
        pictureFile = nil
        pictureFileMissing = []
        status = .idle
        nowPlaying.end()
    }

    private func stopEngine(report shouldReport: Bool) {
        if shouldReport { reportStopOnce() }
        progressTimer?.invalidate()
        uiTimer?.invalidate()
        progressTimer = nil
        uiTimer = nil
        engine?.onEvent = nil
        engine?.stop()
        engine = nil
        session = nil
        wantsToPlay = false
        isSwitching = false
        pendingSwitch = nil
        switchError = nil
        subtitleText = nil
        subtitleBitmap = nil
        drawnPictureFile = nil
        selectedSubtitle = nil
        selectedAudio = nil
        externalCues = [:]
        loadingDetail = nil
        diagnostics = nil
        spinnerSince = nil
        videoSize = nil
        pictureBars = nil
        barSamples = nil
        lastBarLook = nil
        barsSettled = false
        barsExplained = false
    }

    /// Stops and waits for the server to hear about it. Detached tasks do not survive process
    /// exit, so quitting mid-playback would otherwise leave the server transcoding.
    func stopForTermination(timeout: TimeInterval = 3) {
        guard let service, var session, !session.stoppedReported else {
            stop()
            return
        }
        let stopped = report(for: session, position: position)
        let encoding = session.playMethod == .directPlay ? nil : session.playSessionId
        session.stoppedReported = true
        self.session = session
        let done = DispatchSemaphore(value: 0)
        PlayerLog.engine("Quitting: telling the server to stop\(encoding != nil ? " and end transcoding" : "")")
        Task.detached {
            try? await service.reportStopped(stopped)
            if let encoding { try? await service.endEncoding(playSessionId: encoding) }
            done.signal()
        }
        let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
        if timedOut { PlayerLog.engine("Quitting: server cleanup timed out") }
        stop()
    }

    /// The engine is moving again after the end (Play Again, or a seek back from the end screen). To the server
    /// that is a new viewing: its start is reported, and its stop will be when it ends or the player closes.
    /// Without this the stop reported at the end was the last word, and the server kept the title as playing
    /// and a transcode running.
    private func reviveSessionAfterStop() {
        guard var session, session.stoppedReported else { return }
        session.stoppedReported = false
        self.session = session
        send(.start)
    }

    private func reportStopOnce() {
        guard var session, !session.stoppedReported else { return }
        session.stoppedReported = true
        self.session = session
        let stop = report(for: session, position: position)
        let encoding = session.playMethod == .directPlay ? nil : session.playSessionId
        guard let service else { return }
        Task.detached {
            try? await service.reportStopped(stop)
            if let encoding { try? await service.endEncoding(playSessionId: encoding) }
        }
    }

    // MARK: Controls

    var position: Double { engine?.currentTime ?? currentTime }

    func togglePlayPause() { isPlaying ? pause() : play() }

    func play() {
        guard let engine else { return }
        let wasEnded = status == .ended
        if wasEnded { Task { await seek(to: 0) } }
        wantsToPlay = true
        engine.play()
        // No "Unpause" at the end: the stop was just reported and the position is still the end;
        // the new viewing's start follows once the engine moves again after the seek.
        if !wasEnded { send(.progress, eventName: "Unpause") }
    }

    func pause() {
        guard let engine else { return }
        wantsToPlay = false
        engine.pause()
        send(.progress, eventName: "Pause")
    }

    func seek(to time: Double) async {
        guard let engine else { return }
        let target = min(max(0, time), duration > 0 ? duration : time)
        currentTime = target
        await engine.seek(to: target)
        if wantsToPlay { engine.play() }
        lastKnownPosition = target
        send(.progress, eventName: "TimeUpdate")
    }

    func skip(by seconds: Double) {
        Task { await seek(to: position + seconds) }
    }

    /// The skip button: on to the end of the intro, recap or credits playing now.
    func skipSegment() {
        guard let skip else { return }
        Task { await seek(to: skip.target) }
    }

    /// The Mac's digit keys: 0 is the start, 9 is nine tenths through.
    func jump(toTenth tenth: Int) {
        guard duration > 0 else { return }
        Task { await seek(to: duration * Double(min(max(tenth, 0), 9)) / 10) }
    }

    /// Where the stream is going: the switch under way, or else what plays.
    private var heading: (quality: QualityPreset, burnIn: Int?, audio: Int?)? {
        if let pending = pendingSwitch { return (pending.quality, pending.burnIn, pending.audio) }
        return session.map { ($0.quality, $0.burnInSubtitle, $0.audio) }
    }

    // MARK: Quality

    func selectQuality(_ quality: QualityPreset) {
        guard let heading, quality != heading.quality else { return }
        performSwitch(quality: quality, burnIn: burnInRequest, audio: selectedAudio, persistQuality: true)
    }

    /// Another audio track: in place during Direct Play (a short pause, like a seek), otherwise a
    /// new stream from the server, switched seamlessly like a quality change.
    func selectAudio(_ index: Int) {
        guard let session, let heading, index != heading.audio else { return }
        selectedAudio = index   // checked in the menu at once; a failed switch puts it back
        if session.playMethod == .directPlay, pendingSwitch == nil, let engine {
            // Every track is in the file being read: switch in place rather than download it twice.
            self.session?.audio = index
            Task { await engine.selectAudioTrack(index) }
            return
        }
        performSwitch(quality: heading.quality, burnIn: burnInRequest, audio: index, persistQuality: false)
    }

    static func previews(for item: BaseItem, mediaSourceId: String, service: PlaybackService) -> TrickplayPreviews? {
        guard let info = item.trickplay(for: mediaSourceId) else { return nil }
        let itemId = item.id
        return TrickplayPreviews(info: info) { index in
            try await service.trickplaySheet(itemId: itemId, mediaSourceId: mediaSourceId, width: info.width, index: index)
        }
    }

    static func chapters(_ item: BaseItem) -> [ChapterMark] {
        let marks = (item.chapters ?? []).enumerated().map { index, chapter in
            ChapterMark(id: index, start: chapter.startSeconds,
                        name: chapter.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Chapter \(index + 1)")
        }
        return marks.count > 1 ? marks : []
    }

    /// The chapter the position is in.
    var currentChapter: ChapterMark? { chapters.last { $0.start <= position + 0.5 } }

    func jump(to chapter: ChapterMark) {
        Task { await seek(to: chapter.start) }
    }

    /// The next chapter, or back: to the start of this one, or to the one before within its
    /// first 3 seconds (the Mac's Page Up and Page Down).
    func jumpChapter(forward: Bool) {
        if let chapter = Self.chapter(from: position, in: chapters, forward: forward) { jump(to: chapter) }
    }

    static func chapter(from position: Double, in chapters: [ChapterMark], forward: Bool) -> ChapterMark? {
        forward ? chapters.first { $0.start > position + 0.5 } : chapters.last { $0.start < position - 3 }
    }

    static func audioOptions(_ source: MediaSourceInfo) -> [AudioOption] {
        source.audioStreams.map { AudioOption(id: $0.index, label: $0.displayTitle ?? $0.title ?? $0.language ?? "Track \($0.index)") }
    }

    /// `index` when a stream played as `method` carries it as an embedded picture track, which
    /// the engine then decodes from the stream's first packet.
    private func embeddedPicture(_ index: Int?, _ method: PlayMethod) -> Int? {
        guard method == .directPlay, let index,
              let stream = mediaSource?.subtitleStreams.first(where: { $0.index == index }),
              stream.isImageSubtitle, stream.isExternal != true else { return nil }
        return index
    }

    /// The picture subtitle new streams ask the server to burn in: the selected one, when the server
    /// had no extracted copy for the app to draw.
    private var burnInRequest: Int? {
        selectedSubtitle.flatMap { pictureFileMissing.contains($0) ? $0 : nil }
    }

    private func performSwitch(quality: QualityPreset, burnIn: Int?, audio: Int?, persistQuality: Bool) {
        guard let session, let service, let engine, let item else { return }
        // Already where the switch under way is going.
        if let pending = pendingSwitch, quality == pending.quality, burnIn == pending.burnIn, audio == pending.audio { return }
        if quality == session.quality && burnIn == session.burnInSubtitle && audio == session.audio {
            // Back to what plays while a switch away from it is under way: the switch is given up.
            if pendingSwitch != nil {
                switchTask?.cancel()
                pendingSwitch = nil
                isSwitching = false
            }
            return
        }
        // A quality the user picked stays their choice when a later pick (a track) replaces its switch.
        let persist = persistQuality || (pendingSwitch?.persistQuality == true && pendingSwitch?.quality == quality)
        switchTask?.cancel()
        isSwitching = true
        switchError = nil
        pendingSwitch = (quality, burnIn, audio, persist)
        let timeout = switchTimeout
        switchTask = Task { [weak self] in
            guard let self else { return }
            // A stream asked for but never adopted: the server is transcoding it for nobody.
            var unused: String?
            do {
                let start = self.position + 2
                let stream = try await service.resolveStream(itemId: item.id, quality: quality,
                                                             capabilities: self.capabilities, startSeconds: start,
                                                             mediaSourceId: session.mediaSourceId,
                                                             subtitleStreamIndex: burnIn ?? -1,
                                                             audioStreamIndex: audio)
                if stream.playMethod != .directPlay { unused = stream.playSessionId }
                try Task.checkCancellation()
                let source = MediaSource(url: stream.url, headers: service.streamHeaders,
                                         timelineOffset: stream.timelineOffset,
                                         audioTrack: stream.playMethod == .directPlay ? audio : nil,
                                         pictureSubtitle: self.embeddedPicture(self.selectedSubtitle, stream.playMethod))
                // The engine can finish in the moment the switch is given up or replaced. The new stream
                // then plays, so it is the session all the same (the next switch retires it).
                let landed = Landed()
                do {
                    try await withTimeout(timeout) {
                        try await engine.switchSource(source, startAt: start)
                        landed.value = true
                    }
                } catch is CancellationError where landed.value {
                }
                // Given up or replaced meanwhile: the spinner and the preference are not this switch's.
                let current = !Task.isCancelled
                // Stopped or replaced in that moment: nobody adopts the stream, and the `return` this was
                // skipped the line at the end that tells the server to stop encoding it.
                guard self.engine === engine, var old = self.session else { throw CancellationError() }
                unused = nil

                // Retire the old session on the server, start the new one.
                let stopOld = self.report(for: old, position: self.position)
                let oldEncoding = old.playMethod == .directPlay ? nil : old.playSessionId
                old.stoppedReported = true
                let newSession = PlaybackSession(itemId: item.id, mediaSourceId: stream.mediaSourceId,
                                                 playSessionId: stream.playSessionId, playMethod: stream.playMethod,
                                                 quality: quality, burnInSubtitle: stream.burnedInSubtitle, audio: audio)
                self.session = newSession
                self.mediaSource = stream.mediaSource
                let startNew = self.report(for: newSession, position: self.position)
                Task.detached {
                    try? await service.reportStopped(stopOld)
                    if let oldEncoding { try? await service.endEncoding(playSessionId: oldEncoding) }
                    try? await service.reportStart(startNew)
                }
                if persist && current { self.preferences.setPreferredQualityId(quality.id, server: service.serverURL) }
                if current {
                    self.pendingSwitch = nil
                    self.isSwitching = false
                }
                self.applySubtitleSource()
            } catch where error is CancellationError || Task.isCancelled {
                // Given up, or a newer switch or a restart replaced this one and owns the spinner. Whatever
                // the engine failed with after that is not news.
            } catch where Self.isTimeout(error) && self.engine === engine {
                // The new stream couldn't catch up with the playing one (a busy server). Switch the
                // way a seek works instead: a short wait, and the server only encodes one stream.
                PlayerLog.engine("Controller: \(quality.label) didn't catch up in time; restarting at it from here")
                self.restart(quality: quality, burnIn: burnIn, audio: audio, persistQuality: persist)
            } catch {
                self.pendingSwitch = nil
                self.isSwitching = false
                self.selectedAudio = session.audio
                self.switchError = audio != session.audio ? "Couldn't switch the audio track."
                    : "Couldn't switch quality. Playing at \(session.quality.label)."
            }
            if let unused { Task.detached { try? await service.endEncoding(playSessionId: unused) } }
        }
    }

    func dismissSwitchError() { switchError = nil }

    private static func endEncoding(_ stream: ResolvedStream?, _ service: PlaybackService) {
        guard let stream, stream.playMethod != .directPlay, let id = stream.playSessionId else { return }
        Task.detached { try? await service.endEncoding(playSessionId: id) }
    }

    static func isTimeout(_ error: Error) -> Bool {
        error is TimeoutError || (error as? EngineError)?.isTimeout == true
    }

    /// Stops the playing stream and starts `quality` from the same position, keeping the
    /// subtitle and paused state: the fallback when a seamless switch can't be made.
    private func restart(quality: QualityPreset, burnIn: Int?, audio: Int?, persistQuality: Bool) {
        guard let item, let service else { return }
        let carry = Carryover(burnIn: burnIn, subtitle: selectedSubtitle, audio: audio, paused: !wantsToPlay)
        let position = self.position
        if persistQuality { preferences.setPreferredQualityId(quality.id, server: service.serverURL) }
        switchTask?.cancel()   // the switch under way was for the stream that stops here
        stopEngine(report: true)
        status = .loading
        startUITimer()
        startTask = Task { await begin(item: item, from: .at(position), quality: quality, carry: carry) }
    }

    // MARK: Background (iPhone and Apple TV)

    /// How long the iPhone waits, once the app leaves the screen, for Picture in Picture to take over.
    @ObservationIgnored var backgroundGrace: TimeInterval = 1
    @ObservationIgnored private var backgroundTask: Task<Void, Never>?
    @ObservationIgnored private var pausedForBackground = false

    /// The app left the screen. Unless Picture in Picture takes over, the display layer stops
    /// drawing (and the Apple TV suspends the app while the clock runs on), so pause. With
    /// `pictureInPicture`, wait `backgroundGrace` for it to start before deciding.
    func enteredBackground(pictureInPicture: (@MainActor () -> Bool)? = nil) {
        backgroundTask?.cancel()
        guard let pictureInPicture else { pauseForBackground(); return }
        let grace = backgroundGrace
        backgroundTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(grace * 1_000_000_000))
            guard let self, !Task.isCancelled, !pictureInPicture() else { return }
            self.pauseForBackground()
        }
    }

    private func pauseForBackground() {
        // Also while a title is still opening (no engine yet, or not playing yet): `begin` then opens it paused.
        pausedForBackground = true
        if engine != nil, wantsToPlay { pause() }
    }

    /// Back on screen: the layer dropped its picture while away, so draw the current frame again.
    func returnedToForeground() {
        backgroundTask?.cancel()
        guard pausedForBackground else { return }
        pausedForBackground = false
        // Only an open title has a frame to redraw. One still opening (no session yet) starts as usual; after
        // the end or a failure the stop has been reported, and a seek's progress report would undo that.
        guard engine != nil, session != nil, status != .ended else { return }
        if case .failed = status { return }
        let at = position
        Task { await seek(to: at) }
    }

    // MARK: Subtitles

    static func subtitleOptions(_ source: MediaSourceInfo) -> [SubtitleOption] {
        source.subtitleStreams.map { stream in
            var parts = [stream.displayTitle ?? stream.title ?? stream.language ?? "Track \(stream.index)"]
            if stream.isForced == true && !(parts[0].localizedCaseInsensitiveContains("forced")) { parts.append("Forced") }
            if stream.isExternal == true { parts.append("External") }
            return SubtitleOption(id: stream.index, label: parts.joined(separator: " · "),
                                  isImage: stream.isImageSubtitle, isExternal: stream.isExternal == true)
        }
    }

    /// nil turns subtitles off.
    /// The Mac's S key: each text subtitle in turn, then Off. Image tracks are left out, since each
    /// would make the server start a new transcode to burn it in.
    func cycleSubtitle() {
        let text = subtitleOptions.filter { !$0.isImage }.map(\.id)
        guard !text.isEmpty else { return }
        if let current = selectedSubtitle, let index = text.firstIndex(of: current) {
            selectSubtitle(index + 1 < text.count ? text[index + 1] : nil)
        } else {
            selectSubtitle(text[0])
        }
    }

    func selectSubtitle(_ index: Int?) {
        pickReplacedBySDH = nil   // the user's own choice, which the server hears about
        showSubtitle(index)
    }

    private func showSubtitle(_ index: Int?) {
        guard let session, let heading else { return }
        selectedSubtitle = index
        let fromFile = session.playMethod == .directPlay && subtitleOptions.first { $0.id == index }?.isExternal == false
        if let index, pictureFileMissing.contains(index), !fromFile {
            // A picture track the app can't draw: the server burns it in (a stream switch at the same quality).
            engine?.selectEmbeddedSubtitle(trackId: nil)
            engine?.setExternalSubtitles(nil)
            drawnPictureFile = nil
            performSwitch(quality: heading.quality, burnIn: index, audio: selectedAudio, persistQuality: false)
            return
        }
        if heading.burnIn != nil {
            // Leaving burn-in (also one still on its way): back to the delivery the quality allows, then show the new track.
            performSwitch(quality: heading.quality, burnIn: nil, audio: selectedAudio, persistQuality: false)
        }
        applySubtitleSource()
    }

    /// Text cues come from the running demuxer during Direct Play (instant), otherwise from the
    /// server as SRT (transcoded HLS streams don't carry text subtitles). Picture tracks likewise,
    /// from the server as the `.sup` it extracted.
    private func applySubtitleSource() {
        guard let engine, let session else { return }
        subtitleTask?.cancel()
        drawnPictureFile = nil
        guard let index = selectedSubtitle, let option = subtitleOptions.first(where: { $0.id == index }) else {
            engine.selectEmbeddedSubtitle(trackId: nil)
            engine.setExternalSubtitles(nil)
            return
        }
        if option.isImage {
            engine.setExternalSubtitles(nil)
            let embedded = session.playMethod == .directPlay && !option.isExternal
            engine.selectEmbeddedSubtitle(trackId: embedded ? index : nil)
            if embedded || session.burnInSubtitle == index {
                PlayerLog.engine("Controller: subtitle \(index) (\(option.label)) \(embedded ? "drawn by the app" : "burnt in by the server")")
            } else if let pictureFile, pictureFile.index == index {
                drawnPictureFile = pictureFile.file
            } else {
                loadPictureFile(index)
            }
            return
        }
        if session.playMethod == .directPlay && !option.isExternal {
            engine.setExternalSubtitles(nil)
            engine.selectEmbeddedSubtitle(trackId: index)
            return
        }
        engine.selectEmbeddedSubtitle(trackId: nil)
        if let cues = externalCues[index] {
            engine.setExternalSubtitles(cues)
            return
        }
        guard let service else { return }
        let itemId = session.itemId, mediaSourceId = session.mediaSourceId
        switchError = nil   // an earlier try's message goes with this one
        subtitleTask = Task { [weak self] in
            do {
                let data = try await service.subtitleData(itemId: itemId, mediaSourceId: mediaSourceId, streamIndex: index)
                let cues = try ExternalSubtitles.parse(data)
                guard let self, !Task.isCancelled, self.selectedSubtitle == index else { return }
                self.externalCues[index] = cues
                self.engine?.setExternalSubtitles(cues)
            } catch {
                // Said, not swallowed: the menu shows the track as picked while nothing is drawn. The pick
                // stays, so picking it again, or the next stream, asks again. Not when the user has moved on.
                guard let self, !Task.isCancelled, self.selectedSubtitle == index else { return }
                PlayerLog.engine("Controller: subtitle \(index) could not be loaded: \(error)")
                self.switchError = "Couldn't load the subtitles."
            }
        }
    }

    /// Fetches picture track `index` as the server extracted it, and draws it; burns it in instead
    /// when the server doesn't start sending it in time (it extracts it first, for minutes).
    private func loadPictureFile(_ index: Int) {
        guard let service, let session else { return }
        let itemId = session.itemId, mediaSourceId = session.mediaSourceId, wait = pictureFileWait
        subtitleTask = Task { [weak self] in
            let started = Date()
            do {
                let data = try await service.pictureSubtitleData(itemId: itemId, mediaSourceId: mediaSourceId,
                                                                 streamIndex: index, wait: wait)
                // Demuxing tens of MB of PGS takes a while: not on the main actor this Task inherits.
                let file = try await Task.detached { try PictureSubtitleFile(data: data) }.value
                guard let self, !Task.isCancelled else { return }
                PlayerLog.engine(String(format: "Controller: subtitle %d drawn by the app from the server's copy (%.1f MB in %.1f s)",
                                        index, Double(data.count) / 1_000_000, Date().timeIntervalSince(started)))
                self.pictureFile = (index, file)
                if self.selectedSubtitle == index { self.drawnPictureFile = file }
            } catch {
                guard let self, !Task.isCancelled else { return }
                // A download has no server to burn it in: the track just isn't drawn.
                if service.isDownloaded { return }
                PlayerLog.engine("Controller: subtitle \(index) has no extracted copy on the server (\(error.localizedDescription)); burning it in")
                self.pictureFileMissing.insert(index)
                // A restart, not a seamless switch: a stream that burns subtitles in rarely catches
                // up with the playing one (about 35 s on a 4K remux, against 15 s this way).
                if self.selectedSubtitle == index, let session = self.session {
                    // A quality picked meanwhile, its switch still under way, is where the restart goes.
                    let pending = self.pendingSwitch
                    self.restart(quality: pending?.quality ?? session.quality, burnIn: index, audio: self.selectedAudio,
                                 persistQuality: pending?.persistQuality ?? false)
                }
            }
        }
    }

    // MARK: Engine events and timers

    private func handle(_ event: EngineEvent) {
        switch event {
        case .state(let state):
            // The engine moved on its own after the end (Play Again, or a seek back from there):
            // a new viewing for the server, before the status changes.
            // Only from the end screen: a failed stream has reported its stop too, and pausing it (the app
            // leaving the screen does) told the server a new viewing had started.
            if status == .ended, state == .buffering || state == .playing || state == .paused {
                reviveSessionAfterStop()
            }
            switch state {
            case .idle: break
            case .loading: status = .loading
            case .buffering: status = .buffering
            case .playing: status = .playing
            case .paused: status = .paused
            case .ended:
                status = .ended
                wantsToPlay = false
                lastKnownPosition = duration
                currentTime = duration
                // The end screen is up: there is nothing to skip.
                if skip != nil { skip = nil }
                reportStopOnce()
            case .failed(let message):
                status = .failed(message)
                lastKnownPosition = max(lastKnownPosition, engine?.currentTime ?? 0)
                reportStopOnce()
            }
            nowPlaying.update()
        case .jumped(let time):
            currentTime = time
            nowPlaying.update()
        case .switched:
            break
        }
    }

    private func startTimers() {
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: progressInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.session != nil, self.status != .ended else { return }
                if case .failed = self.status { return }
                self.send(.progress, eventName: "TimeUpdate")
            }
        }
        startUITimer()
    }

    /// Drives the time display, subtitles and the spinner diagnostics; runs from the moment
    /// playback is requested so the overlay can explain a slow start.
    private func startUITimer() {
        guard uiTimer == nil else { return }
        uiTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Every assignment is guarded: Swift before 6.2 (Xcode 16, on CI) notifies observers of an
    /// unchanged value too, which redrew a paused player ten times a second.
    private func refresh() {
        let spinning = status == .loading || status == .buffering
        if spinning {
            let since = spinnerSince ?? Date()
            spinnerSince = since
            if Date().timeIntervalSince(since) > 5 {
                let detail = engine?.debugSummary ?? loadingDetail
                if diagnostics != detail { diagnostics = detail }
            }
        } else {
            spinnerSince = nil
            if diagnostics != nil { diagnostics = nil }
        }
        guard let engine else { return }
        if status == .playing || status == .buffering || status == .paused {
            let time = engine.currentTime
            if currentTime != time { currentTime = time }
            if currentTime > 0 { lastKnownPosition = currentTime }
        }
        if let d = engine.duration, d > 0, duration != d { duration = d }
        // The skip on offer at this position; the usual case (no segments known) does no work.
        let offer: SkipOffer?
        if segments.isEmpty || !(status == .playing || status == .paused || status == .buffering) {
            offer = nil
        } else {
            offer = SkipRules.offer(at: currentTime, in: SkipRules.offers(segments, duration: duration))
        }
        if skip != offer { skip = offer }
        // Transcoded streams learn their picture size from the first keyframe, after open.
        if videoSize == nil, let size = engine.videoSize, size.width > 0, size.height > 0 { videoSize = size }
        let text = engine.subtitleText(at: currentTime)
        if subtitleText != text { subtitleText = text }
        let bitmap = drawnPictureFile?.bitmap(at: currentTime) ?? engine.subtitleBitmap(at: currentTime)
        if bitmap?.start != subtitleBitmap?.start || bitmap?.end != subtitleBitmap?.end { subtitleBitmap = bitmap }
        // Burned-in subtitles are the server's pixels; there is nothing of ours to place.
        if status == .playing, session?.burnInSubtitle == nil { sampleBars(engine) }
    }

    /// Looks at the displayed frame now and then for letterbox bars baked into the picture. Each
    /// look can only narrow the bars (a dark scene shows bigger ones, never smaller), the result
    /// is used once two looks agree so a single fade cannot move the subtitles, and once the bars
    /// have held for `barSettledLooks` looks in a row the frames are left alone.
    private func sampleBars(_ engine: PlaybackEngine) {
        let now = Date()
        guard !barsSettled else { return }
        if let lastBarLook, now.timeIntervalSince(lastBarLook) < barSampleInterval { return }
        lastBarLook = now
        guard let frame = engine.copyDisplayedFrame() else {
            if !barsExplained { PlayerLog.engine("Picture bars: the renderer has no displayed frame to look at") }
            barsExplained = true
            return
        }
        guard let seen = letterbox.bars(in: frame) else {
            if !barsExplained {
                let format = fourCC(CVPixelBufferGetPixelFormatType(frame))
                PlayerLog.engine("Picture bars: \(LetterboxDetector.canRead(frame) ? "nothing found in" : "could not copy") a "
                                 + "\(CVPixelBufferGetWidth(frame))×\(CVPixelBufferGetHeight(frame)) \(format) frame")
            }
            barsExplained = true
            return
        }
        let bars = barSamples.map { $0.bars.narrowed(by: seen) } ?? seen
        let count = (barSamples?.count ?? 0) + 1
        let unchanged = bars == barSamples?.bars ? (barSamples?.unchanged ?? 0) + 1 : 0
        barSamples = (count, unchanged, bars)
        if unchanged >= barSettledLooks {
            barsSettled = true
            PlayerLog.engine(String(format: "Picture bars settled at %.1f%% top, %.1f%% bottom after %d looks", bars.top * 100, bars.bottom * 100, count))
        }
        guard count >= 2, pictureBars != bars else { return }
        pictureBars = bars
        PlayerLog.engine(String(format: "Picture bars: %.1f%% top, %.1f%% bottom", bars.top * 100, bars.bottom * 100))
    }

    private func fourCC(_ type: OSType) -> String {
        String((0..<4).map { Character(UnicodeScalar(UInt8(truncatingIfNeeded: type >> (8 * (3 - $0))))) })
    }

    /// The query string with the access token blanked, for the log.
    static func redactedQuery(_ url: URL) -> String {
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { item in
            let secret = ["apikey", "api_key"].contains(item.name.lowercased())
            return "\(item.name)=\(secret ? "…" : item.value ?? "")"
        }.joined(separator: "&")
    }

    // MARK: Reporting

    private func report(eventName: String?) -> PlaybackReport {
        guard let session else {
            return PlaybackReport(itemId: item?.id ?? "", mediaSourceId: "", playSessionId: nil, positionSeconds: 0,
                                  isPaused: true, playMethod: .directPlay)
        }
        var report = self.report(for: session, position: position)
        report.eventName = eventName
        return report
    }

    private func report(for session: PlaybackSession, position: Double) -> PlaybackReport {
        PlaybackReport(itemId: session.itemId, mediaSourceId: session.mediaSourceId, playSessionId: session.playSessionId,
                       positionSeconds: position, isPaused: !wantsToPlay, playMethod: session.playMethod,
                       subtitleStreamIndex: pickReplacedBySDH ?? selectedSubtitle)
    }

    enum ReportKind { case start, progress }

    /// Fire-and-forget server reporting: failures never interrupt playback.
    private func send(_ kind: ReportKind, eventName: String? = nil) {
        guard let service, session != nil else { return }
        let payload = report(eventName: eventName)
        Task.detached {
            switch kind {
            case .start: try? await service.reportStart(payload)
            case .progress: try? await service.reportProgress(payload)
            }
        }
    }
}

struct TimeoutError: Error {}

/// Runs `operation`, throwing `TimeoutError` if it takes longer than `seconds`.
func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw TimeoutError()
        }
        let result = try await group.next()!
        group.cancelAll()
        return result
    }
}

/// Whether the engine finished a switch, set from the task that waits for it.
private final class Landed: @unchecked Sendable {
    var value = false
}
