import XCTest
@testable import CarSync

final class MP4LayoutTests: XCTestCase {
    private var files: [URL] = []

    override func tearDown() {
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    private func atom(_ type: String, payload: Int) -> Data {
        var data = Data()
        let size = UInt32(8 + payload)
        data.append(contentsOf: [UInt8(size >> 24), UInt8(size >> 16 & 0xff), UInt8(size >> 8 & 0xff), UInt8(size & 0xff)])
        data.append(contentsOf: Array(type.utf8))
        data.append(Data(count: payload))
        return data
    }

    /// An atom with a 64-bit size (size field 1), whose payload isn't written: the reader only
    /// needs the header, so a "large" mdat costs nothing on disk when it is the last atom.
    private func largeAtom(_ type: String, size: UInt64) -> Data {
        var data = Data([0, 0, 0, 1])
        data.append(contentsOf: Array(type.utf8))
        for shift in stride(from: 56, through: 0, by: -8) { data.append(UInt8(size >> UInt64(shift) & 0xff)) }
        return data
    }

    private func file(_ parts: Data...) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mp4layout-\(UUID().uuidString).mp4")
        try parts.reduce(Data(), +).write(to: url)
        files.append(url)
        return url
    }

    func testFaststart() throws {
        let url = try file(atom("ftyp", payload: 16), atom("moov", payload: 100), atom("mdat", payload: 1000))
        XCTAssertEqual(MP4Layout.read(url), .moovFirst)
        XCTAssertTrue(MP4Layout.read(url).isProgressive)
    }

    func testIndexAtTheEnd() throws {
        let url = try file(atom("ftyp", payload: 16), atom("free", payload: 4), atom("mdat", payload: 1000), atom("moov", payload: 100))
        XCTAssertEqual(MP4Layout.read(url), .moovLast)
        XCTAssertFalse(MP4Layout.read(url).isProgressive)
    }

    func testSixtyFourBitMdatThenMoov() throws {
        // A 64-bit mdat whose stated size runs past the end: the moov after it never arrived.
        let url = try file(atom("ftyp", payload: 16), largeAtom("mdat", size: 5_000_000_000))
        XCTAssertEqual(MP4Layout.read(url), .moovLast)

        var mdat = largeAtom("mdat", size: 16 + 32)
        mdat.append(Data(count: 32))
        let complete = try file(atom("ftyp", payload: 16), mdat, atom("moov", payload: 10))
        XCTAssertEqual(MP4Layout.read(complete), .moovLast)
    }

    func testTruncatedBeforeTheIndex() throws {
        let whole = atom("ftyp", payload: 16) + atom("mdat", payload: 1000) + atom("moov", payload: 100)
        let url = try file(whole.prefix(500))
        XCTAssertEqual(MP4Layout.read(url), .moovLast)
    }

    func testOtherContainers() throws {
        // MPEG-TS packets start with the sync byte 0x47; Matroska with its EBML header.
        let ts = try file(Data([0x47, 0x40, 0x00, 0x10]) + Data(count: 184))
        XCTAssertEqual(MP4Layout.read(ts), .notMP4)
        let mkv = try file(Data([0x1a, 0x45, 0xdf, 0xa3, 0x9f, 0x42, 0x86, 0x81, 0x01]) + Data(count: 64))
        XCTAssertEqual(MP4Layout.read(mkv), .notMP4)
        XCTAssertTrue(MP4Layout.read(mkv).isProgressive)
        XCTAssertEqual(MP4Layout.read(URL(fileURLWithPath: "/nonexistent/file.mp4")), .notMP4)
    }
}
