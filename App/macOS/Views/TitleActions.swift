import JellyfinKit
import Observation
import SwiftUI

/// What the quick look, the right-click menu and the series page do with a title. One place holds
/// the phone's queue, as read last; every write reads it again first.
@MainActor
@Observable
final class TitleActions {
    /// The queue the iPhone takes from (`SendToPhone`).
    private(set) var prefs: [String: String] = [:]
    private(set) var busy = false
    /// Why the last action failed, for the window's alert.
    var error: String?
    // Set by `BrowserView`.
    @ObservationIgnored var client: JellyfinClient?
    @ObservationIgnored var play: (BaseItem, _ resume: Bool) -> Void = { _, _ in }
    /// A series opens its page, anything else plays.
    @ObservationIgnored var open: (BaseItem) -> Void = { _ in }
    @ObservationIgnored var updated: (BaseItem) -> Void = { _ in }

    func refresh() async {
        if let fresh = try? await client?.customPreferences(id: SendToPhone.recordId) { prefs = fresh }
    }

    func mark(_ item: BaseItem, played: Bool) async {
        await run { client in
            var item = item
            item.userData = try await client.markPlayed(item.id, played: played)
            if !played { item.userData?.playbackPositionTicks = 0 }
            self.updated(item)
            if played { await self.unqueueWatched(item) }
        }
    }

    /// Titles queued for the phone and now marked watched come off the queue (the phone would skip
    /// them anyway); ones queued to watch again were watched before and stay.
    func unqueueWatched(_ item: BaseItem) async {
        guard let client, let current = try? await client.customPreferences(id: SendToPhone.recordId) else { return }
        prefs = current
        let items = item.type == .series ? (try? await client.allEpisodes(seriesId: item.id)) ?? [] : [item]
        let off = SendToPhone.watchedSinceQueued(items, prefs: current)
        guard !off.isEmpty else { return }
        let unqueued = SendToPhone.setting(off, queued: false, in: current)
        if (try? await client.setCustomPreferences(unqueued, id: SendToPhone.recordId)) != nil { prefs = unqueued }
    }

    /// Queues a film or an episode, or takes it off; a series queues its next episodes.
    func sendToPhone(_ item: BaseItem, queued: Bool) async {
        await run { client in
            let episodes = item.type == .series ? try await client.allEpisodes(seriesId: item.id) : []
            let current = try await client.customPreferences(id: SendToPhone.recordId)
            let ids = item.type == .series ? SendToPhone.seriesPicks(episodes, prefs: current).map(\.id) : [item.id]
            let changed = SendToPhone.setting(ids, queued: queued, in: current)
            try await client.setCustomPreferences(changed, id: SendToPhone.recordId)
            self.prefs = changed
        }
    }

    private func run(_ work: (JellyfinClient) async throws -> Void) async {
        guard !busy, let client else { return }
        busy = true
        defer { busy = false }
        do { try await work(client) } catch { self.error = describe(error) }
    }
}

/// What a right-click on a title offers, in order.
enum TitleMenuEntry: Equatable {
    case resume, play, startOver, open, quickLook, goToSeries
    case markWatched, markUnwatched
    case sendToPhone, unqueue, onPhone

    static func entries(for item: BaseItem, prefs: [String: String]) -> [[TitleMenuEntry]] {
        let inProgress = item.resumePositionSeconds != nil
        var groups: [[TitleMenuEntry]] = []
        if item.type?.isPlayable == true {
            groups.append((inProgress ? [.resume, .startOver] : [.play]) + [.quickLook])
        } else {
            groups.append([.open])
        }
        if item.type == .episode, item.seriesId != nil { groups.append([.goToSeries]) }
        var state: [TitleMenuEntry] = [item.userData?.played == true ? .markUnwatched : .markWatched]
        if SendToPhone.offers(item, prefs: prefs) {
            state.append(SendToPhone.isOnPhone(item.id, in: prefs) ? .onPhone
                : SendToPhone.isQueued(item.id, in: prefs) ? .unqueue : .sendToPhone)
        } else if SendToPhone.offersSeries(item, prefs: prefs) {
            state.append(.sendToPhone)
        }
        groups.append(state)
        return groups
    }
}

private struct TitleMenu: ViewModifier {
    @Environment(TitleActions.self) private var actions
    @Environment(BrowserModel.self) private var browser
    let item: BaseItem
    let row: [BaseItem]

    func body(content: Content) -> some View {
        content.contextMenu {
            let groups = TitleMenuEntry.entries(for: item, prefs: actions.prefs)
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 { Divider() }
                ForEach(group, id: \.self) { button($0) }
            }
        }
    }

    @ViewBuilder
    private func button(_ entry: TitleMenuEntry) -> some View {
        switch entry {
        case .resume: Button("Resume", systemImage: "play.fill") { actions.play(item, true) }
        case .play: Button("Play", systemImage: "play.fill") { actions.play(item, false) }
        case .startOver: Button("Start Over", systemImage: "arrow.counterclockwise") { actions.play(item, false) }
        case .open: Button("Open", systemImage: "chevron.right") { actions.open(item) }
        case .quickLook: Button("Quick Look", systemImage: "eye") { browser.openQuickLook(item, in: row) }
        case .goToSeries: Button("Go to Series", systemImage: "tv") { if let page = item.seriesPage { browser.open(page) } }
        case .markWatched: Button("Mark as Watched", systemImage: "checkmark.circle") { mark(true) }
        case .markUnwatched: Button("Mark as Unwatched", systemImage: "circle") { mark(false) }
        case .sendToPhone: Button("Download to Phone", systemImage: "iphone") { send(true) }
        case .unqueue: Button("Queued for Phone", systemImage: "checkmark") { send(false) }
        case .onPhone: Button("On Phone", systemImage: "iphone") {}.disabled(true)
        }
    }

    private func mark(_ played: Bool) { Task { await actions.mark(item, played: played) } }
    private func send(_ queued: Bool) { Task { await actions.sendToPhone(item, queued: queued) } }
}

extension BaseItem {
    /// An episode's series, open at its season.
    var seriesPage: BrowserPage? {
        seriesId.map { .series(BaseItem(id: $0, name: seriesName, type: .series), seasonId: seasonId) }
    }
}

extension View {
    func titleMenu(_ item: BaseItem, in row: [BaseItem]) -> some View { modifier(TitleMenu(item: item, row: row)) }
}
