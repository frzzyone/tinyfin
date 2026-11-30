import Foundation
import JellyfinKit

/// Downloads the Mac queues for the iPhone, kept on the user's server as Tinyfin's own custom
/// preferences (`JellyfinClient.customPreferences`): `item.<id>` holds when it was queued, `have.<id>`
/// that the phone holds it (as of its last sync), `phone` that an iPhone of this user has synced. Every read also holds Jellyfin's own entries
/// (`skipForwardLength`, `tvhome`, …); only these keys are read or written back.
///
/// A write replaces the whole set, so each side reads, changes its own keys and writes at once.
/// ponytail: a Mac add and a phone take in the same moment can drop one of them (the Mac then
/// offers Download to iPhone again); a Jellyfin playlist adds and removes atomically if it matters.
enum SendToPhone {
    static let recordId = "tinyfin-send-to-iphone"
    static let phoneKey = "phone"
    private static let itemPrefix = "item."
    private static let heldPrefix = "have."

    static func hasPhone(_ prefs: [String: String]) -> Bool { prefs[phoneKey] != nil }

    static func isQueued(_ itemId: String, in prefs: [String: String]) -> Bool { prefs[itemPrefix + itemId] != nil }

    /// Downloading or downloaded on the phone: the Mac shows On iPhone, not a button.
    static func isOnPhone(_ itemId: String, in prefs: [String: String]) -> Bool { prefs[heldPrefix + itemId] != nil }

    static func held(_ prefs: [String: String]) -> Set<String> {
        Set(prefs.keys.filter { $0.hasPrefix(heldPrefix) }.map { String($0.dropFirst(heldPrefix.count)) })
    }

    /// Whether the Mac offers Download to iPhone: a film or an episode, once an iPhone has synced.
    static func offers(_ item: BaseItem, prefs: [String: String]) -> Bool {
        hasPhone(prefs) && (item.type == .movie || item.type == .episode)
    }

    /// Queued item ids, oldest first.
    static func queued(_ prefs: [String: String]) -> [String] {
        prefs.filter { $0.key.hasPrefix(itemPrefix) }
            .sorted { ($0.value, $0.key) < ($1.value, $1.key) }
            .map { String($0.key.dropFirst(itemPrefix.count)) }
    }

    /// What the Mac writes to queue an item or take it back off.
    static func setting(_ itemId: String, queued: Bool, in prefs: [String: String], now: Date = Date()) -> [String: String] {
        var result = own(prefs)
        result[itemPrefix + itemId] = queued ? stamp(now) : nil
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
