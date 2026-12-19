import JellyfinKit
import SwiftUI

/// "Download to phone" for a series, in its quick look and on its page: queues the next
/// episodes (`SendToPhone.seriesPicks`; the first ones again when all are watched). Shown once the
/// iPhone has synced. The parent shows `note` ("Queued for phone: S1 E4, …") and `error`.
struct SendSeriesButton: View {
    @Environment(AppModel.self) private var model
    let series: BaseItem
    @Binding var note: String?
    @Binding var error: String?
    @State private var prefs: [String: String]?
    @State private var busy = false
    /// The series shown now: a press still in flight when the quick look moves on writes nothing.
    @State private var current: String?

    var body: some View {
        // A ZStack, not a Group: a Group hands `.task` to its children, and before loading there
        // are none, so the task never ran and the button never appeared.
        ZStack {
            if let prefs, SendToPhone.offersSeries(series, prefs: prefs) {
                ActionButton(title: "Download to phone", icon: "iphone") {
                    Task { await send() }
                }
                .disabled(busy)
            }
        }
        .task(id: series.id) {
            current = series.id
            busy = false
            prefs = nil
            note = nil
            guard let client = model.client, series.type == .series else { return }
            let loaded = (try? await client.customPreferences(id: SendToPhone.recordId)) ?? [:]
            prefs = loaded
        }
    }

    /// Reads the episodes and the queue again just before writing: an episode may have been
    /// watched or marked since the page opened, and the phone may have taken from the queue. The
    /// write always happens; only what it shows is dropped if the quick look has moved on.
    private func send() async {
        guard let client = model.client else { return }
        let id = series.id
        busy = true
        defer { if current == id { busy = false } }
        do {
            async let fresh = client.allEpisodes(seriesId: id)
            let read = try await client.customPreferences(id: SendToPhone.recordId)
            let picks = SendToPhone.seriesPicks(try await fresh, prefs: read)
            guard !picks.isEmpty else {
                if current == id {
                    error = nil
                    prefs = read
                    note = "Every episode is already on your phone or queued."
                }
                return
            }
            let updated = SendToPhone.setting(picks.map(\.id), queued: true, in: read)
            try await client.setCustomPreferences(updated, id: SendToPhone.recordId)
            guard current == id else { return }
            error = nil
            prefs = updated
            note = "Queued for phone: " + picks.map { episode in
                [episode.parentIndexNumber.map { "S\($0)" }, episode.indexNumber.map { "E\($0)" }]
                    .compactMap { $0 }.joined(separator: " ")
            }.joined(separator: ", ")
        } catch {
            guard current == id else { return }
            self.error = describe(error)
        }
    }
}
