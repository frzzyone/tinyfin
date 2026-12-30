import JellyfinKit
import SwiftUI

/// Home: the hero, then every row that has something in it, then Surprise Me.
struct HomeView: View {
    @Environment(BrowserModel.self) private var browser
    let home: HomeModel
    var surpriseError: String?
    let onSurprise: () -> Void

    var body: some View {
        GeometryReader { geo in page(heroHeight: HeroSize.height(in: geo.size, least: 350)) }
        .publishesRows(publishRows)
        .onChange(of: home.visibleRows) { _, _ in publishRows() }
        .onChange(of: home.hero) { _, _ in publishRows() }
    }

    private func page(heroHeight: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    if let hero = home.hero {
                        HeroView(item: hero, height: heroHeight, selected: browser.selection == .hero).id("hero")
                    } else if let error = home.heroError {
                        InlineError(message: error) { Task { await home.load() } }
                    } else if home.isLoading {
                        ProgressView().frame(maxWidth: .infinity).frame(height: 200)
                    } else if home.isEmpty {
                        Text(HomeModel.emptyMessage).foregroundStyle(BrowserStyle.muted).padding(.vertical, 40)
                    }
                    ForEach(home.visibleRows) { row in
                        RowView(row: row, onGenre: { id in Task { await home.selectGenre(id) } },
                                onRetry: { Task { await home.load() } })
                            .id(row.id)
                    }
                    SurpriseView(error: surpriseError, onSurprise: onSurprise)
                }
                .padding(.horizontal, BrowserStyle.sidePadding)
                .padding(.top, 6)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: browser.selection?.row) { _, row in
                if let row, browser.scrollsToSelection { scrollToOutline { proxy.scrollTo(row, anchor: .center) } }
            }
        }
    }

    private func publishRows() {
        guard browser.pages.isEmpty else { return }
        var rows: [(layout: RowLayout, items: [BaseItem])] = []
        if let hero = home.hero { rows.append((RowLayout(id: "hero", count: 1), [hero])) }
        for row in home.visibleRows {
            rows.append((RowLayout(id: row.id, count: row.items.count), row.items))
        }
        browser.setRows(rows, owner: "home")
    }
}

extension View {
    /// Tells the keyboard what this page's rows are when it appears and when the pages above it go.
    /// `publish` itself checks that the page is the one showing.
    func publishesRows(_ publish: @escaping () -> Void) -> some View { modifier(PublishesRows(publish: publish)) }
}

private struct PublishesRows: ViewModifier {
    @Environment(BrowserModel.self) private var browser
    let publish: () -> Void

    func body(content: Content) -> some View {
        content.onAppear(perform: publish).onChange(of: browser.pages) { _, _ in publish() }
    }
}

enum HeroSize {
    /// Taller in a big window, or the picture is a thin strip; always with a row of titles under it.
    static func height(in page: CGSize, least: CGFloat) -> CGFloat {
        max(least, min(page.width * 0.3, page.height * 0.55))
    }
}

/// The wide picture at the top of Home and of a series page, dark on the left under the text.
struct HeroPicture<Content: View>: View {
    @Environment(AppModel.self) private var model
    let item: BaseItem
    let minHeight: CGFloat
    var selected = false
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, 32)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .bottomLeading)
            .background {
                ZStack {
                    Artwork(url: model.client?.backdropImageURL(for: item, maxWidth: 1920), title: "", toneID: item.id)
                    LinearGradient(stops: [.init(color: BrowserStyle.shade.opacity(0.92), location: 0),
                                           .init(color: BrowserStyle.shade.opacity(0.66), location: 0.42),
                                           .init(color: BrowserStyle.shade.opacity(0.04), location: 0.8)],
                                   startPoint: UnitPoint(x: 0, y: 0.6), endPoint: UnitPoint(x: 1, y: 0.4))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 16.5).stroke(BrowserStyle.accent, lineWidth: 3).padding(-4.5) }
            }
    }
}

/// Where you left off: backdrop, title, time left, Resume and Start Over.
struct HeroView: View {
    @Environment(BrowserModel.self) private var browser
    @Environment(TitleActions.self) private var actions
    let item: BaseItem
    let height: CGFloat
    let selected: Bool

    private var inProgress: Bool { item.resumePositionSeconds != nil }

    var body: some View {
        HeroPicture(item: item, minHeight: height, selected: selected) {
            VStack(alignment: .leading, spacing: 0) {
                Text(inProgress ? "Where you left off" : (item.type == .episode ? "Next up" : "Just added"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(BrowserStyle.dim)
                Text(ItemLabels.title(item))
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(BrowserStyle.text)
                    .lineLimit(2)
                    .padding(.top, 5)
                Text(ItemLabels.detail(item))
                    .font(.system(size: 13.5))
                    .foregroundStyle(BrowserStyle.dim)
                    .padding(.top, 5)
                if let pct = item.userData?.playedPercentage, inProgress {
                    ProgressLine(fraction: pct / 100).frame(width: 260).clipShape(Capsule()).padding(.top, 14)
                }
                HStack(spacing: 10) {
                    if item.type?.isPlayable == true {
                        Button(inProgress ? "Resume" : "Play", systemImage: "play.fill") { actions.play(item, inProgress) }
                            .actionStyle(primary: true)
                        if inProgress { Button("Start Over") { actions.play(item, false) }.actionStyle() }
                    } else {
                        Button("Open Series") { actions.open(item) }.actionStyle(primary: true)
                    }
                }
                .padding(.top, 18)
            }
            .frame(maxWidth: 560, alignment: .leading)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture { browser.click(item, in: [item], rowID: "hero", openSeries: actions.open) }
        .titleMenu(item, in: [item], rowID: "hero")
    }
}

/// One row: its header, the genre pills when it has them, and the strip of cards.
struct RowView: View {
    @Environment(BrowserModel.self) private var browser
    @Environment(TitleActions.self) private var actions
    let row: HomeRow
    /// A library's row lines its posters up with the grid under it.
    var posterWidth: CGFloat? = nil
    let onGenre: (String) -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                Text(row.title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(BrowserStyle.text)
                if !row.genres.isEmpty {
                    PopUp(items: row.genres.map { .init(id: $0.id, title: $0.name ?? "?") }, selected: row.genreId,
                          accessibilityLabel: "Genre", onSelect: onGenre)
                        .fixedSize()
                } else if let subtitle = row.subtitle {
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(BrowserStyle.muted)
                }
            }
            if let error = row.error {
                InlineError(message: error, retry: onRetry)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 16) {
                            ForEach(Array(row.items.enumerated()), id: \.element.id) { index, item in
                                let selected = browser.selection == BrowserSelection(row: row.id, index: index)
                                ItemCard(item: item, shape: row.shape, selected: selected, width: row.shape == .poster ? posterWidth : nil)
                                    .id(item.id)
                                    // A double-click plays: `BrowserModel.mouseDown`.
                                    .onTapGesture { browser.click(item, in: row.items, rowID: row.id, openSeries: actions.open) }
                                    .titleMenu(item, in: row.items, rowID: row.id)
                                    .cardAccessibility { browser.click(item, in: row.items, rowID: row.id, openSeries: actions.open) }
                            }
                        }
                        // Room for the hover lift (4% of a 264 pt still is 5.3 pt a side) and the selection outline.
                        .padding(8)
                    }
                    .padding(-8)
                    .onChange(of: browser.selection) { _, selection in
                        guard browser.scrollsToSelection, let selection, selection.row == row.id, row.items.indices.contains(selection.index) else { return }
                        scrollToOutline { proxy.scrollTo(row.items[selection.index].id, anchor: .center) }
                    }
                }
            }
        }
    }
}

/// One random unwatched film, straight into the quick look.
struct SurpriseView: View {
    var error: String?
    let onSurprise: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Button("Surprise Me", systemImage: "shuffle", action: onSurprise).actionStyle()
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(BrowserStyle.muted)
            } else {
                Text("One random film you haven't seen. Press again for another.").foregroundStyle(BrowserStyle.muted)
            }
        }
        .font(.system(size: 13))
    }
}
