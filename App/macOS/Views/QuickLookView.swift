import JellyfinKit
import SwiftUI

/// The panel a title opens into: its poster (an episode's still, with the next episode under it),
/// facts, overview, links, progress and actions. ← → move along the row; Esc, the close button or
/// a click beside it closes.
struct QuickLookView: View {
    @Environment(AppModel.self) private var model
    @Environment(BrowserModel.self) private var browser
    @Environment(TitleActions.self) private var actions
    let item: BaseItem
    @State private var details: BaseItem?
    @State private var next: BaseItem?

    private var shown: BaseItem {
        // The item before this one's, until this one's are here.
        guard var merged = details, merged.id == item.id else { return item }
        // The row's item carries fresher user data after Mark as Watched.
        merged.userData = item.userData ?? merged.userData
        return merged
    }
    private var inProgress: Bool { shown.resumePositionSeconds != nil }
    private var isEpisode: Bool { shown.type == .episode }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            if isEpisode { stillColumn } else {
                Artwork(url: model.client?.primaryImageURL(for: shown, maxHeight: 600), title: ItemLabels.title(shown), toneID: shown.id)
                    .frame(width: 180, height: 270)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            text
        }
        .padding(24)
        .frame(maxWidth: isEpisode ? 900 : 820)
        .background {
            RoundedRectangle(cornerRadius: 20).fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 20).fill(BrowserStyle.ground.opacity(0.35)))
        }
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.18)))
        .overlay(alignment: .topTrailing) {
            Button { browser.closeQuickLook() } label: { Image(systemName: "xmark").fontWeight(.semibold) }
                .buttonStyle(.bordered).buttonBorderShape(.circle)
                .help("Close")
                .accessibilityLabel("Close")
                .padding(16)
        }
        // Clicks on the panel don't reach the page's close.
        .contentShape(RoundedRectangle(cornerRadius: 20))
        .onTapGesture {}
        .shadow(color: .black.opacity(0.55), radius: 35, y: 20)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { browser.closeQuickLook() }
        .task(id: item.id) {
            next = nil
            guard let client = model.client else { return }
            async let queue: Void = actions.refresh()
            if let fresh = try? await client.item(id: item.id), !Task.isCancelled { details = fresh }
            if item.type == .episode, let series = item.seriesId ?? details?.seriesId {
                let pair = try? await client.episodes(seriesId: series, from: item.id, limit: 2)
                if !Task.isCancelled { next = pair?.first { $0.id != item.id } }
            }
            await queue
        }
    }

    private var stillColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            Artwork(url: model.client?.primaryImageURL(for: shown, maxHeight: 450), title: "", toneID: shown.id)
                .frame(width: 272, height: 153)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            if let next {
                Button { browser.openNext(next) } label: {
                    HStack(spacing: 11) {
                        Artwork(url: model.client?.primaryImageURL(for: next, maxHeight: 160), title: "", toneID: next.id)
                            .frame(width: 96, height: 54)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Next episode").font(.system(size: 12)).foregroundStyle(BrowserStyle.muted)
                            Text([next.indexNumber.map { "E\($0)" }, next.displayName].compactMap { $0 }.joined(separator: " "))
                                .font(.system(size: 13)).foregroundStyle(BrowserStyle.accent).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 272)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if isEpisode, let series = shown.seriesName, let page = shown.seriesPage, case .series(let item, _) = page {
                    LinkLine(links: [TitleLink(text: series, url: BrowserPage.series(item, seasonId: nil).url)])
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.bottom, 3)
                }
                Text(shown.displayName)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(BrowserStyle.text)
                    .lineLimit(2)
            }
            .padding(.trailing, 36) // clear of the close button
            facts.font(.system(size: 13.5)).padding(.top, 6)
            if let overview = shown.overview, !overview.isEmpty {
                Text(overview)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .foregroundStyle(BrowserStyle.text)
                    .lineLimit(8)
                    .help(overview)
                    .padding(.top, 12)
            }
            // Room for the lines before they arrive, or the panel grows under the pointer.
            CreditLines(item: shown)
                .frame(minHeight: isEpisode ? 42 : 66, alignment: .top)
                .padding(.top, 14)
            if inProgress, let pct = shown.userData?.playedPercentage {
                ProgressLine(fraction: pct / 100).clipShape(Capsule()).padding(.top, 14)
                if let left = ItemLabels.timeLeft(shown) {
                    Text(left).font(.system(size: 12)).foregroundStyle(BrowserStyle.dim).padding(.top, 6)
                }
            }
            Spacer(minLength: 18)
            buttons
        }
        .frame(maxWidth: .infinity, minHeight: 270, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var facts: some View {
        if isEpisode {
            let season = shown.parentIndexNumber.map { $0 == 0 ? "Specials" : "Season \($0)" }
            HStack(spacing: 0) {
                if let season, let page = shown.seriesPage {
                    LinkLine(links: [TitleLink(text: season, url: page.url)])
                    Text(" · ").foregroundStyle(BrowserStyle.dim)
                }
                Text(([shown.indexNumber.map { "Episode \($0)" }, ItemLabels.airDate(shown), runtime].compactMap { $0 }
                      + shown.formatBadges).joined(separator: " · "))
                    .foregroundStyle(BrowserStyle.dim)
            }
        } else {
            LinkLine(lead: ([ItemLabels.years(shown), runtime].compactMap { $0 } + shown.formatBadges).joined(separator: " · "),
                     links: shown.genreLinks)
        }
    }

    private var runtime: String? { shown.runtimeMinutes.flatMap { $0 > 0 ? ItemLabels.minutes($0) : nil } }

    /// On one line, or with the phone's under the rest in a narrow window.
    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { playButtons; PhoneButton(item: shown) }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) { playButtons }
                PhoneButton(item: shown)
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private var playButtons: some View {
        if shown.type?.isPlayable == true {
            Button(inProgress ? "Resume" : "Play", systemImage: "play.fill") { actions.play(shown, inProgress) }
                .actionStyle(primary: true)
            if inProgress { Button("Start Over") { actions.play(shown, false) }.actionStyle() }
            let watched = shown.userData?.played == true
            Button(watched ? "Mark as Unwatched" : "Mark as Watched") { Task { await actions.mark(item, played: !watched) } }
                .actionStyle()
        } else {
            Button("Open Series") { actions.open(shown) }.actionStyle(primary: true)
        }
    }
}

/// A film's or an episode's Download to Phone, once an iPhone has synced; a series has
/// `SendSeriesButton`.
struct PhoneButton: View {
    @Environment(TitleActions.self) private var actions
    let item: BaseItem

    var body: some View {
        if SendToPhone.offers(item, prefs: actions.prefs) {
            if SendToPhone.isOnPhone(item.id, in: actions.prefs) {
                Button("On Phone", systemImage: "iphone") {}.actionStyle().disabled(true)
            } else {
                let queued = SendToPhone.isQueued(item.id, in: actions.prefs)
                Button(queued ? "Queued for Phone" : "Download to Phone", systemImage: queued ? "checkmark" : "iphone") {
                    Task { await actions.sendToPhone(item, queued: !queued) }
                }
                .actionStyle()
                .disabled(actions.busy)
            }
        } else if item.type == .series {
            SendSeriesButton(series: item)
        }
    }
}
