import Foundation

/// Where an MP4 or MOV keeps its index. A player can start a file that is still arriving only when
/// the index (`moov`) comes before the media (`mdat`): "faststart". Other containers (MPEG-TS,
/// Matroska) don't need this.
public enum MP4Layout: Equatable, Sendable {
    case moovFirst
    /// The index is after the media, or never arrived: the car has to wait for the whole file.
    case moovLast
    case notMP4

    public var isProgressive: Bool { self != .moovLast }

    /// Reads the top-level atoms of the file at `url`; only their 8- or 16-byte headers are read.
    public static func read(_ url: URL) -> MP4Layout {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .notMP4 }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return .notMP4 }
        var offset: UInt64 = 0
        var sawAtom = false
        var sawMdat = false
        while offset + 8 <= end {
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let header = try? handle.read(upToCount: 16), header.count >= 8 else { break }
            let bytes = [UInt8](header)
            var size = UInt64(bytes[0]) << 24 | UInt64(bytes[1]) << 16 | UInt64(bytes[2]) << 8 | UInt64(bytes[3])
            let type = String(decoding: bytes[4..<8], as: UTF8.self)
            guard type.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " ") }) else {
                return sawAtom ? (sawMdat ? .moovLast : .notMP4) : .notMP4
            }
            if !sawAtom && !knownFirstAtoms.contains(type) { return .notMP4 }
            sawAtom = true
            if type == "moov" { return sawMdat ? .moovLast : .moovFirst }
            if type == "mdat" { sawMdat = true }
            if size == 1 {
                guard bytes.count >= 16 else { break }
                size = bytes[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                guard size >= 16 else { break }
            } else if size == 0 {
                break   // runs to the end of the file
            } else if size < 8 {
                break
            }
            offset += size
        }
        return sawMdat ? .moovLast : .notMP4
    }

    /// Atoms an MP4 or QuickTime file starts with.
    private static let knownFirstAtoms: Set<String> = ["ftyp", "moov", "mdat", "wide", "free", "skip", "pnot", "uuid"]
}
