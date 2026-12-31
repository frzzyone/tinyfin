import JellyfinKit
import SwiftUI

@main
struct TinyJellyfinPhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var delegate
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    /// Who is signed in, to notice another account.
    private var signedInAs: String? {
        if case .signedIn(let session) = model.session.state { return session.server.url.absoluteString + "|" + session.userId }
        return nil
    }

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        // Here, not in a view: iOS can launch the app in the background just to hand over downloads.
        DownloadManager.shared.activate(model.downloads)
        CarUploadManager.shared.activate(model.car)
        // Signed in before any view exists: a Shortcut, a finished download or a background
        // refresh can launch the app with no screen, and every sync needs the server's client.
        model.session.restore(quietly: true)
        #if DEBUG
        // TJ_CAR_BOX=<url>: look for the car box there (a stub or the Mac box server) instead of the hotspot.
        if let box = ProcessInfo.processInfo.environment["TJ_CAR_BOX"].flatMap(URL.init(string:)) {
            model.car.candidates = { [box] }
            model.car.bonjour = { [] }
            model.car.wifiSubnet = { [] }
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            PhoneRootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .task {
                    if model.session.client == nil { model.session.restore() }
                    #if DEBUG
                    // Simulator hook: TJ_SERVER=<address> TJ_USER=<name> signs in with an empty
                    // password (the demo server's account), for screenshots.
                    let env = ProcessInfo.processInfo.environment
                    if case .serverEntry = model.session.state, let address = env["TJ_SERVER"] {
                        await model.session.connect(address: address)
                        if let user = env["TJ_USER"] { await model.session.signIn(username: user, password: "") }
                    }
                    // TJ_DOWNLOAD=<title>: downloads the first film or episode found by title.
                    if let title = env["TJ_DOWNLOAD"], let client = model.client {
                        var query = ItemQuery(types: [.movie, .episode], limit: 1)
                        query.searchTerm = title
                        if let item = try? await client.items(query).items.first { await model.downloads.download(item) }
                    }
                    #endif
                    await model.downloads.sync()
                    await model.car.sync(interactive: true)
                    #if DEBUG
                    // TJ_CAR_PAIR=<code>: pairs with the box found without typing (a stub's fixed code);
                    // TJ_CAR_PAIR=start only asks the box for a code, for a screenshot of the code field.
                    if let code = ProcessInfo.processInfo.environment["TJ_CAR_PAIR"], case .needsPairing = model.car.state {
                        await model.car.startPairing()
                        if code != "start" { await model.car.pair(code: code) }
                    }
                    #endif
                }
                // A download that finishes goes to the car from `Downloads.onFinished` (AppModel),
                // in the foreground or not.
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        // Opened while locked before the first unlock, the restore found no token
                        // (quietly: coming back mid sign-in must not reset the sign-in screen).
                        if model.session.client == nil { model.session.restore(quietly: true) }
                        CarUploadManager.shared.setForeground(true)
                        Task {
                            await model.reachability.check()
                            await model.downloads.sync()
                            await model.car.sync(interactive: true)
                            model.car.keepLooking()
                        }
                    case .background:
                        CarUploadManager.shared.setForeground(false)
                        model.car.stopLooking()
                        DownloadManager.shared.scheduleRefresh()
                    default: break
                    }
                }
                // Signed in (also as someone else, after the server ended a session): the downloads are
                // checked against the account at once, not at the next return to the app.
                .onChange(of: signedInAs) { _, account in
                    if account != nil { Task { await model.downloads.sync() } }
                }
                // Swiped away from the app switcher mid-film (background audio keeps the app
                // running): tell the server, or it keeps transcoding for nobody.
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                    model.player.stopForTermination()
                }
        }
    }
}

/// Sign-in until there is a session, then the tabs.
struct PhoneRootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.session.state {
        case .serverEntry(let prefill, let error):
            ServerEntryView(prefill: prefill, error: error)
        case .signIn(let server, let username, let error):
            SignInView(server: server, username: username, error: error)
        case .signedIn(let session):
            PhoneTabsView(session: session, savedLibraries: (model.library as? CachedLibrary)?.savedLibraries ?? [])
        }
    }
}
