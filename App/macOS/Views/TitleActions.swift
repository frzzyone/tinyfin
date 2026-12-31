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
    @ObservationIgnored let marker = Marker()
    @ObservationIgnored var play: (BaseItem, _ resume: Bool) -> Void = { _, _ in }
    /// A series opens its page, anything else plays.
    @ObservationIgnored var open: (BaseItem) -> Void = { _ in }
    @ObservationIgnored var updated: (BaseItem) -> Void = { _ in }
    /// After a mark: Home's Continue watching and Next up follow. The title itself is already on
    /// screen through `marker.show`.
    @ObservationIgnored var progressChanged: () -> Void = {}
    /// The action asked for last. Each waits for the one before: none is dropped, and two don't
    /// write the phone's queue at once.
    @ObservationIgnored private var last: Task<Void, Never>?

    func refresh() async {
        if let fresh = try? await client?.customPreferences(id: SendToPhone.recordId) { prefs = fresh }
    }

    func mark(_ item: BaseItem, played: Bool) async {
        guard let client else { return }
        do {
            let marked = try await marker.mark(item, played: played) { try await client.markPlayed($0, played: $1) }
            progressChanged()
            if played { await run { _ in await self.unqueueWatched(marked) } }
        } catch {
            self.error = describe(error)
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

    private func run(_ work: @escaping @MainActor (JellyfinClient) async throws -> Void) async {
        guard let client else { return }
        let before = last
        let task = Task {
            await before?.value
            busy = true
            defer { busy = false }
            do { try await work(client) } catch { self.error = describe(error) }
        }
        last = task
        await task.value
    }
}

/// What a right-click on a title offers, in order.
enum TitleMenuEntry: Equatable {
    case resume, play, startOver, open, quickLook, goToSeries
    case markWatched, markUnwatched
    case sendToPhone, unqueue, onPhone

    /// `inSeries`: the series whose page is showing, which needs no way to itself.
    static func entries(for item: BaseItem, prefs: [String: String], inSeries: String? = nil) -> [[TitleMenuEntry]] {
        let inProgress = item.resumePositionSeconds != nil
        var groups: [[TitleMenuEntry]] = []
        if item.type?.isPlayable == true {
            groups.append((inProgress ? [.resume, .startOver] : [.play]) + [.quickLook])
        } else {
            groups.append([.open])
        }
        if item.type == .episode, let series = item.seriesId, series != inSeries { groups.append([.goToSeries]) }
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
    let rowID: String?

    func body(content: Content) -> some View {
        content.contextMenu {
            let groups = TitleMenuEntry.entries(for: item, prefs: actions.prefs, inSeries: browser.pages.last?.seriesID)
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 { Divider() }
                ForEach(group, id: \.self) { button($0) }
            }
            .modifier(MenuIcons())
        }
    }

    @ViewBuilder
    private func button(_ entry: TitleMenuEntry) -> some View {
        switch entry {
        case .resume: Button("Resume", systemImage: "play.fill") { actions.play(item, true) }
        case .play: Button("Play", systemImage: "play.fill") { actions.play(item, false) }
        case .startOver: Button("Start Over", systemImage: "arrow.counterclockwise") { actions.play(item, false) }
        case .open: Button("Open", systemImage: "chevron.right") { actions.open(item) }
        case .quickLook: Button("Quick Look", systemImage: "eye") {
                browser.point(at: item, in: row, rowID: rowID)
                browser.openQuickLook(item, in: row)
            }
        case .goToSeries: Button("Go to Series", systemImage: "tv") { if let page = item.seriesPage { browser.open(page) } }
        case .markWatched: Button("Mark as Watched", systemImage: "checkmark.circle") { mark(true) }
        case .markUnwatched: Button("Mark as Unwatched", systemImage: "circle") { mark(false) }
        case .sendToPhone: Button("Download to Phone", systemImage: "iphone") { send(true) }
        // Checked while it waits for the phone; choosing it again takes it off.
        case .unqueue: Toggle("Download to Phone", isOn: Binding(get: { true }, set: { _ in send(false) }))
        case .onPhone: Button("On Phone", systemImage: "iphone") {}.disabled(true)
        }
    }

    private func mark(_ played: Bool) { Task { await actions.mark(item, played: played) } }
    private func send(_ queued: Bool) { Task { await actions.sendToPhone(item, queued: queued) } }
}

/// Menus had no icons before macOS 26.
private struct MenuIcons: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content } else { content.labelStyle(.titleOnly) }
    }
}

extension View {
    /// `rowID`: the keyboard row the card is in, for the outline to follow a quick look opened here.
    func titleMenu(_ item: BaseItem, in row: [BaseItem], rowID: String? = nil) -> some View {
        modifier(TitleMenu(item: item, row: row, rowID: rowID))
    }
}
