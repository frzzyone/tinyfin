import CarSync
import Foundation
import JellyfinKit
import Observation
import PlayerCore

/// Sends videos to the car box: on the iPhone a background `URLSession` (`CarUploadManager`) that
/// carries on while the app is suspended. It reports back through `CarSyncModel.uploadProgress`
/// and `uploadFinished`.
protocol CarUploadTransfer: AnyObject {
    /// Item ids in the session (sending or waiting), with the bytes each will still send.
    func queued() async -> [String: Int64]
    func enqueue(_ uploads: [CarUpload], client: CarClient)
    /// Sends `itemId` next: stops the video being sent unless it is more than 80% sent, and queues
    /// it again after.
    func prioritize(_ itemId: String) async
    func cancelAll()
}

/// Keeps the car box's library in step with the phone's downloads (openspec car-sync): finds and
/// pairs the box, runs syncs, and holds what the Downloads tab shows about the car.
@MainActor
@Observable
final class CarSyncModel {
    enum State: Equatable {
        /// Never paired: nothing about the car is shown.
        case none
        case searching
        case waitingForCar
        /// Found a box this phone has no token for. `pairing` once the car shows a code.
        case needsPairing(pairing: Bool, problem: String?)
        case syncing
        case ready
        /// The car was filled by another server or user.
        case anotherAccount
        case confirmRemoval(count: Int, total: Int)
        case full
        case failed(String)
    }

    /// The app's one model, for the Sync to Car intent (which runs without the app's views).
    static weak var current: CarSyncModel?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var againInteractive = false
    /// A confirmation tapped while a sync was running (Remove from car, Replace): it goes with the run after.
    @ObservationIgnored private var againConfirmRemoval = false
    @ObservationIgnored private var againReplace = false
    /// Keeps the app running until a sync is done (the iPhone sets it: `BackgroundTime`); returns
    /// what ends that.
    static var keepAlive: (@MainActor (String) -> () -> Void)?

    private(set) var state: State
    /// The car's files, from the last sync and the uploads finished since. Kept across launches, so
    /// a title stays In car while the car is off.
    private(set) var carFiles: [String: Int64] = [:] {
        didSet { defaults.set(try? JSONEncoder().encode(carFiles), forKey: Key.files) }
    }
    private(set) var freeBytes: Int64?
    /// Fraction sent, for videos being sent now.
    private(set) var sending: [String: Double] = [:]
    private(set) var sendingRate: [String: Double] = [:]
    /// Files handed to the background transfer and not answered yet.
    private(set) var queuedPaths: Set<String> = []
    /// Titles with files still to send.
    var queuedIds: Set<String> { Set(queuedPaths.map { String($0.prefix(32)) }) }
    /// The run of files being sent, for the Car section's bar: the bytes each will still send, and
    /// the bytes the run had to send in all. A run ends when nothing is left of it.
    private var bytesLeft: [String: Int64] = [:]
    private var runBytes: Int64 = 0
    private(set) var waitingForSpace: Set<String> = []
    private(set) var couldntSend: [String: String] = [:]
    var isPaired: Bool { pairedBoxId != nil }

    @ObservationIgnored private let downloads: Downloads
    @ObservationIgnored private let tokens: TokenStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored weak var transfer: CarUploadTransfer?
    /// The signed-in account (server address and user id); nil when signed out.
    @ObservationIgnored var account: () -> CarAccount?
    /// Where to look for the box, in turn: what Bonjour finds; the hotspot's addresses (with the
    /// last one it answered on); every address of the Wi-Fi network. The app sets the first and
    /// last (`CarDiscovery`); tests leave them empty.
    @ObservationIgnored var bonjour: () async -> [URL] = { [] }
    @ObservationIgnored var candidates: () -> [URL]
    @ObservationIgnored var wifiSubnet: () -> [URL] = { [] }
    @ObservationIgnored var deviceName = "iPhone"
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var looking: Task<Void, Never>?
    private var boxURL: URL?

    init(downloads: Downloads, tokens: TokenStore, defaults: UserDefaults = .standard,
         account: @escaping () -> CarAccount?, candidates: (() -> [URL])? = nil) {
        self.downloads = downloads
        self.tokens = tokens
        self.defaults = defaults
        self.account = account
        self.candidates = candidates ?? { CarClient.hotspotHosts.map { CarClient.baseURL(host: $0) } }
        state = defaults.string(forKey: Key.boxId) == nil ? .none : .waitingForCar
        carFiles = defaults.data(forKey: Key.files).flatMap { try? JSONDecoder().decode([String: Int64].self, from: $0) } ?? [:]
    }

    private enum Key {
        static let boxId = "car.boxId"
        static let host = "car.lastURL"
        static let files = "car.files"
        static func account(_ boxId: String) -> String { "car.account." + boxId }
        static func token(_ boxId: String) -> String { "car." + boxId }
    }

    private var pairedBoxId: String? { defaults.string(forKey: Key.boxId) }

    // MARK: Syncing

    /// Runs one sync (or waits for the one running). `interactive`: the app is in the foreground,
    /// so pairing and the guards can be offered. `findFor`: how long to keep looking for the box.
    func sync(interactive: Bool, findFor seconds: TimeInterval = 0, confirmRemoval: Bool = false, replace: Bool = false) async {
        // One at a time. One asked for meanwhile (a second download finished) runs once more after,
        // so what it would have sent isn't left for the next wake. `running` covers the runs after
        // too, so a caller waits on it once. (Waiting in a loop on a task that had already
        // finished never gave the main actor back: the app hung and iOS killed it, build 34.)
        if let running {
            again = true
            againInteractive = againInteractive || interactive
            againConfirmRemoval = againConfirmRemoval || confirmRemoval
            againReplace = againReplace || replace
            await running.value
            return
        }
        let release = Self.keepAlive?("Car sync")
        defer { release?() }
        let task = Task {
            var first = true
            repeat {
                // A run after takes whether anyone who asked meanwhile is on screen (to offer pairing).
                let interactive = first ? interactive : againInteractive
                // The first run takes its caller's; any run takes one tapped meanwhile.
                let confirmRemoval = (first && confirmRemoval) || againConfirmRemoval
                let replace = (first && replace) || againReplace
                again = false
                againInteractive = false
                againConfirmRemoval = false
                againReplace = false
                await run(interactive: interactive, findFor: first ? seconds : 0, confirmRemoval: confirmRemoval,
                          replace: replace)
                first = false
            } while again
        }
        running = task
        await task.value
        running = nil
        // Asked for in the moment between the last run's end and here: run it now.
        if again {
            let interactive = againInteractive
            let confirmRemoval = againConfirmRemoval
            let replace = againReplace
            again = false
            againInteractive = false
            againConfirmRemoval = false
            againReplace = false
            await sync(interactive: interactive, confirmRemoval: confirmRemoval, replace: replace)
        }
    }

    private func run(interactive: Bool, findFor seconds: TimeInterval, confirmRemoval: Bool, replace: Bool) async {
        guard let account = account() else { return }
        // A phone that was never paired looks without saying so: the Car section stays hidden until a box is found.
        if state == .waitingForCar { state = .searching }
        guard let (url, info) = await find(for: seconds) else {
            if isPaired { state = .waitingForCar } else { state = .none }
            return
        }
        boxURL = url
        defaults.set(url.absoluteString, forKey: Key.host)
        freeBytes = info.freeBytes
        guard info.boxId == pairedBoxId, let token = try? tokens.token(account: Key.token(info.boxId)) else {
            if interactive { state = .needsPairing(pairing: false, problem: nil) } else { state = isPaired ? .waitingForCar : .none }
            return
        }
        state = .syncing
        let client = CarClient(baseURL: url, token: token)
        do {
            try await sync(client, info: info, account: account, interactive: interactive,
                           confirmRemoval: confirmRemoval, replace: replace)
        } catch CarError.unauthorized {
            try? tokens.deleteToken(account: Key.token(info.boxId))
            state = interactive ? .needsPairing(pairing: false, problem: nil) : .waitingForCar
        } catch CarError.full {
            state = .full
        } catch CarError.connection {
            state = .waitingForCar
        } catch {
            state = .failed("Couldn't sync with the car")
        }
    }

    private func sync(_ client: CarClient, info: CarInfo, account: CarAccount, interactive: Bool,
                      confirmRemoval: Bool, replace: Bool) async throws {
        let listing = try await client.fileList()
        var files = listing.files
        // What was watched in the car: kept on the phone first, then the car is told it's had.
        let events = try await client.played().sorted { $0.seq < $1.seq }
        if let last = events.last {
            downloads.carPlayed(events.map { (itemId: $0.itemId, positionSeconds: Double($0.positionMs) / 1000, played: $0.played) })
            try await client.ack(upToSeq: last.seq)
        }
        let wants = try await client.want()
        let queued = await transfer?.queued() ?? [:]
        let titles = CarTitles.make(downloads.records, store: downloads.store, probe: downloads.probe,
                                    seriesLastPlayed: downloads.seriesLastPlayedLookup())
        let carAccount = (defaults.data(forKey: Key.account(info.boxId))).flatMap { try? JSONDecoder().decode(CarAccount.self, from: $0) }
        let plan = CarPlan.make(.init(titles: titles, carFiles: files, partials: listing.partial ?? [], info: info,
                                      removals: Set(downloads.store.carRemovals),
                                      wants: wants, queued: queued, account: account, carAccount: carAccount,
                                      removalConfirmed: confirmRemoval, replace: replace))
        switch plan.stop {
        case .accountMismatch?:
            state = .anotherAccount
            return
        case let .confirmRemoval(count, total)?:
            state = .confirmRemoval(count: count, total: total)
            return
        case nil:
            break
        }

        var deleted: Set<String> = []
        for path in plan.deletes {
            do {
                try await client.delete(path)
                deleted.insert(path)
            } catch CarError.playing {
                continue   // removed at a later sync
            }
        }
        files.removeAll { deleted.contains($0.path) }
        let removedItems = Set(plan.deletes.map { String($0.prefix(32)) })
        let stillThere = Set(files.map(\.itemId))
        let forget = plan.settledRemovals.union(removedItems.subtracting(stillThere))
        if !forget.isEmpty { downloads.store.carRemovals.removeAll { forget.contains($0) } }

        try await client.putCatalog(plan.catalog)
        defaults.set(try? JSONEncoder().encode(account), forKey: Key.account(info.boxId))

        // Everything goes to the background transfer, title by title: it keeps going with the phone
        // locked, and a tapped title is first in line.
        transfer?.enqueue(plan.uploads, client: client)
        for upload in plan.uploads { couldntSend[upload.itemId] = nil }

        carFiles = Dictionary(files.map { ($0.path, $0.size) }, uniquingKeysWith: { a, _ in a })
        let handed = transfer == nil ? [] : plan.uploads
        count(waiting: queued, handed: handed)
        queuedPaths = Set(queued.keys).union(handed.map(\.path))
        waitingForSpace = Set(plan.waitingForSpace)
        freeBytes = (try? await client.info().freeBytes) ?? freeBytes
        if let want = plan.wantNow {
            PlayerLog.network("Car: \(want) tapped in the car, sending it first")
            await transfer?.prioritize(want)
        }
        state = .ready
    }

    /// While the app is open and the paired car hasn't been found, looks again every 20 s: the
    /// phone isn't told when the box joins its hotspot.
    func keepLooking() {
        looking?.cancel()
        looking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, !Task.isCancelled, self.isPaired, self.state == .waitingForCar else { continue }
                await self.sync(interactive: true)
            }
        }
    }

    func stopLooking() {
        looking?.cancel()
        looking = nil
    }

    private func find(for seconds: TimeInterval) async -> (URL, CarInfo)? {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            if let found = await findOnce() { return found }
            guard Date() < deadline, !Task.isCancelled else { return nil }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    /// Bonjour, then the hotspot (and the last address that answered), then the Wi-Fi network.
    private func findOnce() async -> (URL, CarInfo)? {
        let announced = await bonjour()
        if !announced.isEmpty, let found = await CarClient.find(announced) { return found }
        var urls = candidates()
        if let last = defaults.string(forKey: Key.host).flatMap(URL.init(string:)), !urls.contains(last) { urls.insert(last, at: 0) }
        if let found = await CarClient.find(urls) { return found }
        let subnet = wifiSubnet().filter { !urls.contains($0) }
        return subnet.isEmpty ? nil : await CarClient.find(subnet)
    }

    // MARK: Pairing

    /// Asks the box to show a code.
    func startPairing() async {
        guard let url = boxURL else { return }
        do {
            _ = try await CarClient(baseURL: url).startPairing()
            state = .needsPairing(pairing: true, problem: nil)
        } catch {
            state = .needsPairing(pairing: false, problem: Self.pairingProblem(error))
        }
    }

    /// The code shown on the car screen. Pairing replaces any phone the box had before.
    func pair(code: String) async {
        guard let url = boxURL else { return }
        do {
            let client = CarClient(baseURL: url)
            let token = try await client.pair(code: code, deviceName: deviceName)
            let info = try await client.info()
            try tokens.setToken(token, account: Key.token(info.boxId))
            if let old = pairedBoxId, old != info.boxId { try? tokens.deleteToken(account: Key.token(old)) }
            defaults.set(info.boxId, forKey: Key.boxId)
            // A new pairing empties the car's catalog: this account fills it from now on.
            defaults.removeObject(forKey: Key.account(info.boxId))
            state = .syncing
            await sync(interactive: true)
        } catch {
            let problem = Self.pairingProblem(error)
            state = .needsPairing(pairing: (error as? CarError) == .badCode, problem: problem)
        }
    }

    static func pairingProblem(_ error: Error) -> String {
        switch error as? CarError {
        case .openApp?: return "Open Tinyfin Car on the car screen"
        case .badCode?: return "That code didn't match. Try again."
        case .codeExpired?: return "The code expired. Ask for a new one."
        case .locked?: return "Too many wrong codes. Pairing is locked for 10 minutes."
        default: return "Couldn't reach the car"
        }
    }

    // MARK: From the uploads

    /// The car's last answer to an upload ("201", or why there was none) and when, shown in
    /// Downloads so a car test can tell from the phone whether requests get through.
    private(set) var lastAnswer: (text: String, at: Date)?

    func noteAnswer(_ text: String, at date: Date = Date()) { lastAnswer = (text, date) }

    /// A video's progress, and the rate it's going at (bytes a second) once measurable. `left`:
    /// the bytes of its file (`path`) still to send.
    func uploadProgress(_ itemId: String, fraction: Double, bytesPerSecond: Double? = nil, path: String? = nil, left: Int64? = nil) {
        sending[itemId] = fraction
        if let bytesPerSecond { sendingRate[itemId] = bytesPerSecond }
        if let path, let left, bytesLeft[path] != nil { bytesLeft[path] = max(0, left) }
    }

    /// Takes a sync's files into the run being sent: those the transfer already had (`waiting`,
    /// with the bytes each will still send) and those just handed to it. Called before
    /// `queuedPaths` changes: with nothing left of the last run, a new one starts.
    private func count(waiting: [String: Int64], handed: [CarUpload]) {
        if queuedPaths.isEmpty {
            bytesLeft = [:]
            runBytes = 0
        }
        // What a progress report said since is newer than the transfer's answer at the sync's start.
        for (path, left) in waiting where bytesLeft[path] == nil {
            bytesLeft[path] = left
            runBytes += left
        }
        for upload in handed {
            let left = max(0, upload.file.size - upload.offset)
            runBytes += left - (bytesLeft[upload.path] ?? 0)   // sent again: what the run has sent stays
            bytesLeft[upload.path] = left
        }
    }

    /// How far the run of files being sent to the car is, by bytes (0 to 1); nil with nothing to send.
    var sendingProgress: Double? {
        guard !queuedPaths.isEmpty, runBytes > 0 else { return nil }
        let left = queuedPaths.reduce(Int64(0)) { $0 + (bytesLeft[$1] ?? 0) }
        return min(1, max(0, 1 - Double(left) / Double(runBytes)))
    }

    func uploadFinished(_ itemId: String, path: String, size: Int64, error: CarError?) {
        queuedPaths.remove(path)
        bytesLeft[path] = nil
        if !queuedIds.contains(itemId) {
            sending[itemId] = nil
            sendingRate[itemId] = nil
        }
        switch error {
        case nil:
            carFiles[path] = size
            couldntSend[itemId] = nil
        case .full?:
            state = .full
            transfer?.cancelAll()
            queuedPaths = []
        case .unauthorized?:
            transfer?.cancelAll()
            queuedPaths = []
            state = .needsPairing(pairing: false, problem: nil)
        case .incomplete?:
            break   // a newer upload of it, or a removal, won
        case let error?:
            couldntSend[itemId] = Self.describe(error)
        }
    }

    static func describe(_ error: CarError) -> String {
        switch error {
        case .playing: return "Playing in the car"
        case .size: return "Its file isn't the expected size"
        case .connection: return "The car went out of reach"
        default: return "Couldn't send"
        }
    }

    // MARK: What the Downloads tab shows

    /// The Car section's line beside its spinner: looking for the box is not yet syncing with it.
    var busyHeadline: String {
        state == .searching ? "Looking for the car…" : "Syncing with the car…"
    }

    /// The Car section's headline once a sync has run: sending, or what still keeps titles out of
    /// the car, and only then "up to date".
    var readyHeadline: String {
        if !queuedIds.isEmpty {
            return queuedIds.count == 1 ? "Sending 1 title to the car" : "Sending \(queuedIds.count) titles to the car"
        }
        if !waitingForSpace.isEmpty {
            return waitingForSpace.count == 1 ? "1 title is waiting for space in the car" : "\(waitingForSpace.count) titles are waiting for space in the car"
        }
        if !couldntSend.isEmpty {
            return couldntSend.count == 1 ? "1 title couldn't be sent" : "\(couldntSend.count) titles couldn't be sent"
        }
        return "Car is up to date"
    }

    /// Which box the phone talks to (its address and the start of its id), for car tests.
    var boxDescription: String? {
        // Before the box is found again, the address it last answered at: the line is there from the start.
        let last = defaults.string(forKey: Key.host).flatMap(URL.init(string:))
        guard let url = boxURL ?? last, let id = pairedBoxId else { return nil }
        return "\(url.host ?? "?") · \(id.prefix(8))"
    }

    /// The Car section's line about the box. Its address is only known to be right while the box
    /// is answering; the rest of the time it is where the box was last seen.
    var boxLine: String? {
        guard let box = boxDescription else { return nil }
        switch state {
        case .syncing, .ready, .full, .anotherAccount, .confirmRemoval: return "Car box: \(box)"
        default: return "Car box last seen at \(box)"
        }
    }

    enum TitleState: Equatable {
        case inCar, sending(Double, bytesPerSecond: Double?), queued, waitingForCar, waitingForSpace, couldntSend(String)
    }

    func titleState(_ record: DownloadRecord) -> TitleState? {
        guard isPaired, record.isDone, let name = CarNames.video(forMediaFile: record.mediaFile) else { return nil }
        let local = (try? downloads.store.file(record.id, record.mediaFile).resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        if let size = carFiles["\(record.id)/\(name)"], let local, size == Int64(local) { return .inCar }
        if let fraction = sending[record.id] { return .sending(fraction, bytesPerSecond: sendingRate[record.id]) }
        if let problem = couldntSend[record.id] { return .couldntSend(problem) }
        if waitingForSpace.contains(record.id) { return .waitingForSpace }
        // Handed to the uploads while the car is there, not started yet.
        if queuedIds.contains(record.id), state == .ready || state == .syncing { return .queued }
        return .waitingForCar
    }

    /// Forgets the car (the user chose to pair with another, or wants it gone).
    func forget() {
        if let id = pairedBoxId { try? tokens.deleteToken(account: Key.token(id)) }
        defaults.removeObject(forKey: Key.boxId)
        transfer?.cancelAll()
        carFiles = [:]
        state = .none
    }
}
