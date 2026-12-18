import Foundation

/// The rest of a file from an offset, as a file of its own. A background upload can only send a
/// whole file, so a resume uploads this remainder (with `Content-Range`).
public enum CarSlice {
    /// Copies `source` from `offset` to the end into `destination`, replacing it. Throws when the
    /// source is shorter than `offset`, or the copy fails (no space).
    public static func make(from source: URL, offset: Int64, to destination: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let size = Int64(try input.seekToEnd())
        guard offset >= 0, offset < size else { throw CocoaError(.fileReadCorruptFile) }
        try input.seek(toOffset: UInt64(offset))
        try? FileManager.default.removeItem(at: destination)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        while true {
            let chunk = try input.read(upToCount: 8 << 20) ?? Data()
            if chunk.isEmpty { break }
            try output.write(contentsOf: chunk)
        }
    }
}
