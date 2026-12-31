import XCTest
@testable import JellyfinKit

final class MediaSegmentsTests: XCTestCase {
    private func segment(_ kind: MediaSegment.Kind, _ start: Double, _ end: Double) -> MediaSegment {
        MediaSegment(type: kind, start: start, end: end)
    }

    func testAnIntroIsOfferedFromItsStartToItsEnd() {
        let offers = SkipRules.offers([segment(.intro, 30, 90)], duration: 1800)
        XCTAssertEqual(offers, [SkipOffer(label: "Skip Intro", start: 30, target: 90)])
    }

    func testRecapsIntrosAndCreditsInOrderAndNothingElse() {
        let offers = SkipRules.offers([segment(.outro, 1700, 1800), segment(.intro, 40, 100), segment(.recap, 0, 40),
                                       segment(.preview, 200, 260), segment(.commercial, 600, 660),
                                       segment(.unknown, 700, 760)], duration: 1800)
        XCTAssertEqual(offers.map(\.label), ["Skip Recap", "Skip Intro", "Skip Credits"])
        XCTAssertEqual(offers.map(\.start), [0, 40, 1700])
        XCTAssertEqual(offers.map(\.target), [40, 100, 1799],
                       "credits that run to the end land a second before it, so the title ends by itself")
    }

    func testCreditsWithASceneAfterThemLandOnTheScene() {
        let offers = SkipRules.offers([segment(.outro, 1600, 1700)], duration: 1800)
        XCTAssertEqual(offers, [SkipOffer(label: "Skip Credits", start: 1600, target: 1700)])
    }

    func testASegmentRunningPastTheEndIsCutThere() {
        let offers = SkipRules.offers([segment(.outro, 1700, 2000)], duration: 1800)
        XCTAssertEqual(offers.map(\.target), [1799])
    }

    func testSegmentsTooShortOrBrokenAreNotOffered() {
        XCTAssertEqual(SkipRules.offers([segment(.intro, 10, 13)], duration: 1800), [], "three seconds: not worth a button")
        XCTAssertEqual(SkipRules.offers([segment(.outro, 1797, 1800)], duration: 1800), [], "nothing left to skip")
        XCTAssertEqual(SkipRules.offers([segment(.intro, 50, 50)], duration: 1800), [])
        XCTAssertEqual(SkipRules.offers([segment(.intro, 90, 30)], duration: 1800), [], "ends before it starts")
        XCTAssertEqual(SkipRules.offers([segment(.intro, 10, 15)], duration: 1800).count, 1, "five seconds is enough")
        XCTAssertEqual(SkipRules.offers([], duration: 1800), [])
    }

    func testWithoutAKnownLengthASegmentIsTakenAsItIs() {
        let offers = SkipRules.offers([segment(.intro, 30, 90), segment(.outro, 1700, 1800)], duration: 0)
        XCTAssertEqual(offers.map(\.target), [90, 1800])
    }

    func testTheOfferAtAPosition() {
        let offers = SkipRules.offers([segment(.recap, 0, 40), segment(.intro, 40, 100)], duration: 1800)
        XCTAssertEqual(SkipRules.offer(at: 0, in: offers)?.label, "Skip Recap")
        XCTAssertEqual(SkipRules.offer(at: 38.9, in: offers)?.label, "Skip Recap")
        XCTAssertNil(SkipRules.offer(at: 39.5, in: offers), "under a second left of the recap, and the intro hasn't begun")
        XCTAssertEqual(SkipRules.offer(at: 40, in: offers)?.label, "Skip Intro")
        XCTAssertEqual(SkipRules.offer(at: 98.9, in: offers)?.target, 100)
        XCTAssertNil(SkipRules.offer(at: 99, in: offers))
        XCTAssertNil(SkipRules.offer(at: 100, in: offers))
        XCTAssertNil(SkipRules.offer(at: 500, in: offers))
        XCTAssertNil(SkipRules.offer(at: 29.9, in: SkipRules.offers([segment(.intro, 30, 90)], duration: 1800)))
        XCTAssertNil(SkipRules.offer(at: 10, in: []))
    }

    func testASavedAnswerReadsBackAsTheSegments() throws {
        // What a download keeps beside the film: the server's answer, as it came.
        let answer = Data(#"{"Items":[{"Id":"a","ItemId":"e1","Type":"Intro","StartTicks":300000000,"EndTicks":900000000}],"TotalRecordCount":1}"#.utf8)
        XCTAssertEqual(try MediaSegment.list(from: answer), [MediaSegment(type: .intro, start: 30, end: 90)])
        XCTAssertEqual(try MediaSegment.list(from: Data(#"{"Items":[]}"#.utf8)), [])
        XCTAssertThrowsError(try MediaSegment.list(from: Data("<html>Not found</html>".utf8)), "an error page is not an answer")
    }
}
