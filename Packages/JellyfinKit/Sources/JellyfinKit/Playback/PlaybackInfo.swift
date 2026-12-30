import Foundation

public struct PlaybackInfoRequest: Codable, Sendable, Equatable {
    public var userId: String
    public var maxStreamingBitrate: Int
    public var startTimeTicks: Int64
    public var mediaSourceId: String?
    public var audioStreamIndex: Int?
    public var subtitleStreamIndex: Int?
    public var enableDirectPlay: Bool
    public var enableDirectStream: Bool
    public var enableTranscoding: Bool
    public var allowVideoStreamCopy: Bool
    public var allowAudioStreamCopy: Bool
    public var autoOpenLiveStream: Bool
    public var alwaysBurnInSubtitleWhenTranscoding: Bool
    public var deviceProfile: DeviceProfile
}

/// How the stream reaches the player.
public enum PlayMethod: String, Sendable, Equatable {
    /// The file as-is.
    case directPlay = "DirectPlay"
    /// Video unchanged; container/audio converted by the server.
    case directStream = "DirectStream"
    /// Video re-encoded by the server.
    case transcode = "Transcode"

    public var label: String {
        switch self {
        case .directPlay: return "Direct Play"
        case .directStream: return "Direct Stream"
        case .transcode: return "Transcode"
        }
    }
}

/// A resolved, playable stream for one playback session.
public struct ResolvedStream: Sendable, Equatable {
    public var url: URL
    public var playMethod: PlayMethod
    public var mediaSource: MediaSourceInfo
    public var mediaSourceId: String
    public var playSessionId: String?
    /// Seconds the stream's own timeline is offset from the item timeline (non-zero when the
    /// server starts a transcode part-way into the item).
    public var timelineOffset: Double
    /// The picture subtitle the server draws into this stream, if any. Asked for no subtitle in
    /// particular, the server burns in its default track for the user.
    public var burnedInSubtitle: Int?

    public init(url: URL, playMethod: PlayMethod, mediaSource: MediaSourceInfo, mediaSourceId: String,
                playSessionId: String?, timelineOffset: Double, burnedInSubtitle: Int? = nil) {
        self.url = url
        self.playMethod = playMethod
        self.mediaSource = mediaSource
        self.mediaSourceId = mediaSourceId
        self.playSessionId = playSessionId
        self.timelineOffset = timelineOffset
        self.burnedInSubtitle = burnedInSubtitle
    }

    /// `SubtitleStreamIndex` of a transcoding URL whose `SubtitleMethod` is `Encode`.
    public static func burnedInSubtitle(transcodingUrl: String) -> Int? {
        guard let items = URLComponents(string: transcodingUrl)?.queryItems else { return nil }
        func value(_ name: String) -> String? {
            items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        guard value("SubtitleMethod")?.caseInsensitiveCompare("Encode") == .orderedSame,
              let index = value("SubtitleStreamIndex").flatMap(Int.init), index >= 0 else { return nil }
        return index
    }
}

public enum PlayMethodClassifier {
    /// TranscodeReasons that mean the video itself is re-encoded.
    static let videoReasons: Set<String> = [
        "VideoCodecNotSupported", "VideoProfileNotSupported", "VideoLevelNotSupported",
        "VideoResolutionNotSupported", "VideoBitDepthNotSupported", "VideoFramerateNotSupported",
        "VideoBitrateNotSupported", "VideoRangeTypeNotSupported", "VideoCodecTagNotSupported",
        "RefFramesNotSupported", "AnamorphicVideoNotSupported", "InterlacedVideoNotSupported",
        "ContainerBitrateExceedsLimit", "SubtitleCodecNotSupported", "DirectPlayError",
        "UnknownVideoStreamInfo",
    ]

    /// Classifies a server transcoding URL: Direct Stream when none of its TranscodeReasons
    /// touch the video, otherwise Transcode.
    public static func classify(transcodingUrl: String) -> PlayMethod {
        guard let components = URLComponents(string: transcodingUrl) else { return .transcode }
        let items = components.queryItems ?? []
        if let reasons = items.first(where: { $0.name.caseInsensitiveCompare("TranscodeReasons") == .orderedSame })?.value {
            let list = reasons.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            return list.contains(where: videoReasons.contains) ? .transcode : .directStream
        }
        // No reasons listed: fall back to whether the video codec is copied.
        if let codec = items.first(where: { $0.name.caseInsensitiveCompare("VideoCodec") == .orderedSame })?.value,
           codec.lowercased() == "copy" {
            return .directStream
        }
        return .transcode
    }
}

extension JellyfinClient {
    public func playbackInfo(itemId: String, quality: QualityPreset, capabilities: PlaybackCapabilities,
                             startSeconds: Double, mediaSourceId: String?, subtitleStreamIndex: Int?,
                             audioStreamIndex: Int? = nil) async throws
        -> PlaybackInfoResponse {
        let body = PlaybackInfoRequest(
            userId: try requireUserId(),
            maxStreamingBitrate: quality.maxStreamingBitrate,
            startTimeTicks: Ticks.from(seconds: startSeconds),
            mediaSourceId: mediaSourceId,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex,
            enableDirectPlay: true,
            enableDirectStream: true,
            enableTranscoding: true,
            allowVideoStreamCopy: true,
            allowAudioStreamCopy: true,
            autoOpenLiveStream: true,
            alwaysBurnInSubtitleWhenTranscoding: false,
            deviceProfile: DeviceProfileBuilder.build(capabilities: capabilities, quality: quality)
        )
        return try await post("/Items/\(itemId)/PlaybackInfo", query: ["userId": try requireUserId()], body: body)
    }

    /// Picks the media source and URL the server chose. Throws `noPlayableStream` when the
    /// server offers neither direct play nor a transcoding URL.
    public func resolveStream(itemId: String, response: PlaybackInfoResponse, startSeconds: Double) throws
        -> ResolvedStream {
        if let code = response.errorCode, !code.isEmpty { throw JellyfinError.noPlayableStream(code) }
        guard let source = response.mediaSources.first(where: { $0.supportsDirectPlay == true || $0.transcodingUrl != nil })
            ?? response.mediaSources.first else {
            throw JellyfinError.noPlayableStream(nil)
        }
        let sourceId = source.id ?? itemId
        if source.supportsDirectPlay == true {
            let url = self.url("/Videos/\(itemId)/stream", query: [
                "static": "true", "mediaSourceId": sourceId, "playSessionId": response.playSessionId,
            ])
            return ResolvedStream(url: url, playMethod: .directPlay, mediaSource: source, mediaSourceId: sourceId,
                                  playSessionId: response.playSessionId, timelineOffset: 0)
        }
        guard let transcodingUrl = source.transcodingUrl, let url = resolve(serverRelative: transcodingUrl) else {
            throw JellyfinError.noPlayableStream(nil)
        }
        // Jellyfin HLS playlists cover the whole item from 0, so seeks are in item time, but the
        // packets inside MPEG-TS segments are stamped late (see `hlsSegmentTimestampDelay`).
        // Progressive transcodes started at StartTimeTicks begin their timeline at 0 instead.
        let isHLS = transcodingUrl.contains(".m3u8")
        let mp4Segments = transcodingUrl.range(of: "SegmentContainer=mp4", options: .caseInsensitive) != nil
        let offset = isHLS ? (mp4Segments ? 0 : -Self.hlsSegmentTimestampDelay) : startSeconds
        return ResolvedStream(url: url, playMethod: PlayMethodClassifier.classify(transcodingUrl: transcodingUrl),
                              mediaSource: source, mediaSourceId: sourceId, playSessionId: response.playSessionId,
                              timelineOffset: offset,
                              burnedInSubtitle: ResolvedStream.burnedInSubtitle(transcodingUrl: transcodingUrl))
    }

    /// Seconds by which packets in Jellyfin's MPEG-TS HLS segments are stamped later than the
    /// item time they show. The server runs FFmpeg with `-max_delay 5000000` for every HLS job
    /// (`DynamicHlsController.GetCommandLineArguments`), and FFmpeg's MPEG-TS muxer offsets every
    /// timestamp by twice `max_delay`: the picture at 30 s carries the timestamp 40 s. Jellyfin's
    /// own web player never notices because hls.js maps segments by index, not by timestamp. fMP4
    /// segments are not affected. Verified against Jellyfin 12.2 and reproduced with FFmpeg 9.
    public static let hlsSegmentTimestampDelay: Double = 10

    /// URL for a subtitle track as a file: text converted by the server to SRT, or a picture track
    /// as the `.sup` it extracts.
    public func externalSubtitleURL(itemId: String, mediaSourceId: String, streamIndex: Int,
                                    format: String = "srt") -> URL {
        url("/Videos/\(itemId)/\(mediaSourceId)/Subtitles/\(streamIndex)/0/Stream.\(format)")
    }
}

public enum SubtitleSelection {
    /// The track to select when playback starts: the server's recommendation for the user's
    /// preferences (`DefaultSubtitleStreamIndex`), or nil (Off) when it recommends none.
    public static func defaultTrack(for source: MediaSourceInfo) -> MediaStream? {
        guard let index = source.defaultSubtitleStreamIndex, index >= 0 else { return nil }
        return source.subtitleStreams.first { $0.index == index }
    }

    /// The SDH track to show instead of `track`: same language, neither forced. `track` itself when
    /// it is forced or SDH already, or there is no such track. A text track is never swapped for a
    /// picture one, which a transcode can only show once the server has extracted it.
    public static func preferringSDH(_ track: MediaStream, in source: MediaSourceInfo) -> MediaStream {
        guard track.isForced != true, !track.isForHearingImpaired, let language = track.language, !language.isEmpty,
              !isUndefined(language) else { return track }
        let codes = SubtitleLanguages.codes(preferredLanguages: [], jellyfinPreference: language)
        let sdh = source.subtitleStreams.filter {
            $0.isForHearingImpaired && $0.isForced != true && codes.contains($0.language?.lowercased() ?? "")
        }
        return sdh.first { !$0.isImageSubtitle } ?? (track.isImageSubtitle ? sdh.first : nil) ?? track
    }

    /// The track Jellyfin would pick for `preferences`, worked out without it, for a download
    /// (`MediaStreamSelector.GetDefaultSubtitleStreamIndex` in the server). `isCopy`: a server copy,
    /// whose tracks are all files beside it, so "external" says nothing about the original. The
    /// source's own default stands when the mode isn't known.
    public static func offlineTrack(for source: MediaSourceInfo, preferences: SubtitlePreferences, isCopy: Bool) -> MediaStream? {
        guard let mode = preferences.mode else { return defaultTrack(for: source) }
        let preferred = preferences.language?.lowercased() ?? ""
        let languages = SubtitleLanguages.codes(preferredLanguages: [], jellyfinPreference: preferred)
        func matches(_ stream: MediaStream) -> Bool {
            languages.isEmpty || languages.contains(stream.language?.lowercased() ?? "")
        }
        func isExternal(_ stream: MediaStream) -> Bool { !isCopy && stream.isExternal == true }
        func isForced(_ stream: MediaStream) -> Bool { stream.isForced == true }
        // The server's order, most wanted first; ties keep the file's.
        func rank(_ stream: MediaStream) -> [Int] {
            [isExternal(stream), stream.isDefault == true, !isForced(stream) && matches(stream), matches(stream),
             stream.language?.lowercased() == preferred, isForced(stream) && isUndefined(stream.language), isForced(stream)]
                .map { $0 ? 0 : 1 }
        }
        let sorted = source.subtitleStreams.enumerated()
            .sorted { (rank($0.element) + [$0.offset]).lexicographicallyPrecedes(rank($1.element) + [$1.offset]) }
            .map(\.element)
        func onlyForced() -> MediaStream? {
            sorted.first { isForced($0) && matches($0) } ?? sorted.first { isForced($0) && isUndefined($0.language) }
        }
        switch mode {
        case .off:
            return nil
        case .onlyForced:
            return onlyForced()
        case .always:
            return sorted.first { !isForced($0) && matches($0) } ?? onlyForced()
        case .smart:
            let audio = source.audioStreams.first { $0.index == source.defaultAudioStreamIndex } ?? source.audioStreams.first
            // With no language set the server's list is empty, and contains no audio language either.
            return languages.contains(audio?.language?.lowercased() ?? "") ? onlyForced() : sorted.first(where: matches)
        case .default:
            // A copy no longer knows which tracks were external, which come first here: the pick it
            // came with, made when that was known, stands.
            return (isCopy ? defaultTrack(for: source) : nil)
                ?? sorted.first { isExternal($0) || $0.isDefault == true || isForced($0) }
        }
    }

    private static func isUndefined(_ language: String?) -> Bool {
        ["", "und", "unknown", "undetermined", "mul", "zxx"].contains(language?.lowercased() ?? "")
    }
}

/// The subtitle settings in the user's Jellyfin profile.
public struct SubtitlePreferences: Sendable, Equatable {
    public enum Mode: String, Sendable {
        case `default` = "Default", always = "Always", onlyForced = "OnlyForced", off = "None", smart = "Smart"
    }

    /// An ISO 639-2 code such as "eng"; nil when none is set.
    public var language: String?
    /// nil when the server names none this app knows.
    public var mode: Mode?

    public init(language: String? = nil, mode: Mode? = nil) {
        self.language = language
        self.mode = mode
    }
}
