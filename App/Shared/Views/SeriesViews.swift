import JellyfinKit
import SwiftUI

/// The series page's season pills (Mac and iPhone; the TV has its own focus pills). A watched
/// season carries a check.
struct SeasonPills: View {
    let series: SeriesModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(series.seasons) { season in
                    Pill(title: season.displayName, on: season.id == series.season?.id,
                         icon: season.userData?.played == true ? "checkmark" : nil) {
                        Task { await series.select(season) }
                    }
                }
            }
        }
    }
}

/// The picked season's episodes as rows, scrolled once to the next-up episode.
struct EpisodeList: View {
    let series: SeriesModel
    var stillWidth: CGFloat = 160
    let onOpen: (BaseItem) -> Void
    let onPlay: (BaseItem) -> Void
    @State private var scrolled = false

    var body: some View {
        ScrollViewReader { proxy in
            LazyVStack(alignment: .leading, spacing: 14) {
                if let error = series.error {
                    InlineError(message: error) { Task { await series.load() } }
                }
                ForEach(series.episodes) { episode in
                    EpisodeRow(episode: episode, stillWidth: stillWidth, onOpen: { onOpen(episode) }, onPlay: { onPlay(episode) })
                        .id(episode.id)
                }
            }
            .task(id: series.scrollTarget) {
                guard !scrolled, let target = series.scrollTarget else { return }
                #if DEBUG
                // Screenshot hook: TJ_SERIES_TOP=1 stays at the top of the page.
                if ProcessInfo.processInfo.environment["TJ_SERIES_TOP"] != nil { return }
                #endif
                scrolled = true
                // A quarter down: the episode before it stays in sight, clear of the title bar.
                proxy.scrollTo(target, anchor: UnitPoint(x: 0, y: 0.25))
            }
            // Picking another season by hand ends the jump to next up.
            .onChange(of: series.season?.id) { was, _ in if was != nil { scrolled = true } }
        }
    }
}

/// An episode: its still with progress, a watched check and a play button, "4 · Title", runtime or
/// time left, and two lines of overview. The row opens the episode's details; the still's button
/// plays it. On the iPhone, the download control sits beside it and offline it dims unless downloaded.
struct EpisodeRow: View {
    @Environment(AppModel.self) private var model
    let episode: BaseItem
    var stillWidth: CGFloat = 160
    let onOpen: () -> Void
    let onPlay: () -> Void
    @State private var hovering = false

    private var notDownloaded: Bool {
        #if os(iOS)
        model.isNotDownloadedOffline(episode)
        #else
        false
        #endif
    }

    private var fraction: Double? {
        guard let pct = episode.userData?.playedPercentage, pct > 0, episode.userData?.played != true else { return nil }
        return pct / 100
    }

    private var title: String {
        [episode.indexNumber.map(String.init), episode.displayName].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        // The play and download buttons beside the row's button, not in it: a button inside a
        // button takes no taps.
        HStack(alignment: .top, spacing: 12) {
            Artwork(url: model.client?.primaryImageURL(for: episode, maxHeight: 270), title: title, toneID: episode.id)
                .frame(width: stillWidth, height: stillWidth * 9 / 16)
                .overlay(alignment: .bottom) { if let fraction { ProgressLine(fraction: fraction) } }
                // On the still's corner as on posters: beside the title it looked like the
                // download control's Downloaded check.
                .overlay(alignment: .topTrailing) {
                    if episode.userData?.played == true {
                        Image(systemName: "checkmark")
                            .scaledFont(size: 10, weight: .heavy)
                            .foregroundStyle(BrowserStyle.ground)
                            .frame(width: 20, height: 20)
                            .background(BrowserStyle.accent, in: Circle())
                            .padding(6)
                            .accessibilityLabel("Watched")
                    }
                }
                .overlay { if notDownloaded { BrowserStyle.ground.opacity(0.6) } }
                .clipShape(RoundedRectangle(cornerRadius: BrowserStyle.corner))
                .overlay {
                    if hovering {
                        RoundedRectangle(cornerRadius: BrowserStyle.corner).stroke(.white.opacity(0.45), lineWidth: 1.5)
                    }
                }
                .overlay {
                    if !notDownloaded {
                        // The whole still plays, not just the circle.
                        Button(action: onPlay) {
                            Image(systemName: "play.fill")
                                .scaledFont(size: 14, weight: .bold)
                                .foregroundStyle(BrowserStyle.text)
                                .frame(width: 40, height: 40)
                                .background(.black.opacity(hovering ? 0.8 : 0.55), in: Circle())
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(fraction == nil ? "Play \(episode.displayName)" : "Resume \(episode.displayName)")
                    }
                }
                // The cards' hover lift (ItemCard); the iPhone never hovers.
                .shadow(color: .black.opacity(hovering ? 0.5 : 0), radius: hovering ? 12 : 0, y: hovering ? 6 : 0)
                .scaleEffect(hovering ? 1.04 : 1)
                .animation(.easeOut(duration: 0.15), value: hovering)
                .onPointerHover { over in
                    hovering = over && !notDownloaded
                    #if os(macOS)
                    if over { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                    #endif
                }
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).scaledFont(size: 15, weight: .semibold).foregroundStyle(BrowserStyle.text).lineLimit(2)
                    let line = notDownloaded ? "Not downloaded" : detail
                    if !line.isEmpty { Text(line).scaledFont(size: 12.5).foregroundStyle(BrowserStyle.muted) }
                    if let overview = episode.overview, !overview.isEmpty {
                        Text(overview).scaledFont(size: 13).foregroundStyle(BrowserStyle.dim).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                // The text fades; the still has a shade instead, as fading it would show the
                // placeholder's title through the picture.
                .opacity(notDownloaded ? 0.6 : 1)
            }
            .buttonStyle(.plain)
            #if os(iOS)
            DownloadControl(item: episode, style: .icon)
            #endif
        }
    }

    private var detail: String {
        ItemLabels.timeLeft(episode) ?? episode.runtimeMinutes.flatMap { $0 > 0 ? ItemLabels.minutes($0) : nil } ?? ""
    }
}
