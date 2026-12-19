import JellyfinKit
import SwiftUI

/// A series: backdrop, title, facts, Resume or Play for the next episode, Mark watched, Download to
/// phone (its next episodes) and the overview, then the season pills and the picked season's
/// episodes. An episode opens the quick look over its season; the still's button plays it.
struct SeriesPage: View {
    @Environment(AppModel.self) private var model
    @Environment(BrowserModel.self) private var browser
    let series: BaseItem
    let onPlay: (BaseItem, Bool) -> Void
    @State private var details: BaseItem?
    @State private var page: SeriesModel?
    @State private var sendNote: String?
    @State private var sendError: String?

    private var shown: BaseItem { details ?? series }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if let page {
                    VStack(alignment: .leading, spacing: 18) {
                        SeasonPills(series: page)
                        EpisodeList(series: page, stillWidth: 240, onOpen: { browser.openQuickLook($0, in: page.episodes) },
                                    onPlay: { onPlay($0, $0.resumePositionSeconds != nil) })
                    }
                    .frame(maxWidth: 980, alignment: .leading)
                    .padding(.horizontal, BrowserStyle.sidePadding)
                }
            }
            .padding(.bottom, 40)
        }
        .navigationTitle(shown.displayName)
        .task {
            guard page == nil, let library = model.library else { return }
            let page = SeriesModel(series: series, service: library)
            self.page = page
            async let item = try? library.item(id: series.id)
            await page.load()
            details = await item ?? details
        }
        // Played, or marked in the quick look: progress, checks and Resume follow.
        .onChange(of: model.player.status) { was, now in
            guard now == .idle || now == .ended, was != .idle else { return }
            Task { await page?.refresh() }
        }
        .onChange(of: browser.quickLook == nil) { _, closed in
            if closed { Task { await page?.refresh() } }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(shown.displayName).font(.system(size: 34, weight: .bold)).foregroundStyle(BrowserStyle.text).lineLimit(2)
            Text(ItemLabels.facts(shown)).font(.system(size: 14)).foregroundStyle(BrowserStyle.dim)
            HStack(spacing: 12) {
                if let page, let next = page.nextUp, let label = page.playLabel {
                    ActionButton(title: label, icon: "play.fill", role: .primary) { onPlay(next, next.resumePositionSeconds != nil) }
                }
                if let page {
                    ActionButton(title: page.watched ? "Mark unwatched" : "Mark watched") { Task { await page.mark(!page.watched) } }
                }
                SendSeriesButton(series: shown, note: $sendNote, error: $sendError)
            }
            if let error = page?.markError ?? sendError {
                Text(error).font(.system(size: 13)).foregroundStyle(.red)
            } else if let sendNote {
                Text(sendNote).font(.system(size: 13)).foregroundStyle(BrowserStyle.dim)
            }
            if let overview = shown.overview, !overview.isEmpty {
                Text(overview).font(.system(size: 15)).lineSpacing(3).lineLimit(4)
                    .foregroundStyle(Color(red: 0xd6 / 255, green: 0xd2 / 255, blue: 0xcb / 255))
                    .frame(maxWidth: 640, alignment: .leading)
            }
        }
        .padding(.horizontal, BrowserStyle.sidePadding)
        .padding(.top, 150)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) {
            ZStack {
                Artwork(url: model.client?.backdropImageURL(for: shown, maxWidth: 1600), title: "", toneID: shown.id)
                LinearGradient(colors: [BrowserStyle.ground.opacity(0.2), BrowserStyle.ground], startPoint: .top, endPoint: .bottom)
            }
            .clipped()
        }
    }
}
