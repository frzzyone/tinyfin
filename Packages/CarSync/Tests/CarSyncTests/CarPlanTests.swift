import Foundation
import XCTest
@testable import CarSync

final class CarPlanTests: XCTestCase {
    let account = CarAccount(serverId: "server", userId: "user")
    let gb: Int64 = 1_000_000_000

    /// A 32-hex id from a short name (its bytes in hex, padded), so tests read as "a", "b".
    func id(_ name: String) -> String {
        let hex = name.utf8.map { String(format: "%02x", $0) }.joined()
        return String((hex + String(repeating: "0", count: 32)).prefix(32))
    }

    func title(_ name: String, rank: Int = 2, video: Int64 = 1_000_000_000, subs: [String] = [], poster: Bool = false) -> CarTitle {
        let itemId = id(name)
        let url = URL(fileURLWithPath: "/phone/\(name)")
        return CarTitle(item: CarCatalogItem(itemId: itemId, kind: .movie, title: name, runtimeMs: 60_000,
                                             video: CarFileRef(name: "video.ts", size: video)),
                        video: CarLocalFile(name: "video.ts", size: video, url: url),
                        subtitles: subs.map { CarLocalFile(name: $0, size: 10, url: url) },
                        poster: poster ? CarLocalFile(name: "poster.jpg", size: 100, url: url) : nil, rank: rank)
    }

    func info(free: Int64 = 100_000_000_000, reserve: Int64 = 5_000_000_000) -> CarInfo {
        CarInfo(name: "Tbox", boxId: id("box"), apiVersion: 1, freeBytes: free, reserveBytes: reserve, paired: true)
    }

    func inCar(_ title: CarTitle, playing: Bool = false) -> [CarFile] {
        [CarFile(path: "\(title.itemId)/video.ts", size: title.video.size, playing: playing)]
            + title.subtitles.map { CarFile(path: "\(title.itemId)/\($0.name)", size: $0.size) }
            + (title.poster.map { [CarFile(path: "\(title.itemId)/\($0.name)", size: $0.size)] } ?? [])
    }

    func plan(_ titles: [CarTitle], car: [CarFile] = [], info: CarInfo? = nil, removals: Set<String> = [],
              wants: [String] = [], queued: [String: Int64] = [:], carAccount: CarAccount? = nil,
              confirmed: Bool = false, replace: Bool = false) -> CarPlan {
        CarPlan.make(.init(titles: titles, carFiles: car, info: info ?? self.info(), removals: removals, wants: wants,
                           queued: queued, account: account, carAccount: carAccount ?? account,
                           removalConfirmed: confirmed, replace: replace))
    }

    /// The videos among the uploads, in order.
    func videos(_ plan: CarPlan) -> [CarUpload] { plan.uploads.filter { $0.path.hasSuffix("/video.ts") } }

    // MARK: Catalog and sending

    func testCatalogListsEveryTitleAndSendsWhatIsMissing() {
        let a = title("a", subs: ["sub.3.eng.srt"], poster: true), b = title("b")
        let result = plan([a, b], car: inCar(b))
        XCTAssertNil(result.stop)
        XCTAssertEqual(result.catalog.items.map(\.itemId), [a.itemId, b.itemId])
        XCTAssertEqual(result.catalog.serverId, "server")
        XCTAssertEqual(result.uploads.map(\.path), ["\(a.itemId)/poster.jpg", "\(a.itemId)/sub.3.eng.srt", "\(a.itemId)/video.ts"],
                       "poster and subtitles just before their video")
        XCTAssertTrue(result.deletes.isEmpty)
    }

    func testAFileOfAnotherSizeIsSentAgain() {
        let a = title("a")
        var car = inCar(a)
        car[0].size = 5
        XCTAssertEqual(videos(plan([a], car: car)).map(\.itemId), [a.itemId])
    }

    func testOrderWantsThenRankThenSmallerFirst() {
        let nextUp = title("1", rank: 0, video: 3 * gb), started = title("2", rank: 1), bigRest = title("3", rank: 2, video: 4 * gb)
        let smallRest = title("4", rank: 2, video: gb / 2), wanted = title("5", rank: 2), wantedNewer = title("6", rank: 2)
        let result = plan([bigRest, smallRest, started, nextUp, wanted, wantedNewer], wants: [wantedNewer.itemId, wanted.itemId])
        XCTAssertEqual(videos(result).map(\.itemId),
                       [wantedNewer, wanted, nextUp, started, smallRest, bigRest].map(\.itemId))
        XCTAssertEqual(result.wantNow, wantedNewer.itemId)
    }

    func testAWantedTitleGoesBeforeEveryOtherTitlesFiles() {
        let first = title("a", rank: 0, subs: ["sub.2.eng.srt"], poster: true)
        let wanted = title("b", rank: 2, subs: ["sub.3.vie.srt"], poster: true)
        let result = plan([first, wanted], wants: [wanted.itemId])
        XCTAssertEqual(result.uploads.map(\.itemId), [wanted.itemId, wanted.itemId, wanted.itemId, first.itemId, first.itemId, first.itemId])
        XCTAssertEqual(result.uploads.prefix(3).map(\.file.name), ["poster.jpg", "sub.3.vie.srt", "video.ts"])
    }

    func testAKeptPartialResumesAndCountsOnlyTheRest() {
        let a = title("a", video: 10 * gb)
        let path = "\(a.itemId)/video.ts"
        let resumed = CarPlan.make(.init(titles: [a], carFiles: [], partials: [CarPartialFile(path: path, received: 8 * gb, total: 10 * gb)],
                                         info: info(free: 8 * gb), account: account, carAccount: account))
        XCTAssertEqual(videos(resumed).first?.offset, 8 * gb)
        XCTAssertTrue(resumed.waitingForSpace.isEmpty, "only the 2 GB still to come must fit")

        let otherTotal = CarPlan.make(.init(titles: [a], carFiles: [], partials: [CarPartialFile(path: path, received: 8 * gb, total: 9 * gb)],
                                            info: info(), account: account, carAccount: account))
        XCTAssertEqual(videos(otherTotal).first?.offset, 0, "a partial of another file starts over")
    }

    func testLargeFilesAreMarked() {
        let a = title("a", video: 20 << 20, subs: ["sub.4.eng.sup"])
        let uploads = plan([a]).uploads
        XCTAssertEqual(uploads.map(\.isLarge), [false, true], "a 10-byte .sup is small, the video large")
        XCTAssertEqual(CarUpload.largeBytes, 16 << 20)
    }

    func testWantAlreadyInTheCarIsNotWanted() {
        let a = title("a"), b = title("b")
        let result = plan([a, b], car: inCar(a), wants: [a.itemId])
        XCTAssertNil(result.wantNow)
        XCTAssertEqual(videos(result).map(\.itemId), [b.itemId])
    }

    func testOnlyWhatFitsAndNothingJumpsAhead() {
        // 12 GB free less a 5 GB reserve: room for 7 GB.
        let titles = (1...5).map { title("\($0)", rank: $0, video: 3 * gb) }
        let result = plan(titles, info: info(free: 12 * gb))
        XCTAssertEqual(videos(result).map(\.itemId), titles.prefix(2).map(\.itemId))
        XCTAssertEqual(result.waitingForSpace, titles.suffix(3).map(\.itemId))
    }

    func testQueuedVideosAreNotQueuedAgainAndCountAgainstSpace() {
        let a = title("a", rank: 0, video: 3 * gb), b = title("b", rank: 1, video: 3 * gb), c = title("c", rank: 2, video: 3 * gb)
        let result = plan([a, b, c], info: info(free: 12 * gb), queued: ["\(a.itemId)/video.ts": 3 * gb])
        XCTAssertEqual(videos(result).map(\.itemId), [b.itemId])
        XCTAssertEqual(result.waitingForSpace, [c.itemId])
    }

    func testDeletesFreeSpaceForThisSync() {
        let old = title("a", video: 4 * gb), new = title("b", video: 4 * gb)
        let result = plan([new], car: inCar(old) + inCar(title("c")) + inCar(title("d")), info: info(free: 6 * gb), removals: [old.itemId])
        XCTAssertEqual(result.deletes, ["\(old.itemId)/video.ts"])
        XCTAssertEqual(videos(result).map(\.itemId), [new.itemId])
    }

    // MARK: Removals

    func testOnlyRemovalsAreDeleted() {
        let kept = title("a"), removed = title("b"), unknown = title("c")
        let result = plan([kept], car: inCar(kept) + inCar(removed) + inCar(unknown) + inCar(title("d")), removals: [removed.itemId])
        XCTAssertEqual(result.deletes, ["\(removed.itemId)/video.ts"])
    }

    func testSignOutRemovesNothing() {
        // Sign-out empties the phone's downloads and leaves no removals.
        let a = title("a"), b = title("b")
        let result = plan([], car: inCar(a) + inCar(b))
        XCTAssertNil(result.stop)
        XCTAssertTrue(result.deletes.isEmpty)
        XCTAssertTrue(result.catalog.items.isEmpty)
    }

    func testPlayingTitleIsRemovedLater() {
        let removed = title("b")
        let result = plan([], car: inCar(removed, playing: true) + inCar(title("c")) + inCar(title("d")), removals: [removed.itemId])
        XCTAssertTrue(result.deletes.isEmpty)
        XCTAssertFalse(result.settledRemovals.contains(removed.itemId))
    }

    func testSettledRemovals() {
        let gone = id("a"), redownloaded = title("b"), pending = title("c")
        let result = plan([redownloaded], car: inCar(pending) + inCar(title("d")) + inCar(title("e")),
                          removals: [gone, redownloaded.itemId, pending.itemId])
        XCTAssertEqual(result.settledRemovals, [gone, redownloaded.itemId])
        XCTAssertEqual(result.deletes, ["\(pending.itemId)/video.ts"])
    }

    func testStaleFilesOfAKeptTitleAreDeleted() {
        let a = title("a", subs: ["sub.3.eng.srt"])
        let car = inCar(a) + [CarFile(path: "\(a.itemId)/sub.3.und.srt", size: 10), CarFile(path: "\(a.itemId)/video.mkv", size: 5)]
        XCTAssertEqual(plan([a], car: car).deletes.sorted(), ["\(a.itemId)/sub.3.und.srt", "\(a.itemId)/video.mkv"])
    }

    // MARK: Guards

    func testAnotherAccountChangesNothing() {
        let other = CarAccount(serverId: "other", userId: "user")
        let a = title("a"), b = title("b")
        let result = plan([a], car: inCar(b), removals: [b.itemId], carAccount: other)
        XCTAssertEqual(result.stop, .accountMismatch(other))
        XCTAssertTrue(result.deletes.isEmpty && result.uploads.isEmpty)
    }

    func testReplaceEmptiesWhatThePhoneDoesntHold() {
        let other = CarAccount(serverId: "other", userId: "user")
        let a = title("a"), b = title("b"), c = title("c")
        let result = plan([a], car: inCar(b) + inCar(c), carAccount: other, replace: true)
        XCTAssertNil(result.stop)
        XCTAssertEqual(result.deletes.sorted(), ["\(b.itemId)/video.ts", "\(c.itemId)/video.ts"].sorted())
        XCTAssertEqual(videos(result).map(\.itemId), [a.itemId])
    }

    func testRemovingMoreThanHalfAsksFirst() {
        let car = (1...10).map { title("\($0)") }
        let removals = Set(car.prefix(6).map(\.itemId))
        let asked = plan(Array(car.suffix(4)), car: car.flatMap { inCar($0) }, removals: removals)
        XCTAssertEqual(asked.stop, .confirmRemoval(count: 6, total: 10))
        XCTAssertTrue(asked.deletes.isEmpty)
        XCTAssertTrue(asked.uploads.isEmpty)

        let confirmed = plan(Array(car.suffix(4)), car: car.flatMap { inCar($0) }, removals: removals, confirmed: true)
        XCTAssertNil(confirmed.stop)
        XCTAssertEqual(confirmed.deletes.count, 6)

        let half = plan(Array(car.suffix(5)), car: car.flatMap { inCar($0) }, removals: Set(car.prefix(5).map(\.itemId)))
        XCTAssertNil(half.stop, "exactly half doesn't ask")
    }

    func testFirstSyncWithANewCarHasNoAccountToCheck() {
        let a = title("a")
        let result = CarPlan.make(.init(titles: [a], carFiles: [], info: info(), account: account, carAccount: nil))
        XCTAssertNil(result.stop)
        XCTAssertEqual(videos(result).count, 1)
    }
}
