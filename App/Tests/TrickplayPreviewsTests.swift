import CoreGraphics
import ImageIO
import JellyfinKit
import UniformTypeIdentifiers
import XCTest
@testable import TinyJellyfin

/// Sheets of 2×2 pictures of 4×2 pixels, one every 10 s: a sheet covers 40 s.
let smallTrickplay = TrickplayInfo(width: 4, height: 2, tileWidth: 2, tileHeight: 2, thumbnailCount: 20, interval: 10_000)

/// An 8×4 PNG, the size of one `smallTrickplay` sheet.
func trickplaySheetFixture() throws -> Data {
    let context = CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
}

@MainActor
final class TrickplayPreviewsTests: XCTestCase {
    /// Loads that wait until the test lets each one finish.
    final class Gate {
        var asked: [Int] = []
        var waiting: [CheckedContinuation<Data, Error>] = []
        func load(_ sheet: Int) async throws -> Data {
            asked.append(sheet)
            return try await withCheckedThrowingContinuation { waiting.append($0) }
        }
        func finish(with result: Result<Data, Error>) { waiting.removeFirst().resume(with: result) }
    }

    func testAFastSweepLoadsOnlyWhereThePointerIsNow() async throws {
        let gate = Gate()
        let previews = TrickplayPreviews(info: smallTrickplay, load: gate.load)
        XCTAssertNil(previews.image(at: 5), "sheet 0 is still loading")
        let started = await eventually { gate.waiting.count == 1 }
        XCTAssertTrue(started)
        // The pointer crosses sheets 1, 2 and 3 while sheet 0 is on its way.
        _ = previews.image(at: 45)
        _ = previews.image(at: 85)
        _ = previews.image(at: 125)
        gate.finish(with: .success(try trickplaySheetFixture()))
        let next = await eventually { gate.waiting.count == 1 && gate.asked.count == 2 }
        XCTAssertTrue(next)
        XCTAssertEqual(gate.asked, [0, 3], "sheets passed on the way are never loaded")
        gate.finish(with: .success(try trickplaySheetFixture()))
        let shown = await eventually { previews.image(at: 125) != nil }
        XCTAssertTrue(shown)
    }

    func testThePictureIsOneTileOfItsSheet() async throws {
        let previews = TrickplayPreviews(info: smallTrickplay) { _ in try trickplaySheetFixture() }
        _ = previews.image(at: 35)
        let loaded = await eventually { previews.image(at: 35) != nil }
        XCTAssertTrue(loaded)
        let image = try XCTUnwrap(previews.image(at: 35))
        XCTAssertEqual(image.width, 4)
        XCTAssertEqual(image.height, 2)
    }

    /// A sheet that could not be downloaded is asked for again once `retryAfter` has passed, and not before: the
    /// view asks at every redraw, and a server that is down must not be asked sixty times a second.
    func testAFailedSheetIsAskedForAgainAfterAPauseButNotBefore() async throws {
        let gate = Gate()
        var clock = Date(timeIntervalSince1970: 1_000)
        let previews = TrickplayPreviews(info: smallTrickplay, now: { clock }, load: gate.load)
        _ = previews.image(at: 0)
        _ = await eventually { gate.waiting.count == 1 }
        gate.finish(with: .failure(URLError(.timedOut)))
        _ = await eventually(0.2) { gate.asked.count > 1 }
        clock += TrickplayPreviews.retryAfter - 1
        XCTAssertNil(previews.image(at: 0))
        _ = await eventually(0.2) { gate.asked.count > 1 }
        XCTAssertEqual(gate.asked, [0], "the pause has not passed")
        clock += 2
        XCTAssertNil(previews.image(at: 0), "asked again, and still loading")
        let again = await eventually { gate.waiting.count == 1 && gate.asked == [0, 0] }
        XCTAssertTrue(again, "asked again once the pause has passed: \(gate.asked)")
        gate.finish(with: .success(try trickplaySheetFixture()))
        let shown = await eventually { previews.image(at: 0) != nil }
        XCTAssertTrue(shown, "and its pictures show")
    }

    /// Bytes that arrived and are no picture: downloading them again would fail the same way.
    func testASheetThatDoesNotDecodeIsNotDownloadedAgain() async throws {
        let gate = Gate()
        var clock = Date(timeIntervalSince1970: 1_000)
        let previews = TrickplayPreviews(info: smallTrickplay, now: { clock }, load: gate.load)
        _ = previews.image(at: 0)
        _ = await eventually { gate.waiting.count == 1 }
        gate.finish(with: .success(Data([1, 2, 3])))
        _ = await eventually(0.3) { gate.asked.count > 1 }
        clock += TrickplayPreviews.retryAfter * 4
        XCTAssertNil(previews.image(at: 0))
        _ = await eventually(0.3) { gate.asked.count > 1 }
        XCTAssertEqual(gate.asked, [0])
    }

    func testAFailedSheetIsNotAskedForAgainAtOnceAndOldSheetsAreDecodedFromWhatWasKept() async throws {
        let gate = Gate()
        let previews = TrickplayPreviews(info: smallTrickplay, load: gate.load)
        _ = previews.image(at: 0)
        _ = await eventually { gate.waiting.count == 1 }
        gate.finish(with: .failure(URLError(.notConnectedToInternet)))
        _ = await eventually(0.2) { !gate.waiting.isEmpty || gate.asked.count > 1 }   // nothing should happen
        XCTAssertNil(previews.image(at: 0))
        XCTAssertEqual(gate.asked, [0], "no retry at once")

        // Three sheets go through two decoded slots; the first comes back from its kept file.
        for (time, sheet) in [(45.0, 1), (85, 2), (125, 3)] {
            _ = previews.image(at: time)
            _ = await eventually { gate.waiting.count == 1 }
            gate.finish(with: .success(try trickplaySheetFixture()))
            let shown = await eventually { previews.image(at: time) != nil }
            XCTAssertTrue(shown, "sheet \(sheet)")
        }
        _ = previews.image(at: 45)
        let back = await eventually { previews.image(at: 45) != nil }
        XCTAssertTrue(back)
        XCTAssertEqual(gate.asked, [0, 1, 2, 3], "sheet 1 was decoded again, not downloaded again")
    }

    func testThePlayerLoadsPreviewsForThePlayingSource() async throws {
        var item = movie()
        item.trickplay = ["src": ["4": smallTrickplay]]
        let controller = PlaybackController(engineFactory: { FakeEngine() },
                                            preferences: AppPreferences(defaults: UserDefaults(suiteName: "tp-\(UUID().uuidString)")!),
                                            capabilities: PlaybackCapabilities(av1: false))
        let service = FakeService(item: item)
        controller.start(item: item, resume: false, service: service)
        let ready = await eventually { controller.previews != nil }
        XCTAssertTrue(ready)
        _ = controller.previews?.image(at: 50)
        let loaded = await eventually { controller.previews?.image(at: 50) != nil }
        XCTAssertTrue(loaded)
        XCTAssertEqual(service.recorded.filter { $0.hasPrefix("trickplay") }, ["trickplay:src:4:1"])
        controller.stop()
        XCTAssertNil(controller.previews)
    }

    /// Over the target, but never off either end of the bar.
    func testTheStillSitsOverTheTargetAndStaysOnTheBar() {
        XCTAssertEqual(ScrubPreview.centre(fraction: 0.5, barWidth: 1000, previewWidth: 200), 500)
        XCTAssertEqual(ScrubPreview.centre(fraction: 0.02, barWidth: 1000, previewWidth: 200), 100, "the left end")
        XCTAssertEqual(ScrubPreview.centre(fraction: 1, barWidth: 1000, previewWidth: 200), 900, "the right end")
        XCTAssertEqual(ScrubPreview.centre(fraction: 0.5, barWidth: 150, previewWidth: 200), 100, "a bar narrower than the still")
        XCTAssertEqual(ScrubPreview.height(smallTrickplay, width: 200), 100)
    }

    func testADownloadHasPreviewsAndATitleWithoutTrickplayHasNone() async {
        var item = movie()
        item.trickplay = ["src": ["4": smallTrickplay]]
        let service = FakeService(item: item)
        service.downloaded = true
        XCTAssertNotNil(PlaybackController.previews(for: item, mediaSourceId: "src", service: service))
        XCTAssertNil(PlaybackController.previews(for: movie(), mediaSourceId: "src", service: FakeService(item: movie())))
    }
}
