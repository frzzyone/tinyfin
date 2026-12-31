import Foundation

/// A stretch of a title the server knows by kind: its intro, a recap, the credits.
public struct MediaSegment: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case intro = "Intro", recap = "Recap", outro = "Outro", preview = "Preview", commercial = "Commercial"
        case unknown = "Unknown"

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: raw) ?? .unknown
        }
    }

    public var type: Kind
    public var startTicks: Int64
    public var endTicks: Int64

    /// In seconds, from the ticks the server sends.
    public var start: Double { Ticks.seconds(startTicks) }
    public var end: Double { Ticks.seconds(endTicks) }

    public init(type: Kind, start: Double, end: Double) {
        self.type = type
        self.startTicks = Ticks.from(seconds: start)
        self.endTicks = Ticks.from(seconds: end)
    }
}

/// The server's answer for one item's media segments (`GET /MediaSegments/{itemId}`): `{"Items":[…]}`.
struct MediaSegmentsAnswer: Decodable {
    var items: [MediaSegment]
}

extension MediaSegment {
    /// The segments in the server's answer to `GET /MediaSegments/{itemId}`, as a download keeps it.
    /// Throws when the data is not such an answer.
    public static func list(from data: Data) throws -> [MediaSegment] {
        try JSONCoding.decoder.decode(MediaSegmentsAnswer.self, from: data).items
    }
}

/// A skip the player offers while playback is inside a segment.
public struct SkipOffer: Sendable, Equatable {
    public let label: String    // "Skip Intro"
    public let start: Double    // offered from here
    public let target: Double   // pressing it lands here

    public init(label: String, start: Double, target: Double) {
        self.label = label
        self.start = start
        self.target = target
    }
}

public enum SkipRules {
    /// A segment with less than this to skip isn't worth a button.
    public static let shortest: Double = 5

    /// The skips a title offers, by start time. `duration` 0 means the length isn't known.
    public static func offers(_ segments: [MediaSegment], duration: Double) -> [SkipOffer] {
        segments.compactMap { segment in
            let label: String
            switch segment.type {
            case .intro: label = "Skip Intro"
            case .recap: label = "Skip Recap"
            case .outro: label = "Skip Credits"
            case .preview, .commercial, .unknown: return nil
            }
            var target = segment.end
            if duration > 0 { target = min(target, duration - 1) }
            guard target - segment.start >= shortest else { return nil }
            return SkipOffer(label: label, start: segment.start, target: target)
        }
        .sorted { $0.start < $1.start }
    }

    /// The skip on offer at this position, if any.
    public static func offer(at position: Double, in offers: [SkipOffer]) -> SkipOffer? {
        offers.first { position >= $0.start && position < $0.target - 1 }
    }
}
