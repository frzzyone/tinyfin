import CoreGraphics
import ImageIO
import XCTest
@testable import TinyJellyfin

/// A JPEG of the given pixel size; `orientation` is the EXIF value (1 = as stored, 6 = turn right to show).
func picture(width: Int, height: Int, orientation: Int = 1) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
}

/// Counts what the store asks for, and can fail or be slow.
final class FakePictures: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [URL: [Data?]] = [:]
    private(set) var asked: [URL] = []
    private(set) var decodedOnMain: [Bool] = []

    /// The answers for a URL, in order; the last one repeats.
    func set(_ url: URL, _ data: Data?...) { lock.withLock { answers[url] = data } }

    func fetch(_ url: URL) async -> Data? {
        lock.withLock {
            asked.append(url)
            guard var list = answers[url], !list.isEmpty else { return nil }
            let first = list[0]
            if list.count > 1 { list.removeFirst(); answers[url] = list }
            return first
        }
    }

    func decode(_ data: Data) -> CGImage? {
        lock.withLock { decodedOnMain.append(Thread.isMainThread) }
        return ArtworkStore.decode(data)
    }
}

@MainActor
final class ArtworkStoreTests: XCTestCase {
    let poster = URL(string: "https://example.test/Items/1/Images/Primary?tag=a")!
    let other = URL(string: "https://example.test/Items/2/Images/Primary?tag=b")!
    var pictures: FakePictures!
    var store: ArtworkStore!

    override func setUp() {
        pictures = FakePictures()
        store = ArtworkStore(fetch: pictures.fetch, decode: pictures.decode)
    }

    func testAPictureLoadedOnceIsReadyFromMemory() async {
        pictures.set(poster, picture(width: 30, height: 45))
        XCTAssertNil(store.ready(poster), "nothing before it was loaded")
        let first = await store.load(poster)
        XCTAssertEqual(first?.width, 30)
        XCTAssertEqual(first?.height, 45)
        XCTAssertNotNil(store.ready(poster), "a card coming back draws it in the same frame")
        let second = await store.load(poster)
        XCTAssertNotNil(second)
        XCTAssertEqual(pictures.asked, [poster], "the second load asks nobody")
        XCTAssertEqual(pictures.decodedOnMain.count, 1, "and decodes nothing")
        XCTAssertNil(store.ready(other))
    }

    func testDecodingIsKeptOffTheMainThread() async {
        pictures.set(poster, picture(width: 30, height: 45))
        XCTAssertTrue(Thread.isMainThread, "the test itself asks from the main thread, as a view does")
        _ = await store.load(poster)
        XCTAssertEqual(pictures.decodedOnMain, [false])
    }

    func testAPictureThatFailsIsAskedForAgain() async {
        pictures.set(poster, nil, picture(width: 30, height: 45))
        let first = await store.load(poster)
        XCTAssertNil(first)
        XCTAssertNil(store.ready(poster), "a failure is not remembered")
        let second = await store.load(poster)
        XCTAssertNotNil(second)
        XCTAssertEqual(pictures.asked, [poster, poster])
    }

    func testWhatIsNotAPictureIsNotKept() async {
        pictures.set(poster, Data("<html>502 Bad Gateway</html>".utf8))
        let loaded = await store.load(poster)
        XCTAssertNil(loaded)
        XCTAssertNil(store.ready(poster))
        XCTAssertNil(ArtworkStore.decode(Data()))
    }

    func testAPictureStoredSidewaysIsTurnedUpright() {
        // Stored 40 wide and 20 high, marked "turn right to show": it shows 20 wide and 40 high.
        let image = ArtworkStore.decode(picture(width: 40, height: 20, orientation: 6))
        XCTAssertEqual(image?.width, 20)
        XCTAssertEqual(image?.height, 40)
    }

    func testAHugePictureIsScaledDownKeepingItsShape() {
        let image = ArtworkStore.decode(picture(width: 4096, height: 2048))
        XCTAssertEqual(image?.width, ArtworkStore.maxPixels)
        XCTAssertEqual(image?.height, ArtworkStore.maxPixels / 2)
        let small = ArtworkStore.decode(picture(width: 300, height: 450))
        XCTAssertEqual(small?.width, 300, "a picture under the limit keeps its size")
        XCTAssertEqual(small?.height, 450)
    }

    func testACancelledLoadKeepsNothingHalfDone() async {
        pictures.set(poster, picture(width: 30, height: 45))
        let task = Task { await store.load(poster) }
        task.cancel()
        _ = await task.value
        // Whether it got as far as the picture or not, what is in memory is a whole picture or nothing.
        if let kept = store.ready(poster) { XCTAssertEqual(kept.width, 30) }
    }

    func testCostIsThePictureInMemory() {
        let image = ArtworkStore.decode(picture(width: 300, height: 450))!
        XCTAssertEqual(ArtworkStore.cost(image), image.bytesPerRow * image.height)
        XCTAssertGreaterThanOrEqual(ArtworkStore.cost(image), 300 * 450 * 3)
    }
}
