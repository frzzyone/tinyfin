import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if !os(tvOS)
import CarSync
#endif
import JellyfinKit
import Observation
import PlayerCore

/// App-wide state: the session, preferences, and the single playback controller.
@MainActor
@Observable
final class AppModel {
    static let playerWindowID = "player"

    let preferences: AppPreferences
    let session: SessionModel
    let player: PlaybackController
    #if os(iOS)
    let downloads = Downloads(store: DownloadStore(), server: { nil }, probe: MediaFileInfo.read)
    let reachability = ServerReachability()
    /// The car box, kept in step with the downloads.
    let car: CarSyncModel
    @ObservationIgnored private var cache: (client: JellyfinClient, library: CachedLibrary)?
    #endif

    #if !os(iOS)
    @ObservationIgnored private var homeCache: (client: JellyfinClient, library: CachedLibrary)?
    #endif

    init() {
        // Artwork: Jellyfin sends tagged images as immutable for a year, but the default cache
        // (a few MB) has dropped a row's posters by the time it scrolls back.
        URLCache.shared = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        #if os(tvOS)
        // Shared with the Top Shelf extension.
        var preferences = AppPreferences(defaults: TVShared.defaults)
        #else
        var preferences = AppPreferences()
        #endif
        var tokens: TokenStore = KeychainTokenStore()
        #if os(macOS) && DEBUG
        // Screenshot hook: TJ_SERVER=<address> TJ_USER=<name> signs in with an empty password (the
        // demo server's account), kept in memory and in its own defaults, so the real sign-in and
        // settings are left alone.
        if ProcessInfo.processInfo.environment["TJ_SERVER"] != nil {
            let defaults = UserDefaults(suiteName: "app.tinyjellyfin.debug-session")!
            defaults.removePersistentDomain(forName: "app.tinyjellyfin.debug-session")
            preferences = AppPreferences(defaults: defaults)
            tokens = InMemoryTokenStore()
        }
        #endif
        self.preferences = preferences
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        session = SessionModel(tokens: tokens, preferences: preferences,
                               deviceName: Self.deviceName, appVersion: version)
        player = PlaybackController(engineFactory: { FFmpegEngine() }, preferences: preferences,
                                    capabilities: PlaybackCapabilities(EngineCapabilities.current()))
        #if os(iOS)
        car = CarSyncModel(downloads: downloads, tokens: KeychainTokenStore(), account: { nil })
        #endif
        FFmpegLog.configure()
        #if os(iOS)
        let capabilities = PlaybackCapabilities(EngineCapabilities.current())
        downloads.server = { [weak self] in
            self?.restoreIfNeeded()
            return self?.session.client.map { JellyfinDownloadServer(client: $0, capabilities: capabilities) }
        }
        car.account = { [weak self] in
            // The server's address: known offline too (its /System/Info id needs the server).
            self?.restoreIfNeeded()
            guard let client = self?.client, let userId = client.userId else { return nil }
            return CarAccount(serverId: client.baseURL.absoluteString, userId: userId)
        }
        car.deviceName = Self.deviceName
        car.bonjour = { await CarDiscovery.browse() }
        car.wifiSubnet = { CarDiscovery.wifiSubnet() }
        CarSyncModel.current = car
        CarSyncModel.keepAlive = { BackgroundTime.begin($0) }
        // A download finished (also while the app is in the background, woken by iOS for it):
        // send it to the car if the car is around. Not interactive: never asks to pair from there.
        downloads.onFinished = { [weak self] in
            guard let car = self?.car, car.isPaired else { return }
            let interactive = UIApplication.shared.applicationState == .active
            Task { await car.sync(interactive: interactive) }
        }
        reachability.probe = { [weak self] in
            // Signed out, there is no server to be offline from.
            guard let client = self?.client else { return true }
            return await ServerReachability.answers(client)
        }
        #endif
    }

    var client: JellyfinClient? { session.client }

    #if os(iOS)
    /// Signs in from the stored session if that hasn't happened yet: a process launched in the
    /// background before the phone's first unlock couldn't read the token then.
    func restoreIfNeeded() {
        if session.client == nil { session.restore(quietly: true) }
    }
    #endif

    /// What the browsing pages load through. On the iPhone, saved on the phone to browse offline
    /// (`CachedLibrary`); on the Mac and Apple TV, the server itself.
    var library: LibraryService? {
        #if os(iOS)
        guard let client, let userId = client.userId else { return nil }
        if let cache, cache.client === client { return cache.library }
        let library = CachedLibrary(base: client, folder: CachedLibrary.folder(server: client.baseURL, userId: userId),
                                    reachability: reachability) { [downloads] in
            downloads.records.filter(\.isDone).map(\.item)
        }
        cache = (client, library)
        return library
        #else
        client
        #endif
    }

    #if !os(iOS)
    /// On the Mac and Apple TV, what Home and a series page load through: the server, with each answer kept
    /// so the next launch or visit shows them at once (`showSaved()`). The kept answers never stand in for the
    /// server: when it can't be reached that is an error, as before.
    var homeLibrary: CachedLibrary? {
        guard let client, let userId = client.userId else { return nil }
        if let homeCache, homeCache.client === client { return homeCache.library }
        let library = CachedLibrary(base: client, folder: CachedLibrary.folder(server: client.baseURL, userId: userId),
                                    reachability: ServerReachability(), downloaded: { [] }, fallsBack: false)
        homeCache = (client, library)
        return library
    }
    #endif

    #if os(iOS)
    /// Offline, a film or episode that isn't on the phone, or a series with none of its episodes
    /// on it: cards dim it as Not downloaded.
    func isNotDownloadedOffline(_ item: BaseItem) -> Bool {
        guard reachability.isOffline || !downloads.isOnline else { return false }
        if item.type == .series { return !downloads.records.contains { $0.isDone && $0.item.seriesId == item.id } }
        return item.type?.isPlayable == true && downloads.record(item.id)?.isDone != true
    }

    /// Offline, Home leads with what the downloads can play.
    var offlineHome: OfflineHome? {
        reachability.isOffline ? OfflineHome(downloads: downloads.records.filter(\.isDone).map(\.item)) : nil
    }
    #endif

    /// What the server's device list shows for this machine.
    private static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }

    /// Starts playback of an item in the player window (one playback at a time).
    func play(_ item: BaseItem, resume: Bool) {
        #if DEBUG
        debugAutoEnd()
        #endif
        #if os(iOS)
        // A downloaded title plays from the phone, connected or not.
        if let local = downloads.playbackService(for: item) {
            downloads.playingId = item.id
            player.start(item: item, resume: resume, service: local)
            return
        }
        #endif
        guard let client else { return }
        player.start(item: item, resume: resume, service: JellyfinPlaybackService(client: client))
    }

    /// The end screen's Next Episode: the episode after the one that played, from the phone when it is there,
    /// carried on from where it was left if it was started before.
    func playNext() {
        guard let next = player.upNext else { return }
        play(next, resume: true)
    }

    #if DEBUG
    @ObservationIgnored private var autoNextDone = false

    /// TJ_AUTOEND=<seconds>: that long after a title starts (and once it plays), jump to 3 s before its end, to see
    /// the end screen.
    /// With TJ_AUTONEXT=1 the first end screen's Next Episode is then pressed, once.
    private func debugAutoEnd() {
        let env = ProcessInfo.processInfo.environment
        guard let wait = env["TJ_AUTOEND"].flatMap(Double.init) else { return }
        Task {
            try? await Task.sleep(for: .seconds(wait))
            var tries = 0
            while tries < 120, !(player.status == .playing && player.duration > 10) {
                try? await Task.sleep(for: .seconds(0.5))
                tries += 1
            }
            guard player.status == .playing, player.duration > 10 else { return }
            await player.seek(to: player.duration - 3)
            guard env["TJ_AUTONEXT"] != nil, !autoNextDone else { return }
            tries = 0
            while tries < 60, !(player.status == .ended && player.upNext != nil) {
                try? await Task.sleep(for: .seconds(0.5))
                tries += 1
            }
            guard player.status == .ended, player.upNext != nil else { return }
            try? await Task.sleep(for: .seconds(4))   // long enough to capture the end screen
            autoNextDone = true
            playNext()
        }
    }
    #endif

    /// Signs out; on the iPhone, downloads and saved pages go too, after what was watched is sent.
    func signOut() async {
        #if os(iOS)
        await downloads.signOut()
        #endif
        CachedLibrary.clear()
        await session.signOut()
    }
}

extension PlaybackCapabilities {
    /// What we tell the server we can play, from what the engine reports for this Mac.
    init(_ engine: EngineCapabilities) {
        self.init(av1: engine.av1, hevc10Bit: engine.hevc, dolbyVision: engine.dolbyVision)
    }
}
