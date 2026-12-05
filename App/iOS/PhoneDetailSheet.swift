import JellyfinKit
import SwiftUI

/// What a title opens into on the phone. A series' sheet is its series page; an episode tapped
/// there opens its details inside the sheet, and Back returns to the series.
struct PhoneDetailSheet: View {
    @Environment(BrowserModel.self) private var browser
    let item: BaseItem
    let onPlay: (BaseItem, Bool) -> Void
    let onUpdate: (BaseItem) -> Void
    @State private var path: [BaseItem] = []

    var body: some View {
        NavigationStack(path: $path) {
            PhoneDetailContent(item: item, onPlay: onPlay, onUpdate: onUpdate, onOpen: { path.append($0) },
                               poppedTo: path.isEmpty)
                // Swipe sideways for the neighbouring title in the row the sheet was opened from;
                // on the root only, so it doesn't fight Back.
                .gesture(DragGesture(minimumDistance: 40).onEnded { drag in
                    guard abs(drag.translation.width) > abs(drag.translation.height) * 1.5 else { return }
                    browser.stepQuickLook(forward: drag.translation.width < 0)
                })
                .navigationDestination(for: BaseItem.self) { episode in
                    PhoneDetailContent(item: episode, onPlay: onPlay, onUpdate: onUpdate, onOpen: { path.append($0) })
                }
        }
        .onChange(of: item.id) { _, _ in path = [] }
    }
}

/// A title's details: backdrop and poster, facts, progress, Resume or Play, Start over, Mark
/// watched, Download, overview. A series shows Resume or Play for its next episode, then its
/// season pills and episodes.
struct PhoneDetailContent: View {
    @Environment(AppModel.self) private var model
    let item: BaseItem
    let onPlay: (BaseItem, Bool) -> Void
    let onUpdate: (BaseItem) -> Void
    let onOpen: (BaseItem) -> Void
    /// The series page is showing again (an episode pushed over it was popped).
    var poppedTo = true
    @State private var details: BaseItem?
    @State private var marking = false
    @State private var markError: String?
    @State private var series: SeriesModel?
    /// Marked here: an episode pushed over its series isn't updated by the row it came from.
    @State private var marked: UserItemData?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var shown: BaseItem {
        var merged = details ?? item
        if details != nil { merged.userData = item.userData ?? merged.userData }
        if let marked { merged.userData = marked }
        return merged
    }
    private var inProgress: Bool { shown.resumePositionSeconds != nil }
    private var playable: Bool { shown.type?.isPlayable ?? false }
    private var offline: Bool { model.reachability.isOffline || !model.downloads.isOnline }
    /// Offline, only a download can play.
    private var canPlay: Bool { !offline || model.downloads.record(shown.id)?.isDone == true }
    /// Offline, a title that isn't on the phone offers nothing to do.
    private var onPhone: Bool { model.downloads.record(shown.id) != nil }
    private var watched: Bool { shown.userData?.played == true }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                VStack(alignment: .leading, spacing: 14) {
                    if inProgress, let pct = shown.userData?.playedPercentage {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressLine(fraction: pct / 100).clipShape(Capsule())
                            if let left = ItemLabels.timeLeft(shown) {
                                Text(left).scaledFont(size: 12.5).foregroundStyle(BrowserStyle.muted)
                            }
                        }
                    }
                    actions
                    if let error = markError ?? series?.markError {
                        Text(error).scaledFont(size: 13).foregroundStyle(.red)
                    }
                    if let overview = shown.overview, !overview.isEmpty {
                        Text(overview).scaledFont(size: 15).lineSpacing(3)
                            .foregroundStyle(Color(red: 0xd6 / 255, green: 0xd2 / 255, blue: 0xcb / 255))
                            .lineLimit(series == nil ? nil : 4)
                    } else if details == nil {
                        ProgressView()
                    }
                    if let series {
                        SeasonPills(series: series).padding(.top, 6)
                        EpisodeList(series: series, onOpen: onOpen,
                                    onPlay: { onPlay($0, $0.resumePositionSeconds != nil) })
                    }
                }
                .padding(.horizontal, PhoneStyle.side)
            }
            .padding(.bottom, 24)
        }
        .background(BrowserStyle.raised)
        .task(id: item.id) {
            details = nil
            markError = nil
            marked = nil
            series = nil
            guard let library = model.library else { return }
            if item.type == .series {
                let page = SeriesModel(series: item, service: library)
                series = page
                async let fetched = try? library.item(id: item.id)
                await page.load()
                details = await fetched
                #if DEBUG
                if ProcessInfo.processInfo.environment["TJ_PHONE_OPEN"] == "series", let first = page.episodes.first { onOpen(first) }
                #endif
            } else {
                details = try? await library.item(id: item.id)
            }
        }
        // Played, or an episode marked and popped: progress, checks and Resume follow.
        .onChange(of: model.player.status) { was, now in
            guard now == .idle || now == .ended, was != .idle else { return }
            Task {
                if let series { await series.refresh() }
                // An episode pushed over its series: its row isn't there to bring the new position.
                else if let fresh = try? await model.library?.item(id: item.id) { details = fresh; marked = fresh.userData }
            }
        }
        .onChange(of: item.userData) { _, _ in marked = nil }
        .onChange(of: poppedTo) { _, back in
            if back { Task { await series?.refresh() } }
        }
    }

    private var header: some View {
        // The facts beside the poster, or under it when the text is too big to share the width.
        (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                                      : AnyLayout(HStackLayout(alignment: .bottom, spacing: 14))) {
            Artwork(url: model.client?.primaryImageURL(for: shown, maxHeight: 300), title: ItemLabels.title(shown), toneID: shown.id)
                .frame(width: 84, height: 126)
                .clipShape(RoundedRectangle(cornerRadius: BrowserStyle.corner))
            VStack(alignment: .leading, spacing: 4) {
                if shown.type == .episode, let series = shown.seriesName {
                    Text(series).scaledFont(size: 13, weight: .medium).foregroundStyle(BrowserStyle.dim)
                }
                Text(shown.displayName).scaledFont(size: 24, weight: .bold).foregroundStyle(BrowserStyle.text)
                Text(ItemLabels.facts(shown)).scaledFont(size: 13).foregroundStyle(BrowserStyle.dim).lineLimit(2)
                if !shown.formatBadges.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(shown.formatBadges, id: \.self) { badge in
                            Text(badge).scaledFont(size: 11, weight: .semibold).foregroundStyle(BrowserStyle.dim)
                                .lineLimit(1).fixedSize()
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(BrowserStyle.line))
                        }
                    }
                }
            }
            .padding(.bottom, 4)
        }
        .padding(.horizontal, PhoneStyle.side)
        // At least the backdrop's height; taller when the text needs it, with the backdrop behind.
        .frame(maxWidth: .infinity, minHeight: 210, alignment: .bottomLeading)
        .background {
            ZStack {
                Artwork(url: model.client?.backdropImageURL(for: shown, maxWidth: 1000), title: "", toneID: shown.id)
                LinearGradient(colors: [BrowserStyle.raised.opacity(0), BrowserStyle.raised], startPoint: .center, endPoint: .bottom)
            }
        }
        .clipped()
    }

    @ViewBuilder
    private var actions: some View {
        if playable {
            if canPlay {
                Button { onPlay(shown, inProgress) } label: {
                    Label(inProgress ? "Resume" : "Play", systemImage: "play.fill")
                        .scaledFont(size: 16, weight: .semibold)
                        .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(BrowserStyle.ground)
                        .background(BrowserStyle.accent, in: Capsule())
                }
            }
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
                if inProgress && canPlay { wide("Start over") { onPlay(shown, false) } }
                if !offline || onPhone {
                    wide(watched ? "Mark unwatched" : "Mark watched") { Task { await mark(!watched) } }
                        .disabled(marking || offline)
                    // Beside Mark watched, or on its own line when Start over is there too.
                    if !inProgress { DownloadControl(item: shown) }
                }
            }
            if inProgress && (!offline || onPhone) { DownloadControl(item: shown) }
        } else if let series {
            // Offline, Resume only for a downloaded episode, and no Mark watched.
            if let next = series.nextUp, let label = series.playLabel,
               !offline || model.downloads.record(next.id)?.isDone == true {
                Button { onPlay(next, next.resumePositionSeconds != nil) } label: {
                    Label(label, systemImage: "play.fill")
                        .scaledFont(size: 16, weight: .semibold)
                        .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(BrowserStyle.ground)
                        .background(BrowserStyle.accent, in: Capsule())
                }
            }
            if !offline {
                wide(series.watched ? "Mark unwatched" : "Mark watched") { Task { await series.mark(!series.watched) } }
            }
        }
    }

    private func wide(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).scaledFont(size: 15).foregroundStyle(BrowserStyle.text)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay(Capsule().stroke(BrowserStyle.line))
        }
    }

    private func mark(_ played: Bool) async {
        guard let client = model.client else { return }
        marking = true
        defer { marking = false }
        do {
            let data = try await client.markPlayed(shown.id, played: played)
            var updated = item
            updated.userData = data
            if !played { updated.userData?.playbackPositionTicks = 0 }
            marked = updated.userData
            onUpdate(updated)
            markError = nil
        } catch {
            markError = describe(error)
        }
    }
}
