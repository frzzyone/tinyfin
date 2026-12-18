import XCTest
@testable import CarSync

final class CarNamesTests: XCTestCase {
    let id = "0123456789abcdef0123456789abcdef"

    func testVideoKeepsTheFilesExtension() {
        XCTAssertEqual(CarNames.video(forMediaFile: "media.ts"), "video.ts")
        XCTAssertEqual(CarNames.video(forMediaFile: "media.MKV"), "video.mkv")
        XCTAssertNil(CarNames.video(forMediaFile: "media"))
        XCTAssertNil(CarNames.video(forMediaFile: "media.m k"))
    }

    func testSubtitleNames() {
        XCTAssertEqual(CarNames.subtitle(index: 3, language: "eng", forced: true, isDefault: false, picture: false), "sub.3.eng.forced.srt")
        XCTAssertEqual(CarNames.subtitle(index: 7, language: "vie", forced: true, isDefault: true, picture: true), "sub.7.vie.forced.default.sup")
        XCTAssertEqual(CarNames.subtitle(index: 2, language: nil, forced: false, isDefault: true, picture: false), "sub.2.und.default.srt")
        XCTAssertEqual(CarNames.subtitle(index: 2, language: "", forced: false, isDefault: false, picture: false), "sub.2.und.srt")
        XCTAssertEqual(CarNames.subtitle(index: 2, language: "pt-BR", forced: false, isDefault: false, picture: false), "sub.2.und.srt")
        XCTAssertEqual(CarNames.subtitle(index: 2, language: "FRE", forced: false, isDefault: false, picture: false), "sub.2.fre.srt")
    }

    func testEveryNameMakesAValidPath() {
        let names = [CarNames.poster, CarNames.video(forMediaFile: "media.mp4")!,
                     CarNames.subtitle(index: 12, language: "eng", forced: true, isDefault: true, picture: true)]
        for name in names { XCTAssertEqual(CarNames.path(itemId: id, name: name), "\(id)/\(name)") }
    }

    func testPathRefusesWhatTheCarRefuses() {
        XCTAssertNil(CarNames.path(itemId: "0123456789ABCDEF0123456789ABCDEF", name: "video.ts"), "upper-case id")
        XCTAssertNil(CarNames.path(itemId: "0123456789abcdef", name: "video.ts"), "short id")
        XCTAssertNil(CarNames.path(itemId: "0123456789abcdef0123456789abcdeg", name: "video.ts"), "not hex")
        XCTAssertNil(CarNames.path(itemId: id, name: ".hidden"))
        XCTAssertNil(CarNames.path(itemId: id, name: "video.ts.part"))
        XCTAssertNil(CarNames.path(itemId: id, name: "a/b"))
        XCTAssertNil(CarNames.path(itemId: id, name: String(repeating: "a", count: 65)))
        XCTAssertNotNil(CarNames.path(itemId: id, name: String(repeating: "a", count: 64)))
    }
}
