import CarSync
import Foundation
import JellyfinKit

/// The phone's finished downloads as the car box is told about them: the catalog entry and the
/// files, named as in the car. The rank orders sending: each series' next unwatched downloaded
/// episode first, then titles started and not finished, then the rest.
enum CarTitles {
    static func make(_ records: [DownloadRecord], store: DownloadStore,
                     probe: (URL) throws -> (start: Double, duration: Double?)) -> [CarTitle] {
        let done = records.filter(\.isDone)
        let nextUp = nextUnwatchedEpisodes(done)
        return done.compactMap { record in
            title(record, store: store, probe: probe, rank: rank(record, nextUp: nextUp))
        }
    }

    static func title(_ record: DownloadRecord, store: DownloadStore,
                      probe: (URL) throws -> (start: Double, duration: Double?), rank: Int) -> CarTitle? {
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
                                                   forced: stream.isForced == true, isDefault: stream.isDefault == true))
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
            resumeMs: max(0, (item.userData?.playbackPositionTicks ?? 0) / 10_000), played: item.userData?.played == true)
        return CarTitle(item: catalogItem, video: CarLocalFile(name: videoName, size: videoSize, url: videoURL),
                        subtitles: subtitles, poster: poster, rank: rank)
    }

    static func rank(_ record: DownloadRecord, nextUp: Set<String>) -> Int {
        if nextUp.contains(record.id) { return 0 }
        let data = record.item.userData
        if data?.played != true, (data?.playbackPositionTicks ?? 0) > 0 { return 1 }
        return 2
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
