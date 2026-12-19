import Foundation

/// The car box's HTTP contract, version 1 (openspec/changes/car-sync/design.md). JSON is camelCase;
/// fields the box adds later are ignored by `Decodable`. Sizes and times are 64-bit; there are no
/// wall-clock times (the box's clock can read 1970).
public enum CarContract {
    public static let port = 8765
    public static let apiVersion = 1
    /// What the box sends in `error`.
    public static let fullError = "full"
    public static let incompleteError = "incomplete"
    public static let playingError = "playing"
    public static let openAppError = "open_app"
    /// A resume that doesn't match what the box holds; `received` says where to start.
    public static let offsetError = "offset"
    /// A video whose size isn't the catalog's.
    public static let sizeError = "size"
}

/// GET /v1/info. No token needed.
public struct CarInfo: Codable, Equatable, Sendable {
    public var name: String
    public var boxId: String
    public var apiVersion: Int
    public var freeBytes: Int64
    public var reserveBytes: Int64
    public var paired: Bool

    public init(name: String, boxId: String, apiVersion: Int, freeBytes: Int64, reserveBytes: Int64, paired: Bool) {
        self.name = name
        self.boxId = boxId
        self.apiVersion = apiVersion
        self.freeBytes = freeBytes
        self.reserveBytes = reserveBytes
        self.paired = paired
    }
}

/// POST /v1/pair/start → 202.
public struct CarPairStart: Codable, Equatable, Sendable {
    public var expiresInMs: Int64
}

/// POST /v1/pair.
public struct CarPairRequest: Codable, Equatable, Sendable {
    public var code: String
    public var deviceName: String

    public init(code: String, deviceName: String) {
        self.code = code
        self.deviceName = deviceName
    }
}

public struct CarPairResponse: Codable, Equatable, Sendable {
    public var token: String
}

/// One file of a title, as named in the car (`CarNames`).
public struct CarFileRef: Codable, Equatable, Sendable {
    public var name: String
    public var size: Int64

    public init(name: String, size: Int64) {
        self.name = name
        self.size = size
    }
}

public struct CarSubtitleRef: Codable, Equatable, Sendable {
    public var name: String
    public var size: Int64
    public var lang: String
    public var forced: Bool
    public var isDefault: Bool
    /// v1.3, optional: for the hard of hearing. Sent only when true.
    public var sdh: Bool?

    enum CodingKeys: String, CodingKey { case name, size, lang, forced, isDefault = "default", sdh }

    public init(name: String, size: Int64, lang: String, forced: Bool, isDefault: Bool, sdh: Bool = false) {
        self.name = name
        self.size = size
        self.lang = lang
        self.forced = forced
        self.isDefault = isDefault
        self.sdh = sdh ? true : nil
    }
}

/// PUT /v1/catalog: what the phone wants the car to hold, the source of the car's library screen.
public struct CarCatalog: Codable, Equatable, Sendable {
    public var serverId: String
    public var userId: String
    public var items: [CarCatalogItem]

    public init(serverId: String, userId: String, items: [CarCatalogItem]) {
        self.serverId = serverId
        self.userId = userId
        self.items = items
    }
}

public struct CarCatalogItem: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case movie, episode }

    public var itemId: String
    public var kind: Kind
    public var title: String
    public var year: Int?
    public var series: String?
    public var season: Int?
    public var episode: Int?
    public var runtimeMs: Int64
    public var video: CarFileRef
    public var subs: [CarSubtitleRef]
    public var poster: CarFileRef?
    /// False only for an MP4/MOV whose index comes after its media: it can't play while arriving.
    public var progressive: Bool
    public var resumeMs: Int64
    public var played: Bool
    /// v1.3, optional: when the download finished (epoch ms), for "newest first".
    public var addedAt: Int64?
    /// v1.3, optional: when the title was last watched anywhere the phone knows of (epoch ms).
    public var lastPlayedAt: Int64?
    /// v1.3, optional, episodes only: the Jellyfin series id, to group episodes by series.
    public var seriesId: String?
    /// v1.3, optional, episodes only: when any episode of the series was last watched, on any
    /// device, deleted episodes included (epoch ms).
    public var seriesLastPlayedAt: Int64?

    public init(itemId: String, kind: Kind, title: String, year: Int? = nil, series: String? = nil,
                season: Int? = nil, episode: Int? = nil, runtimeMs: Int64, video: CarFileRef,
                subs: [CarSubtitleRef] = [], poster: CarFileRef? = nil, progressive: Bool = true,
                resumeMs: Int64 = 0, played: Bool = false, addedAt: Int64? = nil, lastPlayedAt: Int64? = nil,
                seriesId: String? = nil, seriesLastPlayedAt: Int64? = nil) {
        self.itemId = itemId
        self.kind = kind
        self.title = title
        self.year = year
        self.series = series
        self.season = season
        self.episode = episode
        self.runtimeMs = runtimeMs
        self.video = video
        self.subs = subs
        self.poster = poster
        self.progressive = progressive
        self.resumeMs = resumeMs
        self.played = played
        self.addedAt = addedAt
        self.lastPlayedAt = lastPlayedAt
        self.seriesId = seriesId
        self.seriesLastPlayedAt = seriesLastPlayedAt
    }
}

/// GET /v1/files: finished files, and (v1.2) large uploads cut short that can be resumed.
public struct CarFileList: Codable, Equatable, Sendable {
    public var files: [CarFile]
    public var partial: [CarPartialFile]?

    public init(files: [CarFile], partial: [CarPartialFile]? = nil) {
        self.files = files
        self.partial = partial
    }
}

/// A large upload cut short: `received` of `total` bytes are on the box.
public struct CarPartialFile: Codable, Equatable, Sendable {
    public var path: String
    public var received: Int64
    public var total: Int64

    public init(path: String, received: Int64, total: Int64) {
        self.path = path
        self.received = received
        self.total = total
    }
}

public struct CarFile: Codable, Equatable, Sendable {
    public var path: String
    public var size: Int64
    public var playing: Bool

    public init(path: String, size: Int64, playing: Bool = false) {
        self.path = path
        self.size = size
        self.playing = playing
    }

    /// The Jellyfin item id the file belongs to (its folder).
    public var itemId: String { String(path.prefix { $0 != "/" }) }
}

/// GET /v1/want: titles tapped Play on the car and not complete, newest first.
public struct CarWant: Codable, Equatable, Sendable {
    public var itemIds: [String]
}

/// GET /v1/played.
public struct CarPlayedEvents: Codable, Equatable, Sendable {
    public var events: [CarPlayedEvent]
}

public struct CarPlayedEvent: Codable, Equatable, Sendable {
    public var seq: Int64
    public var itemId: String
    public var positionMs: Int64
    public var durationMs: Int64?
    public var played: Bool

    public init(seq: Int64, itemId: String, positionMs: Int64, durationMs: Int64? = nil, played: Bool) {
        self.seq = seq
        self.itemId = itemId
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.played = played
    }
}

/// POST /v1/played/ack.
public struct CarPlayedAck: Codable, Equatable, Sendable {
    public var upToSeq: Int64
}

/// Every error body: {"error":"<code>","message":"…"}.
public struct CarErrorBody: Codable, Equatable, Sendable {
    public var error: String
    public var message: String?
    /// Sent with `full`.
    public var freeBytes: Int64?
    /// Sent with `offset`.
    public var received: Int64?
    /// Sent with `size`.
    public var expected: Int64?
}
