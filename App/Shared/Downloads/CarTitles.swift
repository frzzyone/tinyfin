import CarSync
import Foundation
import JellyfinKit

/// The phone's finished downloads as the car box is told about them: the catalog entry and the
/// files, named as in the car, and the order they go in (see `make`).
enum CarTitles {
    /// The phone's finished downloads in sending order (`rank` is the position): titles in
    /// progress (most recently watched first), then each series' next unwatched episode, then the
    /// rest, newest download first. A title tapped Play on the car goes ahead of all of them
    /// (`CarPlan`).
    static func make(_ records: [DownloadRecord], store: DownloadStore,
                     probe: (URL) throws -> (start: Double, duration: Double?),
                     seriesLastPlayed: (String) -> Date? = { _ in nil }) -> [CarTitle] {
        let done = records.filter(\.isDone)
        let nextUp = nextUnwatchedEpisodes(done)
        let ordered = done.sorted { a, b in
            let (ga, gb) = (group(a, nextUp: nextUp), group(b, nextUp: nextUp))
            if ga != gb { return ga < gb }
            // Ties fall back to the id, so the order doesn't change from one sync to the next.
            switch ga {
            case 0:
                let (la, lb) = (lastPlayed(a) ?? .distantPast, lastPlayed(b) ?? .distantPast)
                return la != lb ? la > lb : a.id < b.id
            case 1:
                return (a.item.seriesName ?? "", a.item.parentIndexNumber ?? 0, a.item.indexNumber ?? 0, a.id)
                     < (b.item.seriesName ?? "", b.item.parentIndexNumber ?? 0, b.item.indexNumber ?? 0, b.id)
            default:
                let (fa, fb) = (a.finished ?? a.added, b.finished ?? b.added)
                return fa != fb ? fa > fb : a.id < b.id
            }
        }
        return ordered.enumerated().compactMap { index, record in
            title(record, store: store, probe: probe, rank: index, seriesLastPlayed: seriesLastPlayed)
        }
    }

    /// 0: in progress; 1: a series' next unwatched episode; 2: the rest.
    static func group(_ record: DownloadRecord, nextUp: Set<String>) -> Int {
        let data = record.item.userData
        if data?.played != true, (data?.playbackPositionTicks ?? 0) > 0 { return 0 }
        if nextUp.contains(record.id) { return 1 }
        return 2
    }

    static func lastPlayed(_ record: DownloadRecord) -> Date? {
        guard let text = record.item.userData?.lastPlayedDate else { return nil }
        return ProgressQueue.date(text)
    }

    static func title(_ record: DownloadRecord, store: DownloadStore,
                      probe: (URL) throws -> (start: Double, duration: Double?), rank: Int,
                      seriesLastPlayed: (String) -> Date? = { _ in nil }) -> CarTitle? {
        let item = record.item
        guard CarNames.isItemId(item.id), let videoName = CarNames.video(forMediaFile: record.mediaFile) else { return nil }
        let videoURL = store.file(record.id, record.mediaFile)
        guard let videoSize = size(videoURL) else { return nil }

        var runtimeMs = (item.runTimeTicks ?? 0) / 10_000
        if runtimeMs <= 0, let duration = try? probe(videoURL).duration { runtimeMs = Int64(duration * 1000) }

        var subtitles: [CarLocalFile] = []
        var subtitleRefs: [CarSubtitleRef] = []
        for stream in record.source?.subtitleStreams ?? [] {
            for picture in [false, true] {
                let url = store.file(record.id, LocalPlaybackService.subtitleFile(stream.index, picture: picture))
                guard let bytes = size(url) else { continue }
                let name = CarNames.subtitle(index: stream.index, language: stream.language, forced: stream.isForced == true,
                                             isDefault: stream.isDefault == true, picture: picture)
                subtitles.append(CarLocalFile(name: name, size: bytes, url: url))
                subtitleRefs.append(CarSubtitleRef(name: name, size: bytes, lang: CarNames.language(stream.language),
                                                   forced: stream.isForced == true, isDefault: stream.isDefault == true,
                                                   sdh: stream.isForHearingImpaired))
            }
        }

        let posterURL = store.file(record.id, LocalPlaybackService.posterFile)
        let poster = size(posterURL).map { CarLocalFile(name: CarNames.poster, size: $0, url: posterURL) }
        let ext = videoURL.pathExtension.lowercased()
        let progressive = ["mp4", "m4v", "mov"].contains(ext) ? MP4Layout.read(videoURL).isProgressive : true

        let catalogItem = CarCatalogItem(
            itemId: item.id, kind: item.type == .episode ? .episode : .movie, title: item.name ?? "",
            year: item.productionYear, series: item.seriesName, season: item.parentIndexNumber, episode: item.indexNumber,
            runtimeMs: max(runtimeMs, 0), video: CarFileRef(name: videoName, size: videoSize), subs: subtitleRefs,
            poster: poster.map { CarFileRef(name: $0.name, size: $0.size) }, progressive: progressive,
            resumeMs: max(0, (item.userData?.playbackPositionTicks ?? 0) / 10_000), played: item.userData?.played == true,
            addedAt: Int64(((record.finished ?? record.added).timeIntervalSince1970 * 1000).rounded()),
            lastPlayedAt: lastPlayed(record).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) },
            seriesId: item.type == .episode ? item.seriesId : nil,
            seriesLastPlayedAt: item.type == .episode
                ? item.seriesId.flatMap(seriesLastPlayed).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } : nil)
        return CarTitle(item: catalogItem, video: CarLocalFile(name: videoName, size: videoSize, url: videoURL),
                        subtitles: subtitles, poster: poster, rank: rank)
    }

    /// Each series' first downloaded episode not yet watched, by season and episode.
    static func nextUnwatchedEpisodes(_ records: [DownloadRecord]) -> Set<String> {
        let episodes = records.filter { $0.item.type == .episode && $0.item.userData?.played != true }
        let bySeries = Dictionary(grouping: episodes) { $0.item.seriesId ?? $0.item.seriesName ?? "" }
        return Set(bySeries.values.compactMap { list in
            list.min { ($0.item.parentIndexNumber ?? 0, $0.item.indexNumber ?? 0) < ($1.item.parentIndexNumber ?? 0, $1.item.indexNumber ?? 0) }?.id
        })
    }

    private static func size(_ url: URL) -> Int64? {
        guard let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        return Int64(bytes)
    }
}
