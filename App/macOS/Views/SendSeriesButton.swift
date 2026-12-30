import JellyfinKit
import SwiftUI

/// A series' Download to phone, on its page and in its quick look; it behaves like a film's.
/// Download to Phone queues the next episodes (`SendToPhone.seriesPicks`) and then reads Queued
/// for Phone; pressing that takes them back off the queue. Once the phone has taken them it offers
/// Download to Phone again, for the ones after; On Phone when every one it would pick is there.
/// Shown once the phone has synced, and not when the episodes can't be read.
struct SendSeriesButton: View {
    @Environment(AppModel.self) private var model
    @Environment(TitleActions.self) private var actions
    let series: BaseItem
    /// Bumped by the parent to read the queue again (the series page does when a quick look
    /// closes or playback stops: an episode may have been queued or watched meanwhile).
    var reload = 0
    @State private var prefs: [String: String]?
    @State private var episodes: [BaseItem]?
    @State private var busy = false
    /// Counts finished presses: a load that read the queue before one finished doesn't show its
    /// older state.
    @State private var presses = 0
    /// The series shown now: a press still in flight when the quick look moves on shows nothing.
    @State private var current: String?

    var body: some View {
        // A ZStack, not a Group: a Group hands `.task` to its children, and before loading there
        // are none, so the task never ran and the button never appeared.
        ZStack {
            if let prefs, let episodes, SendToPhone.offersSeries(series, prefs: prefs) {
                if !SendToPhone.seriesQueued(episodes, prefs: prefs).isEmpty {
                    Button("Queued for Phone", systemImage: "checkmark") { Task { await press(queue: false) } }
                        .actionStyle()
                        .disabled(busy)
                } else if SendToPhone.seriesPicks(episodes, prefs: prefs).isEmpty {
                    Button("On Phone", systemImage: "iphone") {}
                        .actionStyle()
                        .disabled(true)
                } else {
                    Button("Download to Phone", systemImage: "iphone") { Task { await press(queue: true) } }
                        .actionStyle()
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
            let pressesBefore = presses
            guard let client = model.client, series.type == .series,
                  let loaded = try? await client.customPreferences(id: SendToPhone.recordId),
                  !Task.isCancelled, current == id else { return }
            guard SendToPhone.offersSeries(series, prefs: loaded) else { prefs = loaded; return }
            // On a failed read (or no episodes) there is no button, rather than a wrong one.
            guard let all = try? await client.allEpisodes(seriesId: id), !all.isEmpty, !Task.isCancelled, current == id,
                  !busy, presses == pressesBefore else { return }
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

    /// Does what the pressed label said (`SendToPhone.seriesPress`), from a fresh read of the
    /// episodes and the queue; if they already show the other state (changed elsewhere since), it
    /// only updates the button. Moving on to another title in the quick look doesn't stop the
    /// write; only the button update is dropped.
    private func press(queue: Bool) async {
        guard let client = model.client else { return }
        let id = series.id
        busy = true
        defer { if current == id { busy = false } }
        do {
            async let fresh = client.allEpisodes(seriesId: id)
            let read = try await client.customPreferences(id: SendToPhone.recordId)
            let all = try await fresh
            var updated = read
            if let write = SendToPhone.seriesPress(queue: queue, episodes: all, prefs: read) {
                try await client.setCustomPreferences(write, id: SendToPhone.recordId)
                updated = write
            }
            presses += 1
            guard current == id else { return }
            episodes = all
            prefs = updated
        } catch {
            guard current == id else { return }
            actions.error = describe(error)
        }
    }
}
