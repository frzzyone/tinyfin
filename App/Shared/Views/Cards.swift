import JellyfinKit
import SwiftUI

/// Artwork with a flat, titled placeholder when there is none or it fails to load.
struct Artwork: View {
    let url: URL?
    let title: String
    let toneID: String
    /// Shown when `url` can't be loaded: offline, the smaller picture a card already saved.
    var fallback: URL?
    @State private var loaded: CGImage?

    /// A picture already in memory, drawn in the very first frame, before the task has run.
    private var picture: CGImage? {
        if let loaded { return loaded }
        if let url, let stored = ArtworkStore.shared.ready(url) { return stored }
        if let fallback, let stored = ArtworkStore.shared.ready(fallback) { return stored }
        return nil
    }

    var body: some View {
        // The colour is flexible, so the frame decides the size and the image fills it; an image
        // laid out on its own would push the frame to its natural size.
        BrowserStyle.placeholderTone(for: toneID)
            .overlay(alignment: .bottomLeading) {
                Text(title)
                    .scaledFont(size: BrowserStyle.cardTitleSize, weight: .semibold)
                    .foregroundStyle(BrowserStyle.text)
                    .lineLimit(3)
                    .padding(10)
            }
            .overlay {
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().scaledToFill()
                }
            }
            .clipped()
            .task(id: url) {
                loaded = nil
                for candidate in [url, fallback].compactMap({ $0 }) where loaded == nil && !Task.isCancelled {
                    let picture = await ArtworkStore.shared.load(candidate)
                    // The card shows another title by now, and that title's own task sets its picture.
                    guard !Task.isCancelled else { return }
                    loaded = picture
                }
            }
    }
}

/// The 4 pt progress line along the bottom of a card.
struct ProgressLine: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.18))
                Rectangle().fill(BrowserStyle.accent).frame(width: geo.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: 4)
    }
}

/// A poster (2:3) or still (16:9) card with its two text lines. Selected cards are outlined.
struct ItemCard: View {
    @Environment(AppModel.self) private var model
    let item: BaseItem
    let shape: RowShape
    let selected: Bool
    var width: CGFloat? = nil
    /// On a series' own page: the episode's still and "2 · Title" instead of the series'.
    var inSeries = false
    /// Lines of overview under the text (the TV's episode cards).
    var overviewLines = 0
    @State private var hovering = false
    /// The reader's text size: a card is a poster's width, so its text stops growing at the
    /// largest standard size and takes a second line instead of breaking words.
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String {
        guard inSeries else { return ItemLabels.title(item) }
        return [item.indexNumber.map(String.init), item.displayName].compactMap { $0 }.joined(separator: " · ")
    }

    private var detail: String {
        guard inSeries else { return ItemLabels.detail(item) }
        return ItemLabels.timeLeft(item) ?? item.runtimeMinutes.flatMap { $0 > 0 ? ItemLabels.minutes($0) : nil } ?? ""
    }

    private var size: CGSize {
        let base = shape == .poster ? BrowserStyle.posterSize : BrowserStyle.stillSize
        guard let width else { return base }
        return CGSize(width: width, height: width * base.height / base.width)
    }

    /// The Mac's wide episode cards: a badge by width would cover a quarter of the still.
    private static var badgeByShortSide: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// Offline on the iPhone, a title that can't play here.
    private var notDownloaded: Bool {
        #if os(iOS)
        model.isNotDownloadedOffline(item)
        #else
        false
        #endif
    }

    private var fraction: Double? {
        guard let pct = item.userData?.playedPercentage, pct > 0, item.userData?.played != true else { return nil }
        return pct / 100
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let art = shape == .poster || inSeries
                ? model.client?.primaryImageURL(for: item, maxHeight: 450)
                : model.client?.backdropImageURL(for: item, maxWidth: 800) ?? model.client?.primaryImageURL(for: item, maxHeight: 450)
            Artwork(url: art, title: title, toneID: item.id)
                .frame(width: size.width, height: size.height)
                .overlay(alignment: .bottom) { if let fraction { ProgressLine(fraction: fraction) } }
                .overlay(alignment: .topTrailing) {
                    if item.userData?.played == true {
                        // Big enough to read at a glance on a bright poster: amber, sized with the card.
                        let badge = max(20, (Self.badgeByShortSide ? min(size.width, size.height) : size.width) * 0.16)
                        Image(systemName: "checkmark")
                            .font(.system(size: badge * 0.5, weight: .heavy))
                            .foregroundStyle(BrowserStyle.ground)
                            .frame(width: badge, height: badge)
                            .background(BrowserStyle.accent, in: Circle())
                            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                            .padding(badge * 0.3)
                            .accessibilityLabel("Watched")
                    }
                }
                // A shade rather than opacity, which would let the placeholder's title show through.
                .overlay { if notDownloaded { BrowserStyle.ground.opacity(0.6) } }
                .clipShape(RoundedRectangle(cornerRadius: BrowserStyle.corner))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: BrowserStyle.corner + 4.5)
                            .stroke(BrowserStyle.accent, lineWidth: 3)
                            .padding(-4.5)
                    } else if hovering {
                        RoundedRectangle(cornerRadius: BrowserStyle.corner)
                            .stroke(.white.opacity(0.45), lineWidth: 1.5)
                    }
                }
                // A hidden shadow still blurs at its full radius on every card, every frame: off
                // means radius 0 (the iPhone and TV never hover).
                .shadow(color: .black.opacity(hovering ? 0.5 : 0), radius: hovering ? 12 : 0, y: hovering ? 6 : 0)
                .scaleEffect(hovering && !reduceMotion ? 1.04 : 1)
                .animation(.easeOut(duration: 0.15), value: hovering)
            Text(title)
                .scaledFont(size: BrowserStyle.cardTitleSize, weight: .medium)
                .foregroundStyle(BrowserStyle.text)
                .lineLimit(typeSize >= .xxLarge ? 2 : 1)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            Text(notDownloaded ? "Not downloaded" : detail)
                .scaledFont(size: BrowserStyle.cardDetailSize)
                .foregroundStyle(BrowserStyle.muted)
                .lineLimit(1)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            if overviewLines > 0, let overview = item.overview, !overview.isEmpty {
                Text(overview)
                    .scaledFont(size: BrowserStyle.cardDetailSize)
                    .foregroundStyle(BrowserStyle.dim)
                    .lineLimit(overviewLines, reservesSpace: true)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }
        .frame(width: size.width, alignment: .leading)
        .contentShape(Rectangle())
        .onPointerHover { hovering = $0 }
    }
}

extension View {
    /// `onHover` where there is a pointer; the Apple TV has none (focus does the lifting there).
    func onPointerHover(perform action: @escaping (Bool) -> Void) -> some View {
        #if os(tvOS)
        self
        #else
        onHover(perform: action)
        #endif
    }

    /// A card that opens on a click rather than being a Button (a Button would take the
    /// double-click too): VoiceOver reads it as one button and can press it.
    func cardAccessibility(_ open: @escaping () -> Void) -> some View {
        accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, open)
    }
}
