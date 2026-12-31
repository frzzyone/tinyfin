import JellyfinKit
import SwiftUI

/// A title's page: backdrop, facts and badges, overview, Resume or Play, Start over, Mark watched.
/// A series adds a season strip and its episodes; an episode opens its own page.
struct TVDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.tvPlay) private var play
    @Environment(\.tvPlaybackEnded) private var playbackEnded
    @Environment(\.tvChanged) private var changed
    let item: BaseItem
    @State private var details: BaseItem?
    @State private var series: SeriesModel?
    @State private var marking = false
    @State private var markError: String?
    /// How many times the title was marked on this page: details asked for before a mark are older than it.
    @State private var markCount = 0
    /// A series' play button arrives after Mark watched, to its left: it takes the focus then, once,
    /// if the focus is still where the page opened (on Mark watched).
    @FocusState private var playFocused: Bool
    @FocusState private var markFocused: Bool
    @State private var playTookFocus = false

    private var showsSeriesPlay: Bool { series?.loaded == true && series?.nextUp != nil && series?.playLabel != nil }

    private var shown: BaseItem { details ?? item }
    private var isSeries: Bool { shown.type == .series }
    private var inProgress: Bool { shown.resumePositionSeconds != nil }
    private var watched: Bool { shown.userData?.played == true }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                ZStack(alignment: .bottomLeading) {
                    TVBackdrop(item: shown).frame(height: isSeries ? 640 : 1000)
                    info.padding(.horizontal, TVStyle.side).padding(.bottom, isSeries ? 20 : 120)
                }
                if let series { episodes(series) }
            }
            .padding(.bottom, 80)
        }
        .ignoresSafeArea(edges: [.top, .horizontal])
        .task(id: playbackEnded) {
            guard let client = model.client else { return }
            if (isSeries || item.type == .series), series == nil {
                // Kept from last time, at once: the series' own details, then its seasons and episodes.
                let kept = model.homeLibrary
                let service: LibraryService = kept.map { $0 as LibraryService } ?? client
                if let kept, let known = try? await kept.saved.item(id: item.id) { details = known }
                let series = SeriesModel(series: item, service: service, saved: kept?.saved)
                self.series = series
                await series.showSaved()
                async let loading: Void = series.load()
                let marks = markCount
                take(try? await service.item(id: item.id), askedAt: marks)
                await loading
                return
            }
            let marks = markCount
            take(try? await client.item(id: item.id), askedAt: marks)
            if isSeries || item.type == .series { await series?.refresh() }
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 20) {
            if shown.type == .episode, let name = shown.seriesName {
                Text(name).font(.system(size: 30, weight: .medium)).foregroundStyle(BrowserStyle.dim)
            }
            Text(shown.displayName)
                .font(.system(size: 80, weight: .bold)).foregroundStyle(BrowserStyle.text)
                .lineLimit(2).minimumScaleFactor(0.6)
            HStack(spacing: 14) {
                Text(ItemLabels.facts(shown)).font(.system(size: 26)).foregroundStyle(BrowserStyle.dim)
                ForEach(shown.formatBadges, id: \.self) { badge in
                    Text(badge).font(.system(size: 20, weight: .semibold)).foregroundStyle(BrowserStyle.dim)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(BrowserStyle.line, lineWidth: 2))
                }
            }
            if let overview = shown.overview, !overview.isEmpty {
                Text(overview).font(.system(size: 26)).lineSpacing(6).lineLimit(4)
                    .foregroundStyle(Color(red: 0xd6 / 255, green: 0xd2 / 255, blue: 0xcb / 255))
            }
            HStack(spacing: 22) { actions }
                .onChange(of: showsSeriesPlay) { _, shows in
                    guard shows, !playTookFocus else { return }
                    playTookFocus = true
                    if markFocused { playFocused = true }
                }
                .buttonBorderShape(.capsule)
                .padding(.top, 10)
            if let markError {
                Text(markError).font(.system(size: 22)).foregroundStyle(.red)
            } else if let next = series?.nextUp {
                Text([next.displayName, ItemLabels.timeLeft(next)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 22)).foregroundStyle(BrowserStyle.muted)
            } else if !isSeries, let left = ItemLabels.timeLeft(shown) {
                Text(left).font(.system(size: 22)).foregroundStyle(BrowserStyle.muted)
            }
        }
        .frame(width: 1000, alignment: .leading)
    }

    @ViewBuilder
    private var actions: some View {
        if isSeries {
            // Not from the kept copy: the next episode may have moved on since.
            if series?.loaded == true, let next = series?.nextUp, let label = series?.playLabel {
                Button { play(next, resume: next.resumePositionSeconds != nil) } label: {
                    Label(label, systemImage: "play.fill")
                }
                .focused($playFocused)
            }
        } else if shown.type?.isPlayable == true {
            Button { play(shown, resume: inProgress) } label: {
                Label(inProgress ? "Resume" : "Play", systemImage: "play.fill")
            }
            if inProgress { Button("Start over") { play(shown, resume: false) } }
        }
        Button(watched ? "Mark unwatched" : "Mark watched") { Task { await mark(!watched) } }
            .disabled(marking)
            .focused($markFocused)
    }

    private func episodes(_ series: SeriesModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = series.error {
                InlineError(message: error) { Task { await series.load() } }
            }
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(series.seasons) { season in
                        TVPill(title: season.displayName, on: season.id == series.season?.id) {
                            Task { await series.select(season) }
                        }
                    }
                }
                .padding(.horizontal, TVStyle.side).padding(.vertical, 12)
            }
            .scrollClipDisabled()
            TVShelf(title: "", items: series.episodes, shape: .still,
                    inSeries: true, overviewLines: 2, scrollTo: series.scrollTarget)
        }
    }

    /// The server's details, unless the title was marked while they were on their way: that answer is older than
    /// the mark, so what the mark says about watching stays.
    private func take(_ fresh: BaseItem?, askedAt marks: Int) {
        guard var fresh else { return }
        if marks != markCount { fresh.userData = shown.userData }
        details = fresh
    }

    private func mark(_ played: Bool) async {
        guard let client = model.client else { return }
        marking = true
        markCount += 1
        defer { marking = false }
        let before = shown
        details = Marker.marked(before, played: played)
        do {
            let data = try await client.markPlayed(before.id, played: played)
            var updated = before
            updated.userData = data
            if !played { updated.userData?.playbackPositionTicks = 0 }
            details = updated
            markError = nil
            changed.report(updated)
            await series?.refresh()
        } catch {
            details = before
            markError = describe(error)
        }
    }
}
