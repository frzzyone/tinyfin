import JellyfinKit
import SwiftUI

/// Home on the phone: the app name, where you left off, then every row with something in it.
struct PhoneHomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(BrowserModel.self) private var browser
    @Environment(PhoneActions.self) private var actions
    let home: HomeModel
    let session: SignedInSession
    /// The library tabs failed to load: say so here, since there is no tab to show it in.
    var librariesError: String?
    var onRetryLibraries: () -> Void = {}
    @State private var surpriseError: String?
    @State private var showAcknowledgements = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if model.reachability.isOffline {
                    PhoneOfflineNote(server: session.server.name) { Task { await model.reachability.check() } }
                }
                content
            }
            .padding(.bottom, 24)
        }
        .background(BrowserStyle.ground)
        .refreshable {
            await model.reachability.check()
            await home.load()
            await model.downloads.sync()
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showAcknowledgements) {
            NavigationStack {
                AcknowledgementsView()
                    .toolbar { Button("Done") { showAcknowledgements = false } }
            }
        }
    }

    @ViewBuilder private var content: some View {
            if let librariesError {
                InlineError(message: "Couldn't load your libraries. \(librariesError)", retry: onRetryLibraries)
            }
            if let hero = home.hero {
                PhoneHero(item: hero, onPlay: actions.play, onOpen: { open(hero) })
            } else if let error = home.heroError {
                InlineError(message: error) { Task { await home.load() } }
            } else if home.isLoading {
                ProgressView().frame(maxWidth: .infinity).frame(height: 300)
            } else if home.isEmpty {
                Text(HomeModel.emptyMessage).foregroundStyle(BrowserStyle.muted).padding(PhoneStyle.side)
            }
            ForEach(home.visibleRows) { row in
                if let error = row.error {
                    InlineError(message: error) { Task { await home.load() } }
                } else {
                    PhoneRow(title: row.title, items: row.items, shape: row.shape) {
                        if !row.genres.isEmpty {
                            ChoiceMenu(label: "Genre", options: row.genres.map { .init(value: $0.id, title: $0.name ?? "?") },
                                       selected: row.genreId) { id in Task { await home.selectGenre(id) } }
                        }
                    }
                }
            }
            surprise
    }

    private func open(_ item: BaseItem) {
        if item.type == .series { actions.open(.series(item, seasonId: nil)) } else { browser.openQuickLook(item, in: [item]) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image("Mark").resizable().scaledToFit().frame(width: 22, height: 22).accessibilityHidden(true)
            Text("Tinyfin").scaledFont(size: 26, weight: .bold).foregroundStyle(BrowserStyle.text).accessibilityAddTraits(.isHeader)
            Spacer()
            Menu {
                Text(session.userName)
                Text(session.server.name)
                Button("Acknowledgements") { showAcknowledgements = true }
                Button("Sign Out", role: .destructive) { Task { await model.signOut() } }
            } label: {
                Image(systemName: "person.crop.circle").font(.system(size: 22)).foregroundStyle(BrowserStyle.text)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Account")
        }
        .padding(.horizontal, PhoneStyle.side)
        .padding(.top, 8)
    }

    private var surprise: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task {
                    do {
                        if let pick = try await home.surprise() { browser.openQuickLook(pick, in: [pick]) }
                        else { surpriseError = "Nothing unwatched left to pick from." }
                    } catch {
                        surpriseError = describe(error)
                    }
                }
            } label: {
                Label("Surprise Me", systemImage: "shuffle").scaledFont(size: 16).foregroundStyle(BrowserStyle.text)
            }
            .phoneAction()
            Text(surpriseError ?? "One random film you haven't seen.")
                .scaledFont(size: 13).foregroundStyle(BrowserStyle.muted)
        }
        .padding(.horizontal, PhoneStyle.side)
    }
}

/// Where you left off: backdrop, title, time left, Resume and Start over.
struct PhoneHero: View {
    @Environment(AppModel.self) private var model
    let item: BaseItem
    let onPlay: (BaseItem, Bool) -> Void
    let onOpen: () -> Void

    private var inProgress: Bool { item.resumePositionSeconds != nil }
    private var playable: Bool { item.type?.isPlayable ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(inProgress ? "Where you left off" : (item.type == .episode ? "Next up" : "Just added"))
                .scaledFont(size: 12).foregroundStyle(BrowserStyle.dim)
            Text(ItemLabels.title(item))
                .scaledFont(size: 30, weight: .bold).foregroundStyle(BrowserStyle.text).lineLimit(2)
            Text(ItemLabels.detail(item)).scaledFont(size: 13).foregroundStyle(BrowserStyle.dim)
            if let pct = item.userData?.playedPercentage, inProgress {
                ProgressLine(fraction: pct / 100).clipShape(Capsule())
            }
            ActionRow {
                if playable {
                    Button { onPlay(item, inProgress) } label: { WideLabel(title: inProgress ? "Resume" : "Play", icon: "play.fill", primary: true) }
                        .phoneAction(primary: true)
                    if inProgress { Button { onPlay(item, false) } label: { WideLabel(title: "Start Over") }.phoneAction() }
                } else {
                    Button(action: onOpen) { WideLabel(title: "Open Series", primary: true) }.phoneAction(primary: true)
                }
            }
            .padding(.top, 4)
        }
        .padding(18)
        // At least the backdrop's height; taller when the text needs it, with the backdrop behind.
        .frame(maxWidth: .infinity, minHeight: 300, alignment: .bottomLeading)
        .background {
            ZStack {
                Artwork(url: model.client?.backdropImageURL(for: item, maxWidth: PhoneStyle.pictureWidth), title: "", toneID: item.id)
                    .onTapGesture(perform: onOpen)
                LinearGradient(stops: [.init(color: BrowserStyle.ground.opacity(0), location: 0.25),
                                       .init(color: BrowserStyle.ground.opacity(0.95), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12))
        .phoneTitleMenu(item)
        .padding(.horizontal, PhoneStyle.side)
    }
}
