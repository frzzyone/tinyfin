import JellyfinKit
import SwiftUI

/// What a film or an episode opens into: its picture (an episode's still), facts, Resume or Play,
/// Start Over, Mark as Watched, Download, overview, links and, for an episode, the next one. A
/// sideways swipe moves to the neighbouring title of the row it was opened from.
struct PhoneDetailSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(BrowserModel.self) private var browser
    @Environment(PhoneActions.self) private var actions
    let item: BaseItem
    @State private var details: BaseItem?
    /// The next episode, and the one it follows: not shown under another title for a moment.
    @State private var following: (id: String, next: BaseItem)?
    /// Which side the next title comes in from.
    @State private var forward = true
    /// A finger moving sideways: the button it started on must not be pressed when it lifts.
    @GestureState private var swiping = false

    private var shown: BaseItem {
        // The item before this one's, until this one's are here.
        guard var merged = details, merged.id == item.id else { return item }
        // The row's item carries fresher user data after Mark as Watched.
        merged.userData = item.userData ?? merged.userData
        return merged
    }
    private var next: BaseItem? { following?.id == item.id ? following?.next : nil }
    private var inProgress: Bool { shown.resumePositionSeconds != nil }
    private var isEpisode: Bool { shown.type == .episode }
    private var offline: Bool { model.isOffline }
    private var record: DownloadRecord? { model.downloads.record(shown.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PhonePicture(url: picture, fallback: model.client?.primaryImageURL(for: shown, maxHeight: isEpisode ? 270 : 450), item: shown, into: BrowserStyle.raised)
                    .frame(maxWidth: .infinity).frame(height: 226).clipped()
                VStack(alignment: .leading, spacing: 14) {
                    title
                    if inProgress, let pct = shown.userData?.playedPercentage {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressLine(fraction: pct / 100).clipShape(Capsule())
                            if let left = ItemLabels.timeLeft(shown) {
                                Text(left).scaledFont(size: 12.5).foregroundStyle(BrowserStyle.muted)
                            }
                        }
                    }
                    buttons
                    if let overview = shown.overview, !overview.isEmpty {
                        Text(overview).scaledFont(size: 15).lineSpacing(3).foregroundStyle(BrowserStyle.text)
                    }
                    if !offline { CreditLines(item: shown, labelSize: 15, spacing: 10) }
                    if let next { nextEpisode(next) }
                }
                .padding(.horizontal, PhoneStyle.side)
                .padding(.top, -6)
            }
            .padding(.bottom, 24)
            .disabled(swiping)
        }
        // Another title starts at its top.
        .id(item.id)
        .transition(.push(from: forward ? .trailing : .leading))
        .background(BrowserStyle.raised)
        .clipped()
        .overlay(alignment: .topTrailing) {
            Button { browser.closeQuickLook() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(.ultraThinMaterial, in: Circle())
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .accessibilityLabel("Close")
            .accessibilitySortPriority(1)   // first, not after the whole sheet
            .padding(10)
        }
        .simultaneousGesture(DragGesture(minimumDistance: 20)
            .updating($swiping) { drag, swiping, _ in swiping = swiping || Self.isSideways(drag) }
            .onEnded { drag in
                guard Self.isSideways(drag), abs(drag.translation.width) > 40 else { return }
                step(forward: drag.translation.width < 0)
            })
        .task(id: item.id) {
            guard let library = model.library else { return }
            if let fresh = try? await library.item(id: item.id), !Task.isCancelled { details = fresh }
            if item.type == .episode, let series = item.seriesId ?? details?.seriesId, let client = model.client, !offline {
                let pair = try? await client.episodes(seriesId: series, from: item.id, limit: 2)
                if !Task.isCancelled, let next = pair?.first(where: { $0.id != item.id }) { following = (item.id, next) }
            }
        }
    }

    private static func isSideways(_ drag: DragGesture.Value) -> Bool {
        abs(drag.translation.width) > abs(drag.translation.height) * 1.5
    }

    private func step(forward: Bool) {
        self.forward = forward
        withAnimation(.snappy) { browser.stepQuickLook(forward: forward) }
    }

    /// An episode's own still, a film's backdrop; a film without one, its poster.
    private var picture: URL? {
        guard let client = model.client else { return nil }
        let poster = client.primaryImageURL(for: shown, maxHeight: 900)
        return isEpisode ? poster : client.backdropImageURL(for: shown, maxWidth: PhoneStyle.pictureWidth) ?? poster
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isEpisode, let name = shown.seriesName {
                if !offline, case .series(let series, _)? = shown.seriesPage {
                    LinkLine(links: [TitleLink(text: name, url: BrowserPage.series(series, seasonId: nil).url)]).scaledFont(size: 15, weight: .semibold)
                } else {
                    Text(name).scaledFont(size: 15, weight: .semibold).foregroundStyle(BrowserStyle.dim)
                }
            }
            Text(shown.displayName).scaledFont(size: 26, weight: .bold).foregroundStyle(BrowserStyle.text)
                .accessibilityAddTraits(.isHeader)
                // The swipe, for VoiceOver.
                .accessibilityAction(named: "Next title") { step(forward: true) }
                .accessibilityAction(named: "Previous title") { step(forward: false) }
            facts.scaledFont(size: 14)
        }
    }

    @ViewBuilder
    private var facts: some View {
        let runtime = shown.runtimeMinutes.flatMap { $0 > 0 ? ItemLabels.minutes($0) : nil }
        if isEpisode {
            let link = seasonLink
            let words: [String?] = [link == nil ? seasonName : nil, shown.indexNumber.map { "Episode \($0)" }, ItemLabels.airDate(shown), runtime]
            LinkLine(links: link.map { [$0] } ?? [], tail: joined(words))
        } else {
            LinkLine(lead: joined([ItemLabels.years(shown), runtime]), links: offline ? [] : shown.genreLinks)
        }
    }

    private func joined(_ words: [String?]) -> String {
        (words.compactMap { $0 } + shown.formatBadges).joined(separator: " · ")
    }

    private var seasonName: String? {
        shown.parentIndexNumber.map { $0 == 0 ? "Specials" : "Season \($0)" }
    }

    /// Its series' page at its season; none offline.
    private var seasonLink: TitleLink? {
        guard !offline, let name = seasonName, let page = shown.seriesPage else { return nil }
        return TitleLink(text: name, url: page.url)
    }

    @ViewBuilder
    private var buttons: some View {
        if offline, record == nil {
            // Nothing here works without the server; say why instead of showing dead buttons.
            Label("You're offline, and this isn't downloaded.", systemImage: "wifi.slash")
                .scaledFont(size: 15).foregroundStyle(BrowserStyle.dim)
        } else {
            actionRows
        }
    }

    private var actionRows: some View {
        VStack(spacing: 10) {
            // Offline, only a finished download plays.
            if !offline || record?.isDone == true {
                ActionRow {
                    Button { actions.play(shown, inProgress) } label: { WideLabel(title: inProgress ? "Resume" : "Play", icon: "play.fill", primary: true) }
                        .phoneAction(primary: true)
                    if inProgress {
                        Button { actions.play(shown, false) } label: { WideLabel(title: "Start Over") }.phoneAction()
                    }
                }
            }
            ActionRow {
                if !offline {
                    let watched = shown.userData?.played == true
                    Button { Task { await actions.mark(item, played: !watched) } } label: {
                        WideLabel(title: watched ? "Mark as Unwatched" : "Mark as Watched")
                    }
                    .phoneAction()
                }
                DownloadControl(item: shown)
            }
        }
    }

    private func nextEpisode(_ next: BaseItem) -> some View {
        Button {
            forward = true
            withAnimation(.snappy) { browser.openNext(next) }
        } label: {
            HStack(spacing: 12) {
                Artwork(url: model.client?.primaryImageURL(for: next, maxHeight: 200), title: "", toneID: next.id)
                    .frame(width: 112, height: 63)
                    .clipShape(RoundedRectangle(cornerRadius: BrowserStyle.corner))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Next episode").scaledFont(size: 13).foregroundStyle(BrowserStyle.muted)
                    Text([next.indexNumber.map { "E\($0)" }, next.displayName].compactMap { $0 }.joined(separator: " "))
                        .scaledFont(size: 15).foregroundStyle(BrowserStyle.accent).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
    }
}
