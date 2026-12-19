import JellyfinKit
import SwiftUI

/// A series' Download to phone, on its page and in its quick look; it behaves like a film's.
/// Download to phone queues the next episodes (`SendToPhone.seriesPicks`) and then reads Queued
/// for phone; pressing that takes them back off the queue. Once the phone has taken them it offers
/// Download to phone again, for the ones after; On phone when every one it would pick is there.
/// Shown once the phone has synced, and not when the episodes can't be read. The parent shows
/// `error`.
struct SendSeriesButton: View {
    @Environment(AppModel.self) private var model
    let series: BaseItem
    @Binding var error: String?
    /// Bumped by the parent to read the queue again (the series page does when a quick look
    /// closes or playback stops: an episode may have been queued or watched meanwhile).
    var reload = 0
    @State private var prefs: [String: String]?
    @State private var episodes: [BaseItem]?
    @State private var busy = false
    /// The series shown now: a press still in flight when the quick look moves on shows nothing.
    @State private var current: String?

    var body: some View {
        // A ZStack, not a Group: a Group hands `.task` to its children, and before loading there
        // are none, so the task never ran and the button never appeared.
        ZStack {
            if let prefs, let episodes, SendToPhone.offersSeries(series, prefs: prefs) {
                if !SendToPhone.seriesQueued(episodes, prefs: prefs).isEmpty {
                    ActionButton(title: "Queued for phone", icon: "checkmark") { Task { await press(queue: false) } }
                        .disabled(busy)
                } else if SendToPhone.seriesPicks(episodes, prefs: prefs).isEmpty {
                    ActionButton(title: "On phone", icon: "iphone") {}
                        .disabled(true)
                } else {
                    ActionButton(title: "Download to phone", icon: "iphone") { Task { await press(queue: true) } }
                        .disabled(busy)
                }
            }
        }
        .task(id: Reload(series: series.id, count: reload)) {
            // A new series starts blank; a reload of the same one keeps the button while it reads.
            if current != series.id {
                current = series.id
                busy = false
                prefs = nil
                episodes = nil
            }
            let id = series.id
            guard let client = model.client, series.type == .series,
                  let loaded = try? await client.customPreferences(id: SendToPhone.recordId),
                  !Task.isCancelled, current == id else { return }
            guard SendToPhone.offersSeries(series, prefs: loaded) else { prefs = loaded; return }
            // On a failed read (or no episodes) there is no button, rather than a wrong one.
            guard let all = try? await client.allEpisodes(seriesId: id), !all.isEmpty, !Task.isCancelled, current == id else { return }
            episodes = all
            prefs = loaded
            #if DEBUG
            // Check hook: TJ_SEND_TO_IPHONE=1 presses Download to phone (clicks don't reach a background app).
            if ProcessInfo.processInfo.environment["TJ_SEND_TO_IPHONE"] != nil { await press(queue: true) }
            #endif
        }
    }

    private struct Reload: Equatable {
        let series: String
        let count: Int
    }

    /// Does what the pressed label said: `queue` queues the next episodes, otherwise the series'
    /// queued ones come off. Reads the episodes and the queue again first; if they already show
    /// the other state (changed elsewhere since), it only updates the button. The write always
    /// happens; only what it shows is dropped if the quick look has moved on.
    private func press(queue: Bool) async {
        guard let client = model.client else { return }
        let id = series.id
        busy = true
        defer { if current == id { busy = false } }
        do {
            async let fresh = client.allEpisodes(seriesId: id)
            let read = try await client.customPreferences(id: SendToPhone.recordId)
            let all = try await fresh
            let queued = SendToPhone.seriesQueued(all, prefs: read)
            var updated = read
            if queue, queued.isEmpty {
                updated = SendToPhone.setting(SendToPhone.seriesPicks(all, prefs: read).map(\.id), queued: true, in: read)
                try await client.setCustomPreferences(updated, id: SendToPhone.recordId)
            } else if !queue, !queued.isEmpty {
                updated = SendToPhone.setting(queued, queued: false, in: read)
                try await client.setCustomPreferences(updated, id: SendToPhone.recordId)
            }
            guard current == id else { return }
            error = nil
            episodes = all
            prefs = updated
        } catch {
            guard current == id else { return }
            self.error = describe(error)
        }
    }
}
