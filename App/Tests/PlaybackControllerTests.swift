import JellyfinKit
import MediaPlayer
import PlayerCore
import XCTest
@testable import TinyJellyfin

@MainActor
final class PlaybackControllerTests: XCTestCase {
    var engines: [FakeEngine] = []
    var prefs: AppPreferences!

    override func setUp() async throws {
        engines = []
        prefs = AppPreferences(defaults: UserDefaults(suiteName: "pc-\(UUID().uuidString)")!)
    }

    func makeController() -> PlaybackController {
        let controller = PlaybackController(engineFactory: { [unowned self] in
            let engine = FakeEngine()
            self.engines.append(engine)
            return engine
        }, preferences: prefs, capabilities: PlaybackCapabilities(av1: false))
        controller.progressInterval = 0.2
        return controller
    }

    func started(_ item: BaseItem = movie(), resume: Bool = false, method: PlayMethod = .directPlay)
        async -> (PlaybackController, FakeService, FakeEngine) {
        let controller = makeController()
        let service = FakeService(item: item)
        service.nextMethod = method
        controller.start(item: item, resume: resume, service: service)
        let ok = await eventually { controller.session != nil }
        XCTAssertTrue(ok, "playback did not start: \(controller.status)")
        return (controller, service, engines.last!)
    }

    func testPictureBarsComeFromTwoAgreeingLooksAndOnlyNarrow() async {
        let (controller, _, engine) = await started()
        engine.send(.state(.playing))
        controller.barSampleInterval = 0.05
        engine.displayedFrame = letterboxedFrame(width: 320, height: 180, top: 30, bottom: 30)
        let dark = await eventually(1) { controller.pictureBars != nil }
        XCTAssertTrue(dark)
        XCTAssertEqual(controller.pictureBars, PictureBars(top: 30.0 / 180, bottom: 30.0 / 180))
        engine.displayedFrame = letterboxedFrame(width: 320, height: 180, top: 22, bottom: 24)
        let narrowed = await eventually(1) { controller.pictureBars == PictureBars(top: 22.0 / 180, bottom: 24.0 / 180) }
        XCTAssertTrue(narrowed, "\(String(describing: controller.pictureBars))")
        engine.displayedFrame = letterboxedFrame(width: 320, height: 180, top: 28, bottom: 28)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.pictureBars, PictureBars(top: 22.0 / 180, bottom: 24.0 / 180), "a darker frame never widens the bars")
        controller.stop()
        XCTAssertNil(controller.pictureBars)
    }

    /// A dark scene finds no bars; the frame is still looked at only every `barSampleInterval`,
    /// not on every tick (each look copies a 4K frame on the main thread).
    func testDarkFramesAreLookedAtOnlyNowAndThen() async {
        let (controller, _, engine) = await started()
        engine.displayedFrame = letterboxedFrame(width: 320, height: 180, top: 90, bottom: 90)
        engine.send(.state(.playing))
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(controller.pictureBars)
        XCTAssertEqual(engine.framesCopied, 1)
        controller.stop()
    }

    /// Ticks that change nothing notify nothing, or the player's view redraws ten times a second.
    /// `@Observable` skips an assignment of an equal value, so this holds while every property set
    /// on the tick is `Equatable`.
    func testQuietTicksDoNotRedrawThePlayer() async {
        let (controller, _, engine) = await started()
        engine.send(.state(.paused))
        let settled = await eventually { controller.status == .paused && controller.duration == 600 }
        XCTAssertTrue(settled)
        try? await Task.sleep(for: .milliseconds(200))
        nonisolated(unsafe) var changed = false
        withObservationTracking {
            _ = (controller.currentTime, controller.duration, controller.subtitleText, controller.subtitleBitmap,
                 controller.diagnostics, controller.videoSize)
        } onChange: { changed = true }
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(changed, "a tick while paused notified the view")
        controller.stop()
    }

    func testCycleSubtitleSkipsImageTracksAndEndsOff() async {
        let (controller, _, _) = await started()
        var seen: [Int?] = []
        for _ in 0..<4 {
            controller.cycleSubtitle()
            seen.append(controller.selectedSubtitle)
        }
        XCTAssertEqual(seen, [2, 4, nil, 2], "English, French (external), Off, English; never the PGS track")
        controller.stop()
    }

    func testDigitKeysJumpByTenths() async {
        let (controller, _, engine) = await started()
        controller.jump(toTenth: 5)
        let jumped = await eventually { engine.seeks.last == 300 }
        XCTAssertTrue(jumped, "\(engine.seeks)")
        controller.stop()
    }

    /// The Apple TV switches the display mode here; the clock must not run until it is done.
    func testBeforePlayRunsBetweenOpenAndPlay() async {
        let controller = makeController()
        var seen: (prepared: Int, playing: Bool)?
        controller.beforePlay = { engine in
            let fake = engine as! FakeEngine
            seen = (fake.prepared.count, fake.isPlaying)
            try? await Task.sleep(for: .milliseconds(50))
        }
        controller.start(item: movie(), resume: false, service: FakeService(item: movie()))
        let ok = await eventually { controller.session != nil && self.engines.last?.isPlaying == true }
        XCTAssertTrue(ok)
        XCTAssertEqual(seen?.prepared, 1)
        XCTAssertEqual(seen?.playing, false)
    }

    func testVideoSizeArrivesAfterOpenForTranscodes() async {
        let controller = makeController()
        let service = FakeService(item: movie())
        let sizeLater = FakeEngine()
        sizeLater.videoSize = nil
        engines.append(sizeLater)
        let transcoding = PlaybackController(engineFactory: { sizeLater }, preferences: prefs,
                                             capabilities: PlaybackCapabilities(av1: false))
        _ = controller
        transcoding.start(item: movie(), resume: false, service: service)
        let started = await eventually { transcoding.session != nil }
        XCTAssertTrue(started)
        XCTAssertNil(transcoding.videoSize)
        sizeLater.videoSize = CGSize(width: 1280, height: 720)
        let known = await eventually { transcoding.videoSize == CGSize(width: 1280, height: 720) }
        XCTAssertTrue(known, "the controller picks the size up once the engine knows it")
        transcoding.stop()
    }

    func testPictureBarsStopBeingMeasuredOnceSettled() async {
        let (controller, _, engine) = await started()
        engine.send(.state(.playing))
        controller.barSampleInterval = 0.02
        controller.barSettledLooks = 5
        engine.displayedFrame = letterboxedFrame(width: 320, height: 180, top: 30, bottom: 30)
        let settled = await eventually(3) { controller.barsSettled }
        XCTAssertTrue(settled)
        XCTAssertEqual(controller.pictureBars, PictureBars(top: 30.0 / 180, bottom: 30.0 / 180))
        engine.displayedFrame = letterboxedFrame(width: 320, height: 180, top: 10, bottom: 10)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.pictureBars, PictureBars(top: 30.0 / 180, bottom: 30.0 / 180), "no longer looking at the frames")
    }

    func testResumeUsesTheServersPositionNotTheCards() async {
        let controller = makeController()
        let service = FakeService(item: movie(resumeAt: 500))   // what the server says now
        controller.start(item: movie(resumeAt: 100), resume: true, service: service) // a stale card
        let ok = await eventually { controller.session != nil }
        XCTAssertTrue(ok)
        XCTAssertEqual(engines.last?.prepared.first?.1, 500)
        XCTAssertEqual(controller.currentTime, 500)
        controller.stop()
        let fresh = FakeService(item: movie())   // watched to the end: no position any more
        controller.start(item: movie(resumeAt: 100), resume: true, service: fresh)
        let again = await eventually { controller.session != nil }
        XCTAssertTrue(again)
        XCTAssertEqual(engines.last?.prepared.first?.1, 0, "the server's answer wins even when it is 'start over'")
    }

    func testStartPlaysFromBeginningAndReports() async {
        let (controller, service, engine) = await started()
        XCTAssertEqual(engine.prepared.first?.1, 0)
        XCTAssertEqual(engine.prepared.first?.0.headers["Authorization"], "MediaBrowser Token=\"t\"")
        XCTAssertTrue(engine.isPlaying)
        XCTAssertEqual(controller.qualityLabel, "Original · Direct Play")
        let reported = await eventually { service.recorded.contains("start:ps1") }
        XCTAssertTrue(reported)
    }

    func testResumeStartsAtSavedPosition() async {
        let (_, service, engine) = await started(movie(resumeAt: 2530), resume: true)
        XCTAssertEqual(engine.prepared.first?.1, 2530)
        XCTAssertEqual(service.resolveCalls.first?.start, 2530)
    }

    func testPeriodicAndEventProgressReports() async {
        let (controller, service, _) = await started()
        let periodic = await eventually { service.recorded.contains("progress:ps1:playing") }
        XCTAssertTrue(periodic)
        controller.pause()
        let paused = await eventually { service.recorded.contains("progress:ps1:paused") }
        XCTAssertTrue(paused)
    }

    func testStopReportsOnceAndEndsTranscode() async {
        let (controller, service, engine) = await started(method: .transcode)
        engine.currentTime = 61
        controller.stop()
        controller.stop()
        let done = await eventually { service.recorded.contains("endEncoding:ps1") }
        XCTAssertTrue(done)
        XCTAssertEqual(service.recorded.filter { $0.hasPrefix("stopped:") }, ["stopped:ps1:61"])
        XCTAssertTrue(engine.stopped)
    }

    func testDirectPlayStopDoesNotDeleteEncodings() async {
        let (controller, service, _) = await started(method: .directPlay)
        controller.stop()
        _ = await eventually { service.recorded.contains { $0.hasPrefix("stopped:") } }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(service.recorded.contains { $0.hasPrefix("endEncoding") })
    }

    func testEndedReportsStopAtEnd() async {
        let (controller, service, engine) = await started()
        engine.currentTime = 600
        engine.send(.state(.ended))
        XCTAssertEqual(controller.status, .ended)
        _ = await eventually { service.recorded.contains("stopped:ps1:600") }
        controller.stop()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(service.recorded.filter { $0.hasPrefix("stopped:") }.count, 1, "single stop")
    }

    func testFailureThenRetryResumesFromLastPosition() async {
        let (controller, service, engine) = await started()
        engine.currentTime = 930
        engine.send(.state(.failed("network lost")))
        XCTAssertEqual(controller.status, .failed("network lost"))
        _ = await eventually { service.recorded.contains("stopped:ps1:930") }
        controller.retry()
        let retried = await eventually { self.engines.count == 2 && controller.session != nil }
        XCTAssertTrue(retried)
        XCTAssertEqual(engines[1].prepared.first?.1 ?? 0, 930, accuracy: 0.5)
    }

    func testNoPlayableStream() async {
        let controller = makeController()
        let service = FakeService(item: movie())
        service.resolveError = JellyfinError.noPlayableStream(nil)
        controller.start(item: movie(), resume: false, service: service)
        let failed = await eventually { if case .failed = controller.status { return true }; return false }
        XCTAssertTrue(failed)
        XCTAssertTrue(engines.isEmpty, "no empty player is opened")
    }

    // MARK: Quality

    func testDefaultQualityFromPreferences() async {
        prefs.setPreferredQualityId("720p-4", server: URL(string: "https://jf.test")!)
        let (controller, service, _) = await started()
        XCTAssertEqual(service.resolveCalls.first?.quality.label, "720p 4 Mbps")
        XCTAssertEqual(controller.qualityLabel, "720p 4 Mbps · Transcode")
    }

    func testHiddenRememberedPresetStartsAtOriginal() async {
        prefs.setPreferredQualityId("2160p-40", server: URL(string: "https://jf.test")!)
        let (controller, _, _) = await started(movie(height: 1080))
        XCTAssertEqual(controller.session?.quality, .original)
        XCTAssertFalse(controller.qualityOptions.contains { $0.id == "2160p-40" })
        XCTAssertEqual(prefs.preferredQualityId(server: URL(string: "https://jf.test")!), "2160p-40")
    }

    func testSwitchQualityKeepsPositionAndRetiresOldSession() async {
        let (controller, service, engine) = await started(method: .transcode)
        engine.currentTime = 3750
        controller.selectQuality(QualityPreset.with(id: "480p-1.5")!)
        XCTAssertTrue(controller.isSwitching)
        let switched = await eventually { controller.session?.quality.id == "480p-1.5" && !controller.isSwitching }
        XCTAssertTrue(switched)
        XCTAssertEqual(engine.switches.first?.1 ?? 0, 3752, accuracy: 0.01)
        XCTAssertEqual(engines.count, 1, "the same engine splices; no new player")
        let retired = await eventually {
            service.recorded.contains("stopped:ps1:3750") && service.recorded.contains("endEncoding:ps1")
                && service.recorded.contains("start:ps2")
        }
        XCTAssertTrue(retired, "\(service.recorded)")
        XCTAssertEqual(prefs.preferredQualityId(server: service.serverURL), "480p-1.5")
        XCTAssertEqual(controller.qualityLabel, "480p 1.5 Mbps · Transcode")
    }

    func testSelectingCurrentQualityIsANoOp() async {
        let (controller, _, engine) = await started()
        controller.selectQuality(.original)
        XCTAssertFalse(controller.isSwitching)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(engine.switches.isEmpty)
    }

    func testFailedSwitchKeepsPreviousQuality() async {
        let (controller, service, engine) = await started()
        engine.switchError = EngineError("boom")
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let failed = await eventually { controller.switchError != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(controller.session?.quality, .original)
        XCTAssertEqual(controller.session?.playSessionId, "ps1")
        XCTAssertFalse(controller.isSwitching)
        XCTAssertNil(prefs.preferredQualityId(server: service.serverURL))
    }

    /// Closing the player while a transcode is still opening: nothing will report its stop, so
    /// the controller tells the server to end the encoding itself.
    func testClosingWhileOpeningEndsTheTranscode() async {
        let controller = PlaybackController(engineFactory: { [unowned self] in
            let engine = FakeEngine()
            engine.prepareDelay = 5
            self.engines.append(engine)
            return engine
        }, preferences: prefs, capabilities: PlaybackCapabilities(av1: false))
        let service = FakeService(item: movie())
        service.nextMethod = .transcode
        controller.start(item: service.item, resume: false, service: service)
        let opening = await eventually { !self.engines.isEmpty && !self.engines[0].prepared.isEmpty }
        XCTAssertTrue(opening)
        controller.stop()
        let ended = await eventually { service.recorded.contains("endEncoding:ps1") }
        XCTAssertTrue(ended, "\(service.recorded)")
    }

    /// Leaving the screen without Picture in Picture pauses; coming back redraws the frame.
    func testBackgroundPausesAndReturnRedraws() async {
        let (controller, service, engine) = await started()
        controller.play()
        XCTAssertTrue(engine.isPlaying)
        engine.currentTime = 42
        controller.enteredBackground()
        XCTAssertFalse(engine.isPlaying)
        let reported = await eventually { service.recorded.contains { $0.hasSuffix(":paused") } }
        XCTAssertTrue(reported, "the server hears about the pause")
        controller.returnedToForeground()
        let redrawn = await eventually { engine.seeks.last == 42 }
        XCTAssertTrue(redrawn, "\(engine.seeks)")
        XCTAssertFalse(engine.isPlaying, "stays paused until the user plays")
    }

    /// Swiping home on the iPhone starts Picture in Picture a moment later: playback carries on.
    func testPictureInPictureKeepsPlayingInTheBackground() async {
        let (controller, _, engine) = await started()
        controller.backgroundGrace = 0.05
        controller.play()
        controller.enteredBackground(pictureInPicture: { true })
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(engine.isPlaying)
        controller.returnedToForeground()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(engine.seeks.isEmpty, "nothing to redraw")
        // Locking the phone: no Picture in Picture, so it pauses after the grace.
        controller.enteredBackground(pictureInPicture: { false })
        let paused = await eventually { !engine.isPlaying }
        XCTAssertTrue(paused)
    }

    func testFailedSwitchStopsItsTranscode() async {
        let (controller, service, engine) = await started(method: .transcode)
        engine.switchError = EngineError("boom")
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let stopped = await eventually { service.recorded.contains("endEncoding:ps2") }
        XCTAssertTrue(stopped, "the server stops the stream the switch asked for: \(service.recorded)")
        XCTAssertFalse(service.recorded.contains("endEncoding:ps1"), "the playing stream keeps going")
    }

    func testNewSelectionCancelsInFlightSwitch() async {
        let (controller, _, engine) = await started()
        engine.switchDelay = 0.3
        controller.selectQuality(QualityPreset.with(id: "1080p-20")!)
        try? await Task.sleep(nanoseconds: 50_000_000)
        controller.selectQuality(QualityPreset.with(id: "480p-1.5")!)
        let done = await eventually { controller.session?.quality.id == "480p-1.5" && !controller.isSwitching }
        XCTAssertTrue(done)
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(controller.session?.quality.id, "480p-1.5", "the cancelled switch never lands")
    }

    /// When the new stream can't catch up with the playing one (a busy server), the switch is
    /// made the way a seek is: the old stream stops and the new quality starts from the same
    /// position, keeping the subtitle and the pause.
    // MARK: Picks made while a switch is under way

    func testPickingThePlayingQualityAgainGivesUpTheSwitch() async {
        let (controller, service, engine) = await started(method: .transcode)
        engine.switchDelay = 0.5
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let under = await eventually { engine.switches.count == 1 }
        XCTAssertTrue(under)
        controller.selectQuality(.original)
        XCTAssertFalse(controller.isSwitching, "given up at once")
        let ended = await eventually { service.recorded.contains("endEncoding:ps2") }
        XCTAssertTrue(ended, "the stream nobody watches is not encoded on: \(service.recorded)")
        try? await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(controller.session?.quality, .original)
        XCTAssertEqual(controller.session?.playSessionId, "ps1")
        XCTAssertFalse(controller.isSwitching)
        XCTAssertNil(controller.switchError)
        XCTAssertNil(prefs.preferredQualityId(server: service.serverURL))
        XCTAssertFalse(service.recorded.contains { $0.hasPrefix("stopped:ps1") }, "\(service.recorded)")
        // And the quality can be picked again afterwards.
        engine.switchDelay = 0
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let switched = await eventually { controller.session?.quality.id == "720p-4" && !controller.isSwitching }
        XCTAssertTrue(switched)
    }

    func testAnAudioTrackPickedDuringAQualitySwitchKeepsTheQuality() async {
        let (controller, service, engine) = await started(method: .transcode)
        engine.switchDelay = 0.3
        controller.selectQuality(QualityPreset.with(id: "480p-1.5")!)
        controller.selectAudio(5)
        let both = await eventually { controller.session?.quality.id == "480p-1.5" && controller.session?.audio == 5 && !controller.isSwitching }
        XCTAssertTrue(both, "\(String(describing: controller.session))")
        XCTAssertEqual(service.resolveCalls.last?.0.id, "480p-1.5")
        XCTAssertEqual(service.audioRequests.last, 5)
        XCTAssertEqual(prefs.preferredQualityId(server: service.serverURL), "480p-1.5", "the quality was the user's pick")
    }

    func testAnAudioTrackPickedDuringAQualitySwitchOfAFilePlayedAsItIs() async {
        let (controller, service, engine) = await started()
        engine.switchDelay = 0.3
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        controller.selectAudio(5)
        let both = await eventually { controller.session?.quality.id == "720p-4" && controller.session?.audio == 5 && !controller.isSwitching }
        XCTAssertTrue(both, "\(String(describing: controller.session))")
        XCTAssertEqual(service.audioRequests.last, 5, "the new stream carries the track picked")
    }

    func testAQualityPickedDuringAnAudioSwitchKeepsTheTrack() async {
        let (controller, service, engine) = await started(method: .transcode)
        engine.switchDelay = 0.3
        controller.selectAudio(5)
        controller.selectQuality(QualityPreset.with(id: "480p-1.5")!)
        let both = await eventually { controller.session?.quality.id == "480p-1.5" && controller.session?.audio == 5 && !controller.isSwitching }
        XCTAssertTrue(both, "\(String(describing: controller.session))")
        XCTAssertEqual(prefs.preferredQualityId(server: service.serverURL), "480p-1.5")
    }

    func testSubtitlesOffDuringABurnInSwitchGivesItUp() async {
        let (controller, service, first) = await started(method: .transcode)
        await first.send(.state(.playing))
        // The server has no copy of track 3 to draw: burnt in (a restart), then taken off again.
        controller.selectSubtitle(3)
        let burned = await eventually { controller.session?.burnInSubtitle == 3 }
        XCTAssertTrue(burned)
        controller.selectSubtitle(nil)
        let removed = await eventually { controller.session?.burnInSubtitle == nil && !controller.isSwitching }
        XCTAssertTrue(removed)
        // Picked again (a switch this time), and Off before it lands.
        let engine = engines.last!
        engine.switchDelay = 0.4
        let asked = service.resolveCalls.count
        controller.selectSubtitle(3)
        let under = await eventually { engine.switches.count >= 2 && service.resolveCalls.count == asked + 1 }
        XCTAssertTrue(under, "\(engine.switches.count) \(service.resolveCalls.count)")
        XCTAssertTrue(controller.isSwitching)
        controller.selectSubtitle(nil)
        XCTAssertFalse(controller.isSwitching, "given up at once")
        try? await Task.sleep(for: .milliseconds(800))
        XCTAssertNil(controller.session?.burnInSubtitle, "Off stays off")
        XCTAssertNil(controller.selectedSubtitle)
        controller.stop()
    }

    /// A picture track the server turns out to have no copy of is burnt in by a restart. A quality
    /// picked while the app was still asking for the copy is where that restart goes.
    func testAQualityPickedWhileAPictureTrackIsAskedForIsKeptWhenItIsBurntIn() async {
        let (controller, service, first) = await started(method: .transcode)
        await first.send(.state(.playing))
        service.supDelay = 0.3
        first.switchDelay = 3
        controller.selectSubtitle(3)
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let burned = await eventually(3) { controller.session?.burnInSubtitle == 3 && self.engines.count == 2 }
        XCTAssertTrue(burned, "\(String(describing: controller.session))")
        XCTAssertEqual(controller.session?.quality.id, "720p-4", "the quality picked meanwhile")
        XCTAssertEqual(prefs.preferredQualityId(server: service.serverURL), "720p-4")
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(controller.switchError, "the switch the restart replaced says nothing")
        XCTAssertFalse(controller.isSwitching)
        controller.stop()
    }

    /// The engine can finish a switch in the moment it is given up: what plays is then the session.
    func testASwitchGivenUpJustAsItLandsIsTheSession() async {
        let (controller, service, engine) = await started(method: .transcode)
        engine.switchDelay = 0.3
        engine.switchLandsAnyway = true
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let under = await eventually { engine.switches.count == 1 }
        XCTAssertTrue(under)
        controller.selectQuality(.original)
        XCTAssertFalse(controller.isSwitching)
        let landed = await eventually { controller.session?.playSessionId == "ps2" }
        XCTAssertTrue(landed, "the engine plays the new stream, so it is the session")
        XCTAssertEqual(controller.session?.quality.id, "720p-4")
        XCTAssertFalse(controller.isSwitching)
        let retired = await eventually { service.recorded.contains("endEncoding:ps1") && service.recorded.contains("start:ps2") }
        XCTAssertTrue(retired, "\(service.recorded)")
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(service.recorded.contains("endEncoding:ps2"), "the stream that plays is not ended: \(service.recorded)")
        XCTAssertNil(prefs.preferredQualityId(server: service.serverURL), "given up: not the user's choice")
    }

    /// The same when another pick replaced it: the stream that landed is retired by the next one.
    func testASwitchReplacedJustAsItLandsIsRetiredByTheNextOne() async {
        let (controller, service, engine) = await started(method: .transcode)
        engine.switchDelay = 0.3
        engine.switchLandsAnyway = true
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let under = await eventually { engine.switches.count == 1 }
        XCTAssertTrue(under)
        controller.selectQuality(QualityPreset.with(id: "480p-1.5")!)
        XCTAssertTrue(controller.isSwitching)
        let switched = await eventually(3) { controller.session?.quality.id == "480p-1.5" && !controller.isSwitching }
        XCTAssertTrue(switched, "\(String(describing: controller.session))")
        let retired = await eventually {
            service.recorded.contains("endEncoding:ps1") && service.recorded.contains("endEncoding:ps2")
                && service.recorded.contains("start:ps3")
        }
        XCTAssertTrue(retired, "\(service.recorded)")
        XCTAssertEqual(prefs.preferredQualityId(server: service.serverURL), "480p-1.5")
    }

    func testSlowSwitchRestartsAtTheNewQuality() async {
        let (controller, service, engine) = await started(movie(defaultSubtitle: 2), method: .transcode)
        controller.switchTimeout = 0.2
        engine.switchDelay = 5
        engine.currentTime = 1800
        controller.pause()
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let restarted = await eventually(2) { controller.session?.quality.id == "720p-4" && self.engines.count == 2 }
        XCTAssertTrue(restarted, "\(controller.status)")
        XCTAssertNil(controller.switchError)
        XCTAssertTrue(engine.stopped, "the old stream stops, so the server encodes one")
        let fresh = engines.last!
        XCTAssertEqual(fresh.prepared.first?.1 ?? 0, 1800, accuracy: 0.5)
        XCTAssertFalse(fresh.isPlaying, "still paused")
        XCTAssertEqual(controller.selectedSubtitle, 2)
        XCTAssertEqual(service.resolveCalls.last?.subtitle, -1)
        XCTAssertEqual(prefs.preferredQualityId(server: service.serverURL), "720p-4")
        let ended = await eventually { service.recorded.contains("endEncoding:ps1") }
        XCTAssertTrue(ended, "\(service.recorded)")
        controller.stop()
    }

    /// A definite failure (not slowness) keeps the stream that plays.
    func testSwitchErrorKeepsPlaying() async {
        let (controller, _, engine) = await started()
        engine.switchError = EngineError("The server answered HTTP 500.")
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let failed = await eventually { controller.switchError != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(engines.count, 1)
        XCTAssertEqual(controller.session?.quality, .original)
    }

    func testSwitchWhilePausedStaysPaused() async {
        let (controller, _, engine) = await started()
        controller.pause()
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        _ = await eventually { controller.session?.quality.id == "720p-4" }
        XCTAssertFalse(engine.isPlaying)
    }

    /// The connection drops while a quality switch is under way: the playing stream fails, Retry is pressed,
    /// and the switch fails a moment later. Its failure used to land on the retried playback: "Couldn't
    /// switch quality" over a film that had just come back, and the spinner of a switch made since turned off.
    func testRetryLeavesASwitchUnderWayBehind() async {
        let (controller, _, engine) = await started(method: .transcode)
        engine.send(.state(.playing))
        engine.switchDelay = 0.3
        engine.switchError = URLError(.networkConnectionLost)
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let under = await eventually { engine.switches.count == 1 }
        XCTAssertTrue(under)
        engine.send(.state(.failed("The connection was lost.")))
        controller.retry()
        let back = await eventually { self.engines.count == 2 && controller.session != nil }
        XCTAssertTrue(back, "retried: \(controller.status)")
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(controller.switchError, "the old switch's failure is not this playback's news")
        XCTAssertFalse(controller.isSwitching)
        XCTAssertEqual(controller.session?.quality, .original, "retried at what was playing")
    }

    // MARK: Subtitles

    func testDefaultSubtitleFromServerUsesEmbeddedTrackInDirectPlay() async {
        let (controller, _, engine) = await started(movie(defaultSubtitle: 2))
        XCTAssertEqual(controller.selectedSubtitle, 2)
        XCTAssertEqual(engine.embeddedSubtitle, 2)
        XCTAssertNil(engine.externalCues)
    }

    func testExternalSubtitleIsDownloaded() async {
        let (controller, service, engine) = await started()
        controller.selectSubtitle(4)
        let loaded = await eventually { engine.externalCues?.first?.text == "Server cue" }
        XCTAssertTrue(loaded)
        XCTAssertTrue(service.recorded.contains("subtitle:4"))
        controller.selectSubtitle(nil)
        XCTAssertNil(engine.externalCues)
        XCTAssertNil(engine.embeddedSubtitle)
    }

    func testTranscodedPlaybackFetchesTextSubtitlesFromServer() async {
        let (controller, service, engine) = await started(method: .transcode)
        controller.selectSubtitle(2)
        let loaded = await eventually { engine.externalCues != nil }
        XCTAssertTrue(loaded)
        XCTAssertTrue(service.recorded.contains("subtitle:2"))
    }

    func testChaptersFromTheServer() async {
        let (controller, _, engine) = await started()
        XCTAssertEqual(controller.chapters.map(\.name), ["Opening", "Chapter 2", "Finale"])
        engine.currentTime = 150
        XCTAssertEqual(controller.currentChapter?.name, "Chapter 2")
        controller.jump(to: controller.chapters[2])
        let jumped = await eventually { engine.seeks.last == 300 }
        XCTAssertTrue(jumped, "\(engine.seeks)")
    }

    /// Page Up / Page Down (a controller's shoulder buttons): back goes to this chapter's start,
    /// or to the previous one within the first 3 seconds, like a CD player's previous track.
    func testChapterStepping() {
        let marks = [ChapterMark(id: 0, start: 0, name: "a"), ChapterMark(id: 1, start: 100, name: "b"),
                     ChapterMark(id: 2, start: 300, name: "c")]
        func step(_ position: Double, _ forward: Bool) -> String? {
            PlaybackController.chapter(from: position, in: marks, forward: forward)?.name
        }
        XCTAssertEqual(step(150, true), "c")
        XCTAssertEqual(step(99.8, true), "c", "about to start b counts as in it")
        XCTAssertNil(step(310, true), "no chapter after the last")
        XCTAssertEqual(step(150, false), "b")
        XCTAssertEqual(step(102, false), "a")
        XCTAssertNil(step(2, false))
    }

    func testSpeedReachesTheEngineAndResetsForTheNextItem() async {
        let (controller, service, engine) = await started()
        controller.speed = 1.5
        XCTAssertEqual(engine.speed, 1.5)
        controller.start(item: movie(), resume: false, service: service)
        _ = await eventually { self.engines.count == 2 && controller.session != nil }
        XCTAssertEqual(controller.speed, 1)
        XCTAssertEqual(engines.last?.speed, 1)
    }

    /// The server's audio pick for the user's language, not the file's own default.
    func testDirectPlayStartsOnTheServersAudioPick() async {
        let (controller, _, engine) = await started(movie(defaultAudio: 5))
        XCTAssertEqual(controller.selectedAudio, 5)
        XCTAssertEqual(engine.prepared.first?.0.audioTrack, 5)
        XCTAssertEqual(controller.audioOptions.map(\.id), [1, 5])
    }

    func testAudioTrackSwitchesWithoutAPause() async {
        let (controller, service, engine) = await started()
        engine.currentTime = 900
        controller.selectAudio(5)
        XCTAssertEqual(controller.selectedAudio, 5, "checked at once")
        let switched = await eventually { engine.audioTrackChanges == [5] }
        XCTAssertTrue(switched, "Direct Play switches in place")
        XCTAssertEqual(controller.session?.audio, 5)
        XCTAssertTrue(engine.switches.isEmpty, "no second download")
        XCTAssertEqual(service.audioRequests.count, 1)
        XCTAssertEqual(engines.count, 1)

        // A quality change keeps it; the transcode carries only that track.
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        _ = await eventually { controller.session?.quality.id == "720p-4" && !controller.isSwitching }
        XCTAssertEqual(service.audioRequests.last, 5)
        XCTAssertNil(engine.switches.last?.0.audioTrack)
        XCTAssertEqual(controller.selectedAudio, 5)
    }

    func testTranscodedAudioSwitchAsksTheServer() async {
        let (controller, service, engine) = await started(method: .transcode)
        controller.selectAudio(5)
        let switched = await eventually { controller.session?.audio == 5 && !controller.isSwitching }
        XCTAssertTrue(switched)
        XCTAssertEqual(service.audioRequests.last, 5)
        XCTAssertNil(engine.switches.last?.0.audioTrack, "the transcode carries only that track")
    }

    func testFailedAudioSwitchKeepsTheTrack() async {
        let (controller, _, engine) = await started(method: .transcode)
        engine.switchError = EngineError("The server answered HTTP 500.")
        controller.selectAudio(5)
        let failed = await eventually { controller.switchError != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(controller.switchError, "Couldn't switch the audio track.")
        XCTAssertEqual(controller.selectedAudio, 1)
    }

    /// During Direct Play the app draws picture subtitles from the file: no new stream.
    func testPictureSubtitleDuringDirectPlayIsDrawnByTheApp() async {
        let (controller, service, engine) = await started()
        controller.selectSubtitle(3)
        XCTAssertEqual(controller.selectedSubtitle, 3)
        XCTAssertEqual(engine.embeddedSubtitle, 3, "the engine decodes the PGS track")
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(service.resolveCalls.count, 1)
        XCTAssertTrue(engine.switches.isEmpty)
        controller.selectSubtitle(nil)
        XCTAssertNil(engine.embeddedSubtitle)
    }

    func testPictureSubtitleIsBurnedInWhenTranscodingAndRemovedAgain() async {
        let (controller, service, first) = await started(method: .transcode)
        first.currentTime = 1200
        await first.send(.state(.playing))
        try? await Task.sleep(for: .milliseconds(300))
        controller.selectSubtitle(3)
        let burned = await eventually { controller.session?.burnInSubtitle == 3 }
        XCTAssertTrue(burned)
        let engine = engines.last!
        XCTAssertEqual(service.resolveCalls.last?.subtitle, 3)
        XCTAssertEqual(engine.prepared.last?.1 ?? 0, 1200, accuracy: 0.5, "restarted where it was")
        XCTAssertNil(engine.embeddedSubtitle, "burnt into the picture, not drawn")
        XCTAssertNil(prefs.preferredQualityId(server: service.serverURL), "burn-in is not a quality preference")

        controller.selectSubtitle(nil)
        let removed = await eventually { controller.session?.burnInSubtitle == nil && !controller.isSwitching }
        XCTAssertTrue(removed)
        XCTAssertEqual(service.resolveCalls.last?.subtitle, -1, "Off asks for none: nil lets the server burn in its default")
    }

    /// Back to Original from a burnt-in transcode: the server sends the file as is again, and the
    /// app draws the subtitle instead.
    func testPictureSubtitleMovesFromBurnInToDrawnWhenTheFilePlaysAsItIs() async {
        let (controller, service, _) = await started(method: .directPlay)
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        _ = await eventually { controller.session?.quality.id == "720p-4" && !controller.isSwitching }
        controller.selectSubtitle(3)
        let burned = await eventually { controller.session?.burnInSubtitle == 3 && !controller.isSwitching }
        XCTAssertTrue(burned)
        controller.selectQuality(.original)
        let drawn = await eventually { controller.session?.playMethod == .directPlay && !controller.isSwitching }
        XCTAssertTrue(drawn)
        XCTAssertEqual(service.resolveCalls.last?.subtitle, 3, "the server is asked for the subtitle and embeds it")
        XCTAssertNil(controller.session?.burnInSubtitle)
        XCTAssertEqual(engines.last!.embeddedSubtitle, 3)
    }

    /// A Direct Play stream is told the embedded picture track up front, so the engine decodes it
    /// from the first packet; selecting it afterwards would re-read the stream (a short buffer).
    func testDirectPlayStreamsDecodeThePictureSubtitleFromTheStart() async {
        let (controller, _, first) = await started(movie(defaultSubtitle: 3), method: .directPlay)
        XCTAssertEqual(controller.selectedSubtitle, 3)
        XCTAssertEqual(first.prepared.first?.0.pictureSubtitle, 3, "the first open")
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        _ = await eventually { controller.session?.quality.id == "720p-4" && !controller.isSwitching }
        XCTAssertEqual(controller.session?.playMethod, .transcode)
        XCTAssertNil(engines.last!.switches.last?.0.pictureSubtitle, "a transcode doesn't carry it")
        controller.selectQuality(.original)
        _ = await eventually { controller.session?.playMethod == .directPlay && !controller.isSwitching }
        XCTAssertEqual(engines.last!.switches.last?.0.pictureSubtitle, 3, "back to the file as is")
        controller.stop()
    }

    /// The server burns in its default picture subtitle when asked for none in particular. With the
    /// track extracted, the app asks again without it (nothing is encoding yet) and draws the copy.
    func testDefaultPictureSubtitleIsDrawnFromTheServersCopy() async throws {
        let controller = makeController()
        let service = FakeService(item: movie(defaultSubtitle: 3))
        service.serverDefaultBurnIn = 3
        service.nextMethod = .transcode
        service.sup = try Data(contentsOf: supFixture)
        controller.start(item: service.item, resume: false, service: service)
        let started = await eventually { controller.session != nil }
        XCTAssertTrue(started)
        XCTAssertEqual(controller.selectedSubtitle, 3)
        XCTAssertNil(controller.session?.burnInSubtitle)
        engines.last!.currentTime = 2
        await engines.last!.send(.state(.playing))
        let drawn = await eventually { controller.subtitleBitmap?.start == 1 }
        XCTAssertTrue(drawn, "the fixture shows its first event from 1 s")
        XCTAssertEqual(service.resolveCalls.map(\.subtitle), [nil, -1])
        XCTAssertTrue(engines.last!.switches.isEmpty, "one stream")
        XCTAssertNil(engines.last!.embeddedSubtitle)
        controller.stop()
    }

    /// The iPhone's rule; `sdh` is added to the film's English (2), Spanish picture (3) and French (4) tracks.
    private func filmWithSDH(_ language: String, defaultSubtitle: Int) -> BaseItem {
        var item = movie(defaultSubtitle: defaultSubtitle)
        var sdh = MediaStream(type: .subtitle, index: 6, codec: "subrip")
        sdh.language = language
        sdh.title = "SDH"
        sdh.isTextSubtitleStream = true
        item.mediaSources![0].mediaStreams!.append(sdh)
        return item
    }

    /// Jellyfin remembers the track reported for a title: the app's own swap isn't the user's choice.
    func testTheServerHearsOfItsOwnPickUntilTheUserChooses() async {
        for (choice, expected) in [(nil, 2), (6, 6), (4, 4)] as [(Int?, Int)] {
            let controller = makeController()
            XCTAssertFalse(controller.prefersSDH, "the iPhone's rule only")
            controller.prefersSDH = true
            let service = FakeService(item: filmWithSDH("eng", defaultSubtitle: 2))
            controller.start(item: service.item, resume: false, service: service)
            _ = await eventually { controller.selectedSubtitle == 6 }
            XCTAssertEqual(controller.selectedSubtitle, 6)
            if let choice { controller.selectSubtitle(choice) }
            controller.stop()
            let told = await eventually { !service.stoppedSubtitles.isEmpty }
            XCTAssertTrue(told)
            XCTAssertEqual(service.stoppedSubtitles, [expected])
        }
    }

    func testTheIPhoneStartsOnTheSDHTrack() async {
        for (prefers, expected) in [(true, 6), (false, 2)] {
            let controller = makeController()
            controller.prefersSDH = prefers
            prefs.setPreferredQualityId(QualityPreset.original.id, server: URL(string: "https://jf.test")!)
            let service = FakeService(item: filmWithSDH("eng", defaultSubtitle: 2))
            controller.start(item: service.item, resume: false, service: service)
            let started = await eventually { controller.session != nil }
            XCTAssertTrue(started)
            XCTAssertEqual(controller.selectedSubtitle, expected)
            XCTAssertEqual(engines.last!.embeddedSubtitle, expected)
            // The user's own choice stands.
            controller.selectSubtitle(2)
            XCTAssertEqual(controller.selectedSubtitle, 2)
            controller.selectQuality(QualityPreset.with(id: "720p-4")!)
            _ = await eventually { controller.session?.quality.id == "720p-4" && !controller.isSwitching }
            XCTAssertEqual(controller.selectedSubtitle, 2)
            controller.stop()
        }
    }

    func testAnSDHTrackReplacesThePictureTheServerWouldBurnIn() async {
        let controller = makeController()
        controller.prefersSDH = true
        let service = FakeService(item: filmWithSDH("spa", defaultSubtitle: 3))
        service.serverDefaultBurnIn = 3
        service.nextMethod = .transcode
        controller.start(item: service.item, resume: false, service: service)
        let fetched = await eventually { service.recorded.contains("subtitle:6") }
        XCTAssertTrue(fetched)
        XCTAssertEqual(controller.selectedSubtitle, 6)
        XCTAssertNil(controller.session?.burnInSubtitle)
        XCTAssertEqual(service.resolveCalls.map(\.subtitle), [nil, -1], "asked again with nothing burnt in")
        XCTAssertFalse(service.recorded.contains("sup:3"))
        controller.stop()
    }

    /// Without an extracted copy the server would extract the track first, for minutes: the app
    /// burns it in instead.
    func testPictureSubtitleTheServerHasNotExtractedIsBurnedIn() async {
        let controller = makeController()
        let service = FakeService(item: movie(defaultSubtitle: 3))
        service.serverDefaultBurnIn = 3
        service.nextMethod = .transcode
        controller.start(item: service.item, resume: false, service: service)
        let burned = await eventually { controller.session?.burnInSubtitle == 3 && !controller.isSwitching }
        XCTAssertTrue(burned)
        XCTAssertEqual(service.resolveCalls.map(\.subtitle), [nil, -1, 3])
        XCTAssertEqual(service.recorded.filter { $0.hasPrefix("sup:") }, ["sup:3"])
        XCTAssertEqual(engines.count, 2, "restarted rather than switched")
        XCTAssertTrue(engines[0].switches.isEmpty)
        XCTAssertTrue(engines[0].stopped)
        // Quality switches keep burning it in, without asking for the copy again.
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        _ = await eventually { controller.session?.quality.id == "720p-4" && !controller.isSwitching }
        XCTAssertEqual(service.resolveCalls.last?.subtitle, 3)
        XCTAssertEqual(service.recorded.filter { $0.hasPrefix("sup:") }, ["sup:3"])
        controller.stop()
    }

    /// Changing picture tracks during a transcode needs no new stream when the server has the copy.
    func testPictureSubtitleChangesWithoutANewStream() async throws {
        let (controller, service, engine) = await started(method: .transcode)
        service.sup = try Data(contentsOf: supFixture)
        engine.currentTime = 2
        await engine.send(.state(.playing))
        controller.selectSubtitle(3)
        let drawn = await eventually { controller.subtitleBitmap != nil }
        XCTAssertTrue(drawn)
        XCTAssertEqual(service.resolveCalls.count, 1)
        XCTAssertTrue(engine.switches.isEmpty)
        controller.selectSubtitle(nil)
        let gone = await eventually { controller.subtitleBitmap == nil }
        XCTAssertTrue(gone)
    }

    func testSubtitleSurvivesQualitySwitch() async {
        let (controller, _, engine) = await started(movie(defaultSubtitle: 2))
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        _ = await eventually { controller.session?.quality.id == "720p-4" }
        XCTAssertEqual(controller.selectedSubtitle, 2)
        // After switching to a transcode, cues come from the server.
        let loaded = await eventually { engine.externalCues != nil }
        XCTAssertTrue(loaded)
    }

    // MARK: What follows an episode

    private func episode(_ id: String) -> BaseItem {
        var item = movie()
        item.id = id
        item.type = .episode
        item.seriesId = "s1"
        return item
    }

    private func followingAsked(_ service: FakeService) -> [String] {
        service.recorded.filter { $0.hasPrefix("following:") }
    }

    func testAnEpisodeLearnsWhatFollowsIt() async {
        let controller = makeController()
        let service = FakeService(item: episode("e1"))
        service.nextEpisode = episode("e2")
        // The card that was pressed can be a bare one (a link from the Top Shelf): the server's item is asked about.
        controller.start(item: BaseItem(id: "e1", name: "One", type: .episode), resume: false, service: service)
        XCTAssertNil(controller.upNext, "not before the server has said")
        let found = await eventually { controller.upNext?.id == "e2" }
        XCTAssertTrue(found)
        XCTAssertEqual(followingAsked(service), ["following:e1:s1"])
    }

    func testWhatFollowsIsAskedOncePerTitle() async {
        let controller = makeController()
        let service = FakeService(item: episode("e1"))
        service.nextEpisode = episode("e2")
        controller.start(item: service.item, resume: false, service: service)
        let ready = await eventually { controller.upNext != nil && controller.session != nil }
        XCTAssertTrue(ready)
        controller.retry()
        let again = await eventually { self.engines.count == 2 && controller.session != nil }
        XCTAssertTrue(again, "\(controller.status)")
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(controller.upNext?.id, "e2", "a retry keeps it")
        XCTAssertEqual(followingAsked(service).count, 1, "and does not ask again")
    }

    func testNothingFollowsAFilmOrALastEpisode() async {
        let (controller, service, _) = await started()
        let asked = await eventually { !self.followingAsked(service).isEmpty }
        XCTAssertTrue(asked, "the service is asked: it knows what a film is")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(controller.upNext)
    }

    func testAFailedLookupLeavesNothingNextAndPlaybackAlone() async {
        let controller = makeController()
        let service = FakeService(item: episode("e1"))
        service.nextEpisode = episode("e2")
        service.followingError = URLError(.timedOut)
        controller.start(item: service.item, resume: false, service: service)
        let playing = await eventually { controller.session != nil }
        XCTAssertTrue(playing, "\(controller.status)")
        let asked = await eventually { !self.followingAsked(service).isEmpty }
        XCTAssertTrue(asked)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(controller.upNext)
        if case .failed = controller.status { XCTFail("a failed lookup is not a playback error") }
        XCTAssertNil(controller.switchError)
    }

    func testWhatFollowsIsForgottenWhenAnotherTitleStarts() async {
        let controller = makeController()
        let first = FakeService(item: episode("e1"))
        first.nextEpisode = episode("e2")
        first.followingDelay = 0.3
        controller.start(item: first.item, resume: false, service: first)
        let asked = await eventually { !self.followingAsked(first).isEmpty }
        XCTAssertTrue(asked)
        let film = FakeService(item: movie())
        controller.start(item: film.item, resume: false, service: film)
        XCTAssertNil(controller.upNext)
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(controller.upNext, "the first title's late answer is not shown for the second")
    }

    func testStopForgetsWhatFollowsAndTheNextTitleAsksAgain() async {
        let controller = makeController()
        let service = FakeService(item: episode("e1"))
        service.nextEpisode = episode("e2")
        controller.start(item: service.item, resume: false, service: service)
        let found = await eventually { controller.upNext?.id == "e2" }
        XCTAssertTrue(found)
        controller.stop()
        XCTAssertNil(controller.upNext)
        service.item = episode("e2")
        service.nextEpisode = episode("e3")
        controller.start(item: service.item, resume: false, service: service)
        let next = await eventually { controller.upNext?.id == "e3" }
        XCTAssertTrue(next)
        XCTAssertEqual(followingAsked(service), ["following:e1:s1", "following:e2:s1"])
    }

    func testTheEndKeepsWhatFollows() async {
        let controller = makeController()
        let service = FakeService(item: episode("e1"))
        service.nextEpisode = episode("e2")
        controller.start(item: service.item, resume: false, service: service)
        let found = await eventually { controller.upNext?.id == "e2" && controller.session != nil }
        XCTAssertTrue(found)
        engines.last!.send(.state(.ended))
        XCTAssertEqual(controller.status, .ended)
        XCTAssertEqual(controller.upNext?.id, "e2", "the end screen offers it")
    }

    // MARK: Playing on after the end

    func testPlayAgainAfterTheEndIsANewViewingForTheServer() async {
        let (controller, service, engine) = await started(method: .transcode)
        engine.send(.state(.playing))
        engine.currentTime = 600
        engine.send(.state(.ended))
        let stopped = await eventually { service.recorded.contains("stopped:ps1:600") && service.recorded.contains("endEncoding:ps1") }
        XCTAssertTrue(stopped, "\(service.recorded)")
        let progressBefore = service.progressPositions.count
        controller.togglePlayPause()          // the end screen's Play Again
        let rewound = await eventually { engine.seeks.last == 0 }
        XCTAssertTrue(rewound, "\(engine.seeks)")
        engine.send(.state(.buffering))       // what the engine says after that seek
        engine.send(.state(.playing))
        let restarted = await eventually { service.recorded.filter { $0 == "start:ps1" }.count == 2 }
        XCTAssertTrue(restarted, "the server hears of the new viewing: \(service.recorded)")
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(service.recorded.filter { $0 == "start:ps1" }.count, 2, "once, not for every state the engine goes through")
        XCTAssertFalse(service.progressPositions.dropFirst(progressBefore).contains(600),
                       "no progress report from the end position after the stop: \(service.progressPositions)")
        engine.currentTime = 42
        controller.stop()
        let stoppedAgain = await eventually { service.recorded.contains("stopped:ps1:42") }
        XCTAssertTrue(stoppedAgain, "closing after Play Again says where it stopped: \(service.recorded)")
        let endedAgain = await eventually { service.recorded.filter { $0 == "endEncoding:ps1" }.count == 2 }
        XCTAssertTrue(endedAgain, "and the server's encode is ended again: \(service.recorded)")
    }

    func testASeekBackFromTheEndScreenIsANewViewingToo() async {
        let (controller, service, engine) = await started()
        engine.send(.state(.playing))
        engine.currentTime = 600
        engine.send(.state(.ended))
        let stopped = await eventually { service.recorded.contains("stopped:ps1:600") }
        XCTAssertTrue(stopped)
        await controller.seek(to: 300)
        engine.send(.state(.buffering))
        engine.send(.state(.paused))
        XCTAssertEqual(controller.status, .paused)
        let restarted = await eventually { service.recorded.filter { $0 == "start:ps1" }.count == 2 }
        XCTAssertTrue(restarted, "\(service.recorded)")
        controller.stop()
        let stoppedAgain = await eventually { service.recorded.contains("stopped:ps1:300") }
        XCTAssertTrue(stoppedAgain, "\(service.recorded)")
        XCTAssertEqual(service.recorded.filter { $0.hasPrefix("stopped:") }.count, 2)
    }

    func testTheEndThenCloseStillReportsOneStop() async {
        let (controller, service, engine) = await started()
        engine.send(.state(.playing))
        engine.currentTime = 600
        engine.send(.state(.ended))
        _ = await eventually { service.recorded.contains("stopped:ps1:600") }
        controller.stop()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(service.recorded.filter { $0.hasPrefix("stopped:") }.count, 1)
        XCTAssertEqual(service.recorded.filter { $0 == "start:ps1" }.count, 1)
    }

    // MARK: Skipping an intro

    private func startedWithIntro(delay: TimeInterval = 0) async -> (PlaybackController, FakeService, FakeEngine) {
        let controller = makeController()
        let service = FakeService(item: movie())
        service.segmentList = [MediaSegment(type: .intro, start: 10, end: 70)]
        service.segmentsDelay = delay
        controller.start(item: service.item, resume: false, service: service)
        let ok = await eventually { controller.session != nil }
        XCTAssertTrue(ok, "playback did not start: \(controller.status)")
        engines.last!.send(.state(.playing))
        return (controller, service, engines.last!)
    }

    private func segmentsAsked(_ service: FakeService) -> [String] {
        service.recorded.filter { $0.hasPrefix("segments:") }
    }

    func testASkipIsOfferedInsideTheIntroAndLandsAtItsEnd() async {
        let (controller, service, engine) = await startedWithIntro()
        engine.currentTime = 5
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(controller.skip, "not before the intro")
        engine.currentTime = 12
        let offered = await eventually { controller.skip?.label == "Skip Intro" }
        XCTAssertTrue(offered)
        controller.skipSegment()
        let landed = await eventually { engine.seeks.last == 70 }
        XCTAssertTrue(landed, "\(engine.seeks)")
        let gone = await eventually { controller.skip == nil }
        XCTAssertTrue(gone, "past the intro there is nothing to skip")
        XCTAssertEqual(segmentsAsked(service), ["segments:m1"])
    }

    func testSkipSegmentDoesNothingOutsideASegment() async {
        let (controller, _, engine) = await startedWithIntro()
        engine.currentTime = 200
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(controller.skip)
        controller.skipSegment()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(engine.seeks, [])
    }

    func testNoSkipIsOfferedOnTheEndScreen() async {
        let controller = makeController()
        let service = FakeService(item: movie())
        service.segmentList = [MediaSegment(type: .outro, start: 500, end: 600)]
        controller.start(item: service.item, resume: false, service: service)
        _ = await eventually { controller.session != nil }
        let engine = engines.last!
        engine.send(.state(.playing))
        engine.currentTime = 520
        let offered = await eventually { controller.skip?.label == "Skip Credits" }
        XCTAssertTrue(offered)
        XCTAssertEqual(controller.skip?.target, 599)
        engine.currentTime = 600
        engine.send(.state(.ended))
        let gone = await eventually { controller.skip == nil }
        XCTAssertTrue(gone)
    }

    func testSegmentsAreAskedOncePerTitleAndForgottenAtStop() async {
        let (controller, service, _) = await startedWithIntro()
        let asked = await eventually { !self.segmentsAsked(service).isEmpty }
        XCTAssertTrue(asked)
        controller.retry()
        let again = await eventually { self.engines.count == 2 && controller.session != nil }
        XCTAssertTrue(again, "\(controller.status)")
        engines.last!.send(.state(.playing))
        engines.last!.currentTime = 20
        let offered = await eventually { controller.skip != nil }
        XCTAssertTrue(offered, "a retry keeps the segments")
        XCTAssertEqual(segmentsAsked(service).count, 1, "and does not ask again")
        controller.stop()
        XCTAssertNil(controller.skip)
    }

    func testAServerWithoutSegmentsOffersNothingAndPlaysOn() async {
        let controller = makeController()
        let service = FakeService(item: movie())
        service.segmentList = [MediaSegment(type: .intro, start: 10, end: 70)]
        service.segmentsError = JellyfinError.server(status: 404, message: nil)
        controller.start(item: service.item, resume: false, service: service)
        let ok = await eventually { controller.session != nil }
        XCTAssertTrue(ok, "\(controller.status)")
        engines.last!.send(.state(.playing))
        engines.last!.currentTime = 20
        let asked = await eventually { !self.segmentsAsked(service).isEmpty }
        XCTAssertTrue(asked)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(controller.skip)
        XCTAssertEqual(controller.status, .playing)
    }

    func testAnotherTitlesLateSegmentsAreNotOffered() async {
        let (controller, first, _) = await startedWithIntro(delay: 0.3)
        let asked = await eventually { !self.segmentsAsked(first).isEmpty }
        XCTAssertTrue(asked)
        let second = FakeService(item: movie())
        controller.start(item: second.item, resume: false, service: second)
        let ok = await eventually { self.engines.count == 2 && controller.session != nil }
        XCTAssertTrue(ok)
        engines.last!.send(.state(.playing))
        engines.last!.currentTime = 20
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(controller.skip, "the first title's intro, answered late, is not offered in the second")
    }

    // MARK: Leaving the screen while a title opens, or after it ended

    private func slowToOpen(_ delay: TimeInterval) -> PlaybackController {
        let controller = PlaybackController(engineFactory: { [unowned self] in
            let engine = FakeEngine()
            engine.prepareDelay = delay
            self.engines.append(engine)
            return engine
        }, preferences: prefs, capabilities: PlaybackCapabilities(av1: false))
        controller.progressInterval = 0.2
        return controller
    }

    /// The phone is locked while the film is still opening: it must not start playing with the screen off
    /// (the iPhone app may play sound in the background, so it would).
    func testATitleStillOpeningWhenTheAppLeavesTheScreenOpensPaused() async {
        let controller = slowToOpen(0.3)
        let service = FakeService(item: movie())
        controller.start(item: service.item, resume: false, service: service)
        let opening = await eventually { !self.engines.isEmpty && !self.engines[0].prepared.isEmpty }
        XCTAssertTrue(opening)
        controller.enteredBackground()
        let opened = await eventually { controller.session != nil }
        XCTAssertTrue(opened, "\(controller.status)")
        let engine = engines[0]
        engine.send(.state(.paused))          // what the real engine says once open and not asked to play
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(engine.isPlaying, "nothing plays behind a locked screen")
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.status, .paused)
        XCTAssertTrue(service.recorded.contains("start:ps1"), "the server still hears that it opened: \(service.recorded)")

        controller.returnedToForeground()
        let redrawn = await eventually { engine.seeks.last == 0 }
        XCTAssertTrue(redrawn, "back on screen the frame is drawn, as after any time away: \(engine.seeks)")
        XCTAssertFalse(engine.isPlaying, "and it waits for the user to play")
        controller.play()
        XCTAssertTrue(engine.isPlaying)
    }

    func testLeavingBeforeTheServerWasEvenAskedOpensPausedToo() async {
        let controller = makeController()
        let service = FakeService(item: movie())
        controller.start(item: service.item, resume: false, service: service)
        controller.enteredBackground()        // no engine yet
        let opened = await eventually { controller.session != nil }
        XCTAssertTrue(opened, "\(controller.status)")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(engines[0].isPlaying)
    }

    func testBackOnScreenBeforeItOpenedPlaysAsUsual() async {
        let controller = slowToOpen(0.3)
        let service = FakeService(item: movie())
        controller.start(item: service.item, resume: false, service: service)
        let opening = await eventually { !self.engines.isEmpty && !self.engines[0].prepared.isEmpty }
        XCTAssertTrue(opening)
        controller.enteredBackground()
        controller.returnedToForeground()
        let playing = await eventually { self.engines[0].isPlaying }
        XCTAssertTrue(playing, "it plays as if nothing happened")
        XCTAssertTrue(engines[0].seeks.isEmpty, "there was no frame to redraw")
    }

    func testATitleStartedAfterTimeAwayPlays() async {
        let (controller, _, engine) = await started()
        controller.play()
        controller.enteredBackground()
        XCTAssertFalse(engine.isPlaying)
        // Something starts another title before the player hears it is back on screen (a Top Shelf link).
        let other = FakeService(item: movie())
        controller.start(item: other.item, resume: false, service: other)
        let playing = await eventually { self.engines.count == 2 && self.engines[1].isPlaying }
        XCTAssertTrue(playing, "the earlier time away does not hold a new title back")
        controller.returnedToForeground()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(engines[1].isPlaying)
        XCTAssertTrue(engines[1].seeks.isEmpty, "and nothing of the earlier title is redrawn")
    }

    func testComingBackAfterTheEndLeavesTheStopAsTheLastWord() async {
        let (controller, service, engine) = await started()
        engine.send(.state(.playing))
        engine.currentTime = 600
        engine.send(.state(.ended))
        let stopped = await eventually { service.recorded.contains("stopped:ps1:600") }
        XCTAssertTrue(stopped, "\(service.recorded)")
        try? await Task.sleep(for: .milliseconds(100))
        let before = service.recorded
        controller.enteredBackground()
        controller.returnedToForeground()
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(engine.seeks.isEmpty, "the end screen is up: no seek")
        XCTAssertEqual(service.recorded, before, "no progress and no new start after the stop")
        XCTAssertEqual(controller.status, .ended)
    }

    // MARK: Now Playing

    /// What the Lock Screen, Control Centre and the Mac's Now Playing are told about how fast the clock runs.
    private func nowPlayingRate() -> Double? {
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double
    }

    func testNowPlayingRunsAtTheSpeedTheFilmDoes() async {
        let (controller, _, engine) = await started()
        engine.send(.state(.playing))
        _ = await eventually { controller.isPlaying }
        XCTAssertEqual(nowPlayingRate(), 1)
        // At 1 while the film runs at 2, the Lock Screen's progress falls a minute behind every minute.
        controller.speed = 2
        XCTAssertEqual(nowPlayingRate(), 2, "told at once, not at the next pause")
        controller.speed = 0.75
        XCTAssertEqual(nowPlayingRate(), 0.75)
        controller.pause()
        engine.send(.state(.paused))
        _ = await eventually { !controller.isPlaying }
        XCTAssertEqual(nowPlayingRate(), 0, "paused stands still whatever the speed")
        XCTAssertEqual(controller.speed, 0.75)
    }

    func testTheNextTitleOpeningDoesNotPutTheLastOneBackInNowPlaying() async {
        let (controller, service, engine) = await started()
        engine.send(.state(.playing))
        _ = await eventually { controller.isPlaying }
        XCTAssertNotNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        controller.start(item: movie(), resume: false, service: service)
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo, "resetting the speed told the Lock Screen about the last title again")
    }

    // MARK: From the review of the day's work

    /// A failed stream has reported its stop. Pausing it (the app leaving the screen does) is not a new
    /// viewing for the server: only playing on after the end is.
    func testPausingAFailedStreamReportsNoNewStart() async {
        let (controller, service, engine) = await started()
        engine.send(.state(.playing))
        engine.send(.state(.failed("network lost")))
        let stopped = await eventually { service.recorded.contains { $0.hasPrefix("stopped:") } }
        XCTAssertTrue(stopped, "\(service.recorded)")
        let starts = service.recorded.filter { $0.hasPrefix("start:") }.count
        engine.send(.state(.paused))
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(service.recorded.filter { $0.hasPrefix("start:") }.count, starts, "\(service.recorded)")
        _ = controller
    }

    /// The engine takes the new stream in the moment the player closes: the server has started encoding it,
    /// and nobody is left to watch it.
    func testAStreamThatLandsAsThePlayerClosesIsNotEncodedOn() async {
        let (controller, service, engine) = await started(method: .transcode)
        engine.switchDelay = 0.3
        engine.switchLandsAnyway = true
        controller.selectQuality(QualityPreset.with(id: "720p-4")!)
        let under = await eventually { engine.switches.count == 1 }
        XCTAssertTrue(under)
        controller.stop()
        let ended = await eventually { service.recorded.contains("endEncoding:ps2") }
        XCTAssertTrue(ended, "\(service.recorded)")
    }

    // MARK: A subtitle that cannot be loaded

    func testASubtitleThatCannotBeLoadedSaysSo() async {
        let (controller, service, engine) = await started()
        service.subtitleError = JellyfinError.network("timed out")
        controller.selectSubtitle(4)                      // an external track: its cues come from the server
        let told = await eventually { controller.switchError == "Couldn't load the subtitles." }
        XCTAssertTrue(told, "\(String(describing: controller.switchError))")
        XCTAssertNil(engine.externalCues)
        XCTAssertEqual(controller.selectedSubtitle, 4, "the pick stays, so another try or the next stream loads it")

        service.subtitleError = nil
        controller.selectSubtitle(4)
        XCTAssertNil(controller.switchError, "the message goes with the new try")
        let shown = await eventually { engine.externalCues != nil }
        XCTAssertTrue(shown, "picking it again asks again")
        XCTAssertNil(controller.switchError)
    }

    func testAFailedLoadSaysNothingOnceTheUserPickedOff() async {
        let (controller, service, _) = await started()
        service.subtitleError = JellyfinError.network("timed out")
        service.subtitleDelay = 0.2
        controller.selectSubtitle(4)
        controller.selectSubtitle(nil)                    // Off, before the answer
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(controller.switchError, "nothing failed that the user still wants")
        XCTAssertNil(controller.selectedSubtitle)
    }
}
