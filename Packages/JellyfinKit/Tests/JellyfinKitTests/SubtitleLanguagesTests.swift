import XCTest
@testable import JellyfinKit

final class SubtitleLanguagesTests: XCTestCase {
    func testCodesFromTheDeviceAndJellyfin() {
        let codes = SubtitleLanguages.codes(preferredLanguages: ["vi-VN", "en-US"], jellyfinPreference: nil)
        XCTAssertTrue(codes.isSuperset(of: ["vi", "vie", "en", "eng"]), "\(codes)")
        let french = SubtitleLanguages.codes(preferredLanguages: ["fr-FR"], jellyfinPreference: "ger")
        XCTAssertTrue(french.isSuperset(of: ["fr", "fra", "fre", "ger", "deu"]), "\(french)")
        XCTAssertFalse(french.contains("eng"))
    }

    func testOnlyTheUsersLanguagesPlusForcedAndDefault() {
        let languages = SubtitleLanguages.codes(preferredLanguages: ["vi-VN", "en"], jellyfinPreference: nil)
        func track(_ language: String?, forced: Bool = false, isDefault: Bool = false) -> MediaStream {
            var stream = MediaStream(type: .subtitle, index: 0, codec: "subrip")
            stream.language = language
            stream.isForced = forced
            stream.isDefault = isDefault
            return stream
        }
        XCTAssertTrue(SubtitleLanguages.keep(track("eng"), languages: languages))
        XCTAssertTrue(SubtitleLanguages.keep(track("VIE"), languages: languages))
        XCTAssertFalse(SubtitleLanguages.keep(track("spa"), languages: languages))
        XCTAssertFalse(SubtitleLanguages.keep(track(nil), languages: languages))
        XCTAssertTrue(SubtitleLanguages.keep(track("jpn", forced: true), languages: languages), "forced lines")
        XCTAssertTrue(SubtitleLanguages.keep(track("spa", isDefault: true), languages: languages))
        XCTAssertTrue(SubtitleLanguages.keep(track("spa"), languages: []), "no list: every track")
    }

    func testHearingImpairedFromTheFlagOrTheTitle() throws {
        func track(_ title: String?, display: String? = nil, flag: Bool? = nil) -> MediaStream {
            var stream = MediaStream(type: .subtitle, index: 0, codec: "subrip")
            stream.title = title
            stream.displayTitle = display
            stream.isHearingImpaired = flag
            return stream
        }
        XCTAssertTrue(track(nil, flag: true).isForHearingImpaired)
        XCTAssertTrue(track("SDH", flag: false).isForHearingImpaired, "Jellyfin sends false when the file doesn't mark it")
        XCTAssertFalse(track("English (Non-SDH)", flag: false).isForHearingImpaired)
        XCTAssertFalse(track("English", flag: false).isForHearingImpaired)
        XCTAssertTrue(track("English SDH").isForHearingImpaired)
        XCTAssertTrue(track(nil, display: "English - CC - SUBRIP").isForHearingImpaired)
        XCTAssertTrue(track("For the Hearing Impaired").isForHearingImpaired)
        XCTAssertFalse(track("Accents").isForHearingImpaired, "cc inside a word doesn't count")
        XCTAssertFalse(track("English").isForHearingImpaired)
        XCTAssertFalse(track(nil).isForHearingImpaired)
        // Jellyfin's JSON key.
        let decoded = try JSONCoding.decoder.decode(MediaStream.self, from: Data(#"{"Type":"Subtitle","Index":3,"IsHearingImpaired":true}"#.utf8))
        XCTAssertEqual(decoded.isHearingImpaired, true)
    }
}
