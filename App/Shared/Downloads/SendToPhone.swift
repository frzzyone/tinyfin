import Foundation
import JellyfinKit

/// Downloads the Mac queues for the iPhone, kept on the user's server as Tinyfin's own custom
/// preferences (`JellyfinClient.customPreferences`): `item.<id>` holds when it was queued, `have.<id>`
/// that the phone holds it (as of its last sync), `phone` that an iPhone of this user has synced. Every read also holds Jellyfin's own entries
/// (`skipForwardLength`, `tvhome`, …); only these keys are read or written back.
///
/// A write replaces the whole set, so each side reads, changes its own keys and writes at once.
/// ponytail: a Mac add and a phone take in the same moment can drop one of them (the Mac then
/// offers Download to phone again); a Jellyfin playlist adds and removes atomically if it matters.
enum SendToPhone {
    static let recordId = "tinyfin-send-to-iphone"
    static let phoneKey = "phone"
    private static let itemPrefix = "item."
    private static let heldPrefix = "have."

    static func hasPhone(_ prefs: [String: String]) -> Bool { prefs[phoneKey] != nil }

    static func isQueued(_ itemId: String, in prefs: [String: String]) -> Bool { prefs[itemPrefix + itemId] != nil }

    /// Downloading or downloaded on the phone: the Mac shows On phone, not a button.
    static func isOnPhone(_ itemId: String, in prefs: [String: String]) -> Bool { prefs[heldPrefix + itemId] != nil }

    static func held(_ prefs: [String: String]) -> Set<String> {
        Set(prefs.keys.filter { $0.hasPrefix(heldPrefix) }.map { String($0.dropFirst(heldPrefix.count)) })
    }

    /// Whether the Mac offers Download to phone: a film or an episode, once an iPhone has synced.
    static func offers(_ item: BaseItem, prefs: [String: String]) -> Bool {
        hasPhone(prefs) && (item.type == .movie || item.type == .episode)
    }

    /// Whether a series (its page and its quick look) offers Download to phone.
    static func offersSeries(_ item: BaseItem, prefs: [String: String]) -> Bool {
        hasPhone(prefs) && item.type == .series
    }

    /// How many episodes a press on a series queues.
    static let seriesBatch = 3

    /// A series' next episodes for the phone, from all its episodes in order: those in progress
    /// first, then the unwatched ones after the last watched episode, then any unwatched one before
    /// it (watched out of order). Only when every episode is watched, the first ones, to watch
    /// again. Never one already queued or on the phone; `count` at most. Specials (season 0) are
    /// left out, as Jellyfin's Next up does (Jellyfin lists them first), unless there is nothing else.
    static func seriesPicks(_ all: [BaseItem], prefs: [String: String], count: Int = seriesBatch) -> [BaseItem] {
        let regular = all.filter { $0.parentIndexNumber != 0 }
        let episodes = regular.isEmpty ? all : regular
        func taken(_ episode: BaseItem) -> Bool { isQueued(episode.id, in: prefs) || isOnPhone(episode.id, in: prefs) }
        func watched(_ episode: BaseItem) -> Bool { episode.userData?.played == true }
        func inProgress(_ episode: BaseItem) -> Bool { !watched(episode) && (episode.userData?.playbackPositionTicks ?? 0) > 0 }
        let afterLastWatched = (episodes.lastIndex(where: watched)).map { $0 + 1 } ?? 0
        let started = episodes.filter(inProgress)
        let after = episodes[afterLastWatched...].filter { !watched($0) && !inProgress($0) }
        let before = episodes[..<afterLastWatched].filter { !watched($0) && !inProgress($0) }
        let unwatched = started + after + before
        let candidates = unwatched.isEmpty ? episodes : unwatched
        return Array(candidates.filter { !taken($0) }.prefix(count))
    }

    /// Which of a series' episodes are queued for the phone: while any are, its button reads
    /// Queued for phone, and pressing it takes them off.
    static func seriesQueued(_ episodes: [BaseItem], prefs: [String: String]) -> [String] {
        episodes.map(\.id).filter { isQueued($0, in: prefs) }
    }

    /// What pressing a series' button writes, from a fresh read: `queue` (Download to phone) queues
    /// the next episodes, otherwise (Queued for phone) its queued ones come off. Nil when the read
    /// already shows the other state (changed elsewhere since the button was drawn): no write.
    static func seriesPress(queue: Bool, episodes: [BaseItem], prefs: [String: String]) -> [String: String]? {
        let queued = seriesQueued(episodes, prefs: prefs)
        if queue {
            return queued.isEmpty ? setting(seriesPicks(episodes, prefs: prefs).map(\.id), queued: true, in: prefs) : nil
        }
        return queued.isEmpty ? nil : setting(queued, queued: false, in: prefs)
    }

    /// When the Mac queued `itemId`, or nil when it isn't queued.
    static func queuedAt(_ itemId: String, in prefs: [String: String]) -> Date? {
        prefs[itemPrefix + itemId].flatMap(ProgressQueue.date)
    }

    /// Watched, at its start, and last played after `date`: marked watched (or finished) since it
    /// was queued or its download began. Not one queued already watched, to watch again, nor one
    /// such being watched again now (Jellyfin keeps it played, with a position).
    static func watched(_ item: BaseItem, since date: Date) -> Bool {
        guard let data = item.userData, data.played == true, (data.playbackPositionTicks ?? 0) == 0,
              let last = data.lastPlayedDate.flatMap(ProgressQueue.date) else { return false }
        return last > date
    }

    /// Of `items`, the queued ones watched since they were queued: they come off the queue.
    static func watchedSinceQueued(_ items: [BaseItem], prefs: [String: String]) -> [String] {
        items.filter { item in queuedAt(item.id, in: prefs).map { watched(item, since: $0) } ?? false }.map(\.id)
    }

    /// Queued item ids, oldest first.
    static func queued(_ prefs: [String: String]) -> [String] {
        prefs.filter { $0.key.hasPrefix(itemPrefix) }
            .sorted { ($0.value, $0.key) < ($1.value, $1.key) }
            .map { String($0.key.dropFirst(itemPrefix.count)) }
    }

    /// What the Mac writes to queue an item or take it back off.
    static func setting(_ itemId: String, queued: Bool, in prefs: [String: String], now: Date = Date()) -> [String: String] {
        setting([itemId], queued: queued, in: prefs, now: now)
    }

    /// The same for several items in one write. They are stamped a second apart, in order, so the
    /// phone takes them in that order (oldest first).
    static func setting(_ itemIds: [String], queued: Bool, in prefs: [String: String], now: Date = Date()) -> [String: String] {
        var result = own(prefs)
        for (offset, id) in itemIds.enumerated() {
            result[itemPrefix + id] = queued ? stamp(now.addingTimeInterval(Double(offset))) : nil
        }
        return result
    }

    /// What the phone writes after a sync: the items it took gone, what it holds, and itself marked.
    static func taking(_ itemIds: some Sequence<String>, holding: Set<String>, from prefs: [String: String],
                       now: Date = Date()) -> [String: String] {
        var result = own(prefs).filter { !$0.key.hasPrefix(heldPrefix) }
        for id in itemIds { result[itemPrefix + id] = nil }
        for id in holding { result[heldPrefix + id] = "1" }
        if result[phoneKey] == nil { result[phoneKey] = stamp(now) }
        return result
    }

    private static func own(_ prefs: [String: String]) -> [String: String] {
        prefs.filter { $0.key == phoneKey || $0.key.hasPrefix(itemPrefix) || $0.key.hasPrefix(heldPrefix) }
    }

    /// UTC to the second, so the text sorts as the time does.
    private static func stamp(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
