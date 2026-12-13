import CoreGraphics
import Foundation
import ImageIO
import JellyfinKit

/// Scrub pictures for one playback, cut from the server's trickplay sheets (a sheet is a grid of
/// small stills, about 16 minutes of film at the server's defaults). One sheet loads at a time and
/// the newest request wins: asking for another while one loads only changes which loads next, so a
/// fast sweep across the bar doesn't queue every sheet it crosses.
@MainActor
@Observable
final class TrickplayPreviews {
    let info: TrickplayInfo
    /// Decoded sheets, oldest first. A 320-wide sheet is 23 MB decoded, so few are kept.
    private var decoded: [(sheet: Int, image: CGImage)] = []
    static let keptDecoded = 2
    @ObservationIgnored private let load: @MainActor (Int) async throws -> Data
    /// Every sheet downloaded in this playback (about 1 MB each): going back is a decode, not a download.
    @ObservationIgnored private var files: [Int: Data] = [:]
    @ObservationIgnored private var failed: Set<Int> = []
    @ObservationIgnored private var wanted: Int?
    @ObservationIgnored private var loading = false
    /// Sheets asked of the server, in order.
    @ObservationIgnored private(set) var downloads: [Int] = []

    init(info: TrickplayInfo, load: @escaping @MainActor (Int) async throws -> Data) {
        self.info = info
        self.load = load
    }

    /// The picture for `seconds`, or nil while its sheet loads (views redraw when it arrives) or
    /// when it can't be had.
    func image(at seconds: Double) -> CGImage? {
        let tile = info.tile(at: seconds)
        if let sheet = decoded.first(where: { $0.sheet == tile.sheet }) {
            return sheet.image.cropping(to: CGRect(x: tile.x, y: tile.y, width: info.width, height: info.height))
        }
        if !failed.contains(tile.sheet) {
            wanted = tile.sheet
            loadNext()
        }
        return nil
    }

    private func loadNext() {
        guard !loading, let sheet = wanted else { return }
        wanted = nil
        guard !decoded.contains(where: { $0.sheet == sheet }) else { return }
        loading = true
        Task {
            defer {
                loading = false
                loadNext()
            }
            do {
                let data: Data
                if let file = files[sheet] {
                    data = file
                } else {
                    downloads.append(sheet)
                    data = try await load(sheet)
                    files[sheet] = data
                }
                guard let image = await Self.decode(data) else { failed.insert(sheet); return }
                decoded.append((sheet, image))
                if decoded.count > Self.keptDecoded { decoded.removeFirst() }
            } catch {
                failed.insert(sheet)
            }
        }
    }

    /// Off the main thread: a 3200×1800 JPEG takes a moment.
    nonisolated private static func decode(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
