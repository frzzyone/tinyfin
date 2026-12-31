import JellyfinKit
import Observation
import SwiftUI

/// What the sheet, the series page and touch and hold do with a title. Set up by `PhoneTabsView`.
@MainActor
@Observable
final class PhoneActions {
    /// Why the last action failed, for the tabs' alert.
    var error: String?
    /// The download about to be cancelled or deleted, once confirmed.
    var deleting: DownloadRecord?
    /// A season asked for of the series page already showing ("Season 2" in an episode's sheet).
    var season: SeasonRequest?
    @ObservationIgnored var client: () -> JellyfinClient? = { nil }
    @ObservationIgnored let marker = Marker()
    @ObservationIgnored var play: (BaseItem, _ resume: Bool) -> Void = { _, _ in }
    /// A page on the tab showing, over which a sheet closes.
    @ObservationIgnored var open: (BrowserPage) -> Void = { _ in }
    @ObservationIgnored var updated: (BaseItem) -> Void = { _ in }
    /// After a mark: Home's Continue watching and Next up follow. The title itself is already on
    /// screen through `marker.show`.
    @ObservationIgnored var progressChanged: () -> Void = {}

    struct SeasonRequest: Equatable {
        let id = UUID()   // the same season asked for twice is two requests
        let seriesID: String
        let seasonID: String
    }

    func mark(_ item: BaseItem, played: Bool) async {
        guard let client = client() else { return }
        do {
            _ = try await marker.mark(item, played: played) { try await client.markPlayed($0, played: $1) }
            progressChanged()
        } catch {
            self.error = describe(error)
        }
    }
}

extension View {
    /// The amber action (Play, Resume) or a quiet one beside it, as wide as it may be. The system's
    /// buttons: their size follows the reader's text size.
    @ViewBuilder
    func phoneAction(primary: Bool = false) -> some View {
        if primary {
            buttonStyle(.borderedProminent).tint(BrowserStyle.accent)
                .fontWeight(.semibold).buttonBorderShape(.capsule).controlSize(.large)
        } else {
            // On a card or over a picture the system's grey nearly vanishes; white at this strength doesn't.
            buttonStyle(.bordered).tint(.white)
                .buttonBorderShape(.capsule).controlSize(.large)
        }
    }
}

/// An action's label: one line, filling its share of the row.
struct WideLabel: View {
    let title: String
    var icon: String?
    /// On amber. The colour is the label's own: outside the button, older systems keep theirs.
    var primary = false

    var body: some View {
        ZStack {
            // Text shrunk to fit keeps the row's height.
            Text(" ").hidden()
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).imageScale(.small) }
                Text(title)
            }
        }
        .scaledFont(size: 16)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .foregroundStyle(primary ? BrowserStyle.ground : BrowserStyle.text)
        .frame(maxWidth: .infinity)
    }
}

/// Two or three actions side by side, or under each other once the text is too big to share the width.
struct ActionRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: Content

    var body: some View {
        (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))) { content }
    }
}

/// A menu that shows its choice, like the Mac's pop-up buttons.
struct ChoiceMenu<Choice: Hashable>: View {
    struct Option {
        let value: Choice
        let title: String
        /// Under the title in the menu ("Watched").
        var note: String?
    }

    let label: String
    let options: [Option]
    let selected: Choice?
    let onSelect: (Choice) -> Void

    var body: some View {
        Menu {
            ForEach(options, id: \.value) { option in
                Toggle(isOn: Binding(get: { option.value == selected }, set: { _ in onSelect(option.value) })) {
                    Text(option.title)
                    if let note = option.note { Text(note) }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(options.first { $0.value == selected }?.title ?? label).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(BrowserStyle.dim)
            }
            .scaledFont(size: 15)
        }
        .buttonStyle(.bordered).tint(.white).foregroundStyle(BrowserStyle.text)
        .buttonBorderShape(.capsule)
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.value == selected }?.title ?? "")
    }
}

/// Touch and hold: what a title offers without opening it.
private struct PhoneTitleMenu: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(PhoneActions.self) private var actions
    let item: BaseItem
    let inSeries: String?

    func body(content: Content) -> some View {
        content.contextMenu {
            let record = model.downloads.record(item.id)
            let groups = PhoneMenuEntry.entries(for: item, download: record, offline: model.isOffline, inSeries: inSeries)
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 { Divider() }
                ForEach(group, id: \.self) { button($0, record) }
            }
        }
    }

    @ViewBuilder
    private func button(_ entry: PhoneMenuEntry, _ record: DownloadRecord?) -> some View {
        switch entry {
        case .resume: Button("Resume", systemImage: "play.fill") { actions.play(item, true) }
        case .play: Button("Play", systemImage: "play.fill") { actions.play(item, false) }
        case .startOver: Button("Start Over", systemImage: "arrow.counterclockwise") { actions.play(item, false) }
        case .open: Button("Open", systemImage: "chevron.right") { actions.open(.series(item, seasonId: nil)) }
        case .goToSeries: Button("Go to Series", systemImage: "tv") { if let page = item.seriesPage { actions.open(page) } }
        case .markWatched: Button("Mark as Watched", systemImage: "checkmark.circle") { Task { await actions.mark(item, played: true) } }
        case .markUnwatched: Button("Mark as Unwatched", systemImage: "circle") { Task { await actions.mark(item, played: false) } }
        case .download: Button("Download", systemImage: "arrow.down.to.line") { Task { await model.downloads.download(item) } }
        case .tryAgain: Button("Try Again", systemImage: "arrow.clockwise") { Task { await model.downloads.tryAgain(item.id) } }
        case .cancelDownload: Button("Cancel Download", systemImage: "xmark", role: .destructive) { actions.deleting = record }
        case .deleteDownload: Button("Delete Download", systemImage: "trash", role: .destructive) { actions.deleting = record }
        }
    }
}

extension View {
    func phoneTitleMenu(_ item: BaseItem, inSeries: String? = nil) -> some View {
        modifier(PhoneTitleMenu(item: item, inSeries: inSeries))
    }
}

extension AppModel {
    /// The server can't be reached, or there is no network at all.
    var isOffline: Bool { reachability.isOffline || !downloads.isOnline }
}
