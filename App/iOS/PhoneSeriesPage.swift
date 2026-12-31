import JellyfinKit
import SwiftUI

/// A series: its picture under the status bar, facts, Resume or Play for the next episode, Mark as
/// Watched, overview and links, then a menu of its seasons and the picked one's episodes. An
/// episode opens its sheet over the page; its still plays it.
struct PhoneSeriesPage: View {
    @Environment(AppModel.self) private var model
    @Environment(BrowserModel.self) private var browser
    @Environment(PhoneActions.self) private var actions
    let series: BaseItem
    /// The season to open on, instead of the next episode's.
    var seasonId: String?
    @State private var details: BaseItem?
    @State private var show: SeriesModel?
    @State private var wholeOverview = false
    /// The picture and the name have scrolled away: the bar carries the name and hides what passes under it.
    @State private var pastHeader = false

    private var shown: BaseItem { details ?? series }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                VStack(alignment: .leading, spacing: 14) {
                    if let show { buttons(show) }
                    if let overview = shown.overview, !overview.isEmpty {
                        // A tap shows the rest.
                        Button { withAnimation { wholeOverview.toggle() } } label: {
                            Text(overview).scaledFont(size: 15).lineSpacing(3).foregroundStyle(BrowserStyle.text)
                                .lineLimit(wholeOverview ? nil : 3)
                                .multilineTextAlignment(.leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(wholeOverview ? "" : "Shows all of it")
                    }
                    if !model.isOffline { CreditLines(item: shown, labelSize: 15, spacing: 10) }
                    if let show { seasons(show) } else { ProgressView().frame(maxWidth: .infinity).padding() }
                }
                .padding(.horizontal, PhoneStyle.side)
                .padding(.top, 14)
            }
            .padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: .top)
        .background(BrowserStyle.ground)
        .navigationTitle(shown.displayName)   // the next page's back button
        .navigationBarTitleDisplayMode(.inline)
        // At the top the name is on the page already.
        .toolbar {
            ToolbarItem(placement: .principal) {
                // Empty rather than invisible: under a title the system shades the bar.
                Text(pastHeader ? shown.displayName : "").font(.headline).lineLimit(1).accessibilityHidden(!pastHeader)
            }
        }
        .toolbarBackground(pastHeader ? .visible : .automatic, for: .navigationBar)
        .animation(.easeOut(duration: 0.15), value: pastHeader)
        .refreshable { await show?.refresh() }
        .task {
            guard show == nil, let library = model.library else { return }
            let saved = (library as? CachedLibrary)?.saved
            let show = SeriesModel(series: series, service: library, saved: saved)
            self.show = show
            // What the phone saved last time, at once: the series' own details first (arriving after the
            // episodes they would push them down), then its seasons and episodes.
            if let saved, let kept = try? await saved.item(id: series.id) { details = kept }
            await show.showSaved(seasonId: seasonId)
            async let loading: Void = show.load(seasonId: seasonId)
            // As soon as it is here: arriving after the episodes it would push them down.
            details = await (try? library.item(id: series.id)) ?? details
            await loading
        }
        .onChange(of: actions.season) { _, asked in
            guard let asked, asked.seriesID == series.id, asked.seasonID != show?.season?.id,
                  let season = show?.seasons.first(where: { $0.id == asked.seasonID }) else { return }
            Task { await show?.select(season) }
        }
        // Played, or marked here, in a sheet or on touch and hold: progress, checks and Resume follow.
        .onChange(of: model.player.status) { was, now in
            guard now == .idle || now == .ended, was != .idle else { return }
            Task { await show?.refresh() }
        }
        .onChange(of: browser.lastUpdate) { _, item in if let item { show?.update(item) } }
        .onChange(of: browser.marksSettled) { _, _ in Task { await show?.refresh() } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(shown.displayName).scaledFont(size: 31, weight: .bold).foregroundStyle(BrowserStyle.text).lineLimit(3)
                .accessibilityAddTraits(.isHeader)
            LinkLine(lead: ItemLabels.years(shown) ?? "", links: model.isOffline ? [] : shown.genreLinks).scaledFont(size: 14)
        }
        .padding(.horizontal, PhoneStyle.side)
        // At least the picture's height; taller when the text needs it, with the picture behind.
        .frame(maxWidth: .infinity, minHeight: 330, alignment: .bottomLeading)
        .background { PhonePicture(url: model.client?.backdropImageURL(for: shown, maxWidth: PhoneStyle.pictureWidth),
                                  fallback: model.client?.primaryImageURL(for: shown, maxHeight: 450), item: shown, into: BrowserStyle.ground) }
        .clipped()
        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 120 } action: { pastHeader = $0 }
    }

    @ViewBuilder
    private func buttons(_ show: SeriesModel) -> some View {
        let next = show.nextUp.flatMap { !model.isOffline || model.downloads.record($0.id)?.isDone == true ? $0 : nil }
        if !show.loaded {
            // Their room, until what they say is known.
            Button {} label: { WideLabel(title: " ") }.phoneAction().hidden()
        } else if next != nil || !model.isOffline {
            ActionRow {
                // Offline, Resume only for a downloaded episode, and no marking.
                if let next, let label = show.playLabel {
                    Button { actions.play(next, next.resumePositionSeconds != nil) } label: { WideLabel(title: label, icon: "play.fill", primary: true) }
                        .phoneAction(primary: true)
                }
                if !model.isOffline {
                    Button { Task { await mark(show, !show.watched) } } label: { WideLabel(title: show.watched ? "Mark as Unwatched" : "Mark as Watched") }
                        .phoneAction()
                }
            }
        }
    }

    @ViewBuilder
    private func seasons(_ show: SeriesModel) -> some View {
        if show.seasons.count == 1 {
            Text(show.seasons[0].displayName).scaledFont(size: 19, weight: .semibold).foregroundStyle(BrowserStyle.text).padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
        } else if !show.seasons.isEmpty {
            ChoiceMenu(label: "Season",
                       options: show.seasons.map { .init(value: $0.id, title: $0.displayName, note: $0.userData?.played == true ? "Watched" : nil) },
                       selected: show.season?.id) { id in
                if let season = show.seasons.first(where: { $0.id == id }) { Task { await show.select(season) } }
            }
            .padding(.top, 6)
        }
        EpisodeList(series: show, onOpen: { browser.openQuickLook($0, in: show.episodes) },
                    onPlay: { actions.play($0, $0.resumePositionSeconds != nil) })
    }

    private func mark(_ show: SeriesModel, _ played: Bool) async {
        await show.mark(played)
        if let error = show.markError { actions.error = error; return }
        // Home and the grid under this page show it too.
        if let fresh = try? await model.library?.item(id: series.id) {
            details = fresh
            actions.updated(fresh)
        }
    }
}

/// A title's wide picture, fading into the page's colour under the text.
struct PhonePicture: View {
    let url: URL?
    /// The picture its card or row shows.
    let fallback: URL?
    let item: BaseItem
    let into: Color

    var body: some View {
        ZStack {
            Artwork(url: url, title: "", toneID: item.id, fallback: fallback)
            LinearGradient(stops: [.init(color: into.opacity(0.25), location: 0), .init(color: into.opacity(0), location: 0.3),
                                   .init(color: into.opacity(0.75), location: 0.78), .init(color: into, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }
}
