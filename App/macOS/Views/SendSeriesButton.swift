import JellyfinKit
import SwiftUI

/// A series' Download to phone, on its page and in its quick look; it behaves like a film's.
/// Download to phone queues the next episodes (`SendToPhone.seriesPicks`) and then reads Queued
/// for phone; pressing that takes them back off the queue. Once the phone has taken them it offers
/// Download to phone again, for the ones after. On phone when every episode is there. Shown once
/// the phone has synced. The parent shows `error`.
struct SendSeriesButton: View {
    @Environment(AppModel.self) private var model
    let series: BaseItem
    @Binding var error: String?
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
                    ActionButton(title: "Queued for phone", icon: "checkmark") { Task { await press() } }
                        .disabled(busy)
                } else if SendToPhone.seriesPicks(episodes, prefs: prefs).isEmpty {
                    ActionButton(title: "On phone", icon: "iphone") {}
                        .disabled(true)
                } else {
                    ActionButton(title: "Download to phone", icon: "iphone") { Task { await press() } }
                        .disabled(busy)
                }
            }
        }
        .task(id: series.id) {
            current = series.id
            busy = false
            prefs = nil
            episodes = nil
            guard let client = model.client, series.type == .series else { return }
            let loaded = (try? await client.customPreferences(id: SendToPhone.recordId)) ?? [:]
            guard SendToPhone.offersSeries(series, prefs: loaded) else { prefs = loaded; return }
            episodes = (try? await client.allEpisodes(seriesId: series.id)) ?? []
            prefs = loaded
            #if DEBUG
            // Check hook: TJ_SEND_TO_IPHONE=1 presses it once (clicks don't reach a background app).
            if ProcessInfo.processInfo.environment["TJ_SEND_TO_IPHONE"] != nil { await press() }
            #endif
        }
    }

    /// Takes the series' queued episodes off the queue if there are any, else queues the next
    /// ones. Reads the episodes and the queue again first (watched since, or taken by the phone).
    /// The write always happens; only what it shows is dropped if the quick look has moved on.
    private func press() async {
        guard let client = model.client else { return }
        let id = series.id
        busy = true
        defer { if current == id { busy = false } }
        do {
            async let fresh = client.allEpisodes(seriesId: id)
            let read = try await client.customPreferences(id: SendToPhone.recordId)
            let all = try await fresh
            let queued = SendToPhone.seriesQueued(all, prefs: read)
            let updated = queued.isEmpty
                ? SendToPhone.setting(SendToPhone.seriesPicks(all, prefs: read).map(\.id), queued: true, in: read)
                : SendToPhone.setting(queued, queued: false, in: read)
            try await client.setCustomPreferences(updated, id: SendToPhone.recordId)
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
