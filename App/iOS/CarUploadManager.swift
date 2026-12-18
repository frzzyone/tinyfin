import CarSync
import Foundation
import PlayerCore
import UIKit

/// The iPhone's `CarUploadTransfer`. Two lanes: large files (videos, big picture subtitles) one at a
/// time, as the box takes one large upload at a time; small ones (posters, subtitles) a few at once.
/// While the app is open they go through ordinary sessions: the first car tests showed background
/// uploads never reaching the box, while ordinary requests did. When the app leaves the foreground,
/// what's left moves to background sessions (allowed on any network: the box is on a local Wi-Fi
/// or the hotspot, and a background session told "no cellular" waited forever there), and back
/// when it returns. What is queued is written down (`car-uploads.json`) for retries and reordering.
final class CarUploadManager: NSObject, CarUploadTransfer, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = CarUploadManager()
    static let largeIdentifier = "app.tinyjellyfin.Tinyfin.car"
    static let smallIdentifier = "app.tinyjellyfin.Tinyfin.car.small"
    static let sessionIdentifiers: Set<String> = [largeIdentifier, smallIdentifier]
    static let maxAttempts = 3

    @MainActor weak var model: CarSyncModel?
    /// Handed over by the app delegate when iOS wakes the app for these sessions' events.
    @MainActor var backgroundCompletion: [String: () -> Void] = [:]

    struct Entry: Codable, Equatable {
        var itemId: String
        var path: String
        var file: URL
        var size: Int64
        var attempts = 1
        var isLarge: Bool { size >= CarUpload.largeBytes }
    }

    private let lock = NSLock()
    /// In sending order; the large session takes them in this order.
    private var entries: [Entry]
    private var bodies: [Int: Data] = [:]
    private var lastProgress: [String: Date] = [:]
    /// When each upload's body started going out, and how much had gone then (a resumed task
    /// counts from where it picked up), for the rate.
    private var started: [String: (date: Date, bytes: Int64)] = [:]
    private let ledger: URL
    /// The paired box, as of the last sync. Not written down: the token stays in the Keychain, and
    /// after a relaunch the next sync hands its client over again.
    private var client: CarClient?

    private lazy var large: URLSession = makeSession(Self.largeIdentifier, connections: 1)
    private lazy var small: URLSession = makeSession(Self.smallIdentifier, connections: 4)
    private lazy var liveLarge: URLSession = makeSession(nil, connections: 1)
    private lazy var liveSmall: URLSession = makeSession(nil, connections: 4)
    /// The app is in the foreground: send through the ordinary sessions.
    private var foreground = true

    /// A background session for `identifier`, an ordinary one for nil.
    private func makeSession(_ identifier: String?, connections: Int) -> URLSession {
        let configuration = identifier.map(URLSessionConfiguration.background(withIdentifier:)) ?? .default
        configuration.httpMaximumConnectionsPerHost = connections
        configuration.timeoutIntervalForRequest = 120
        if identifier != nil {
            configuration.isDiscretionary = false
            configuration.sessionSendsLaunchEvents = true
        }
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    private var allSessions: [URLSession] { [liveLarge, liveSmall, large, small] }

    /// The app came to the foreground or left it: what's still to send moves to the other sessions.
    /// Moving restarts a file (the box has no resume), so it happens only on the switch.
    func setForeground(_ isForeground: Bool) {
        let changed: Bool = lock.withLock {
            defer { foreground = isForeground }
            return foreground != isForeground
        }
        guard changed else { return }
        let from = isForeground ? [large, small] : [liveLarge, liveSmall]
        Task {
            var moved: Set<String> = []
            for session in from {
                for task in await session.allTasks where task.state != .completed {
                    if let path = task.taskDescription { moved.insert(path) }
                    task.cancel()   // its cancellation is ignored; it starts again below
                }
            }
            let entries = lock.withLock { self.entries.filter { moved.contains($0.path) } }
            for entry in entries { start(entry) }
        }
    }

    override init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        ledger = support.appendingPathComponent("car-uploads.json")
        entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: ledger))) ?? []
        super.init()
    }

    /// Connects to the sessions and their uploads from earlier launches.
    @MainActor func activate(_ model: CarSyncModel) {
        self.model = model
        // Launched in the background (the Sync to Car intent, a session event): background sessions.
        lock.withLock { foreground = UIApplication.shared.applicationState != .background }
        model.transfer = self
        _ = large
        _ = small
    }

    private func save() {
        try? JSONEncoder().encode(entries).write(to: ledger, options: .atomic)
    }

    private func entry(for task: URLSessionTask) -> Entry? {
        guard let path = task.taskDescription else { return nil }
        return lock.withLock { entries.first { $0.path == path } }
    }

    // MARK: CarUploadTransfer

    func queued() async -> [String: Int64] {
        var tasks: [URLSessionTask] = []
        for session in allSessions { tasks += await session.allTasks }
        return lock.withLock {
            var result: [String: Int64] = [:]
            for task in tasks where task.state != .completed {
                guard let path = task.taskDescription, let entry = entries.first(where: { $0.path == path }) else { continue }
                result[path] = max(0, entry.size - task.countOfBytesSent)
            }
            return result
        }
    }

    func enqueue(_ uploads: [CarUpload], client: CarClient) {
        let new = uploads.map { Entry(itemId: $0.itemId, path: $0.path, file: $0.file.url, size: $0.file.size) }
        lock.withLock {
            self.client = client
            entries.removeAll { entry in new.contains { $0.path == entry.path } }
            entries += new
            save()
        }
        for entry in new { start(entry) }
    }

    /// Small files go at once anyway; only the large queue is reordered.
    func prioritize(_ itemId: String) async {
        let lane = lock.withLock { foreground } ? liveLarge : large
        let tasks = await lane.allTasks.filter { $0.state != .completed }
        let running = tasks.first { $0.countOfBytesSent > 0 }
        if let running, let entry = entry(for: running), entry.itemId == itemId { return }
        // A video nearly sent is let finish; the rest wait behind the wanted one.
        if let running, running.countOfBytesExpectedToSend > 0,
           Double(running.countOfBytesSent) / Double(running.countOfBytesExpectedToSend) > 0.8 {
            return
        }
        let order: [Entry] = lock.withLock {
            guard entries.contains(where: { $0.itemId == itemId && $0.isLarge }) else { return [] }
            let wanted = entries.filter { $0.itemId == itemId }
            entries = wanted + entries.filter { $0.itemId != itemId }
            save()
            return entries.filter(\.isLarge)
        }
        guard !order.isEmpty else { return }
        for task in tasks { task.cancel() }   // their cancellation is ignored: they start again below
        for entry in order { start(entry) }
    }

    func cancelAll() {
        lock.withLock {
            entries = []
            save()
        }
        for session in allSessions { session.getAllTasks { $0.forEach { $0.cancel() } } }
    }

    /// False when there is no client yet (relaunched without a sync since).
    @discardableResult
    private func start(_ entry: Entry) -> Bool {
        guard let (client, foreground) = lock.withLock({ client.map { ($0, foreground) } }) else { return false }
        let session = entry.isLarge ? (foreground ? liveLarge : large) : (foreground ? liveSmall : small)
        let task = session.uploadTask(with: client.request(forUploadOf: entry.path, size: entry.size), fromFile: entry.file)
        task.taskDescription = entry.path
        task.resume()
        return true
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { bodies[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    /// Progress is shown for videos (the large ones); small files are done in a moment.
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let entry = entry(for: task), totalBytesExpectedToSend > 0 else { return }
        let now = Date()
        let (due, rate): (Bool, Double?) = lock.withLock {
            let start = started[entry.path] ?? (now, totalBytesSent - bytesSent)
            started[entry.path] = start
            guard session === large || session === liveLarge, now.timeIntervalSince(lastProgress[entry.path] ?? .distantPast) > 0.5 else { return (false, nil) }
            lastProgress[entry.path] = now
            let elapsed = now.timeIntervalSince(start.date)
            return (true, elapsed > 1 ? Double(totalBytesSent - start.bytes) / elapsed : nil)
        }
        guard due else { return }
        let fraction = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        Task { @MainActor in self.model?.uploadProgress(entry.itemId, fraction: fraction, bytesPerSecond: rate) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let path = task.taskDescription else { return }
        let body = lock.withLock { bodies.removeValue(forKey: task.taskIdentifier) }
        if let error = error as NSError?, error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        var outcome: CarError?
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let answer = status.map { "\($0)" } ?? (error?.localizedDescription ?? "no answer")
        Task { @MainActor in self.model?.noteAnswer(answer) }
        if let status {
            outcome = CarClient.outcome(status: status, body: body)
        } else {
            // No answer: the connection broke. Try again, a few times.
            let retry: Entry? = lock.withLock {
                guard let index = entries.firstIndex(where: { $0.path == path }), entries[index].attempts < Self.maxAttempts else { return nil }
                entries[index].attempts += 1
                save()
                return entries[index]
            }
            if let retry, start(retry) { return }
            outcome = .connection(error?.localizedDescription ?? "no answer")
        }
        let start = lock.withLock { started.removeValue(forKey: path) }
        if let start, let entry = entry(for: task) {
            let elapsed = Date().timeIntervalSince(start.date)
            let bytes = task.countOfBytesSent - start.bytes
            let rate = elapsed > 0 ? Double(bytes) / elapsed / 1_000_000 : 0
            PlayerLog.network("Car: \(entry.path) \(bytes) bytes in \(String(format: "%.1f", elapsed)) s (\(String(format: "%.2f", rate)) MB/s), "
                              + (outcome.map { "\($0)" } ?? "done"))
        }
        let entry: Entry? = lock.withLock {
            lastProgress[path] = nil
            guard let index = entries.firstIndex(where: { $0.path == path }) else { return nil }
            let entry = entries.remove(at: index)
            save()
            return entry
        }
        guard let entry else { return }
        Task { @MainActor in
            self.model?.uploadFinished(entry.itemId, path: entry.path, size: entry.size, error: outcome)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier ?? ""
        Task { @MainActor in
            self.backgroundCompletion.removeValue(forKey: identifier)?()
        }
    }
}
