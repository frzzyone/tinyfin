import CarSync
import Foundation

/// The iPhone's `CarUploadTransfer`: one background `URLSession` that sends videos to the car box
/// one at a time and keeps going while the app is suspended or the phone is locked. What is queued
/// is also written down (`car-uploads.json`), so a relaunch can retry or reorder it.
final class CarUploadManager: NSObject, CarUploadTransfer, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = CarUploadManager()
    static let sessionIdentifier = "app.tinyjellyfin.Tinyfin.car"
    static let maxAttempts = 3

    @MainActor weak var model: CarSyncModel?
    /// Handed over by the app delegate when iOS wakes the app for this session's events.
    @MainActor var backgroundCompletion: (() -> Void)?

    struct Entry: Codable, Equatable {
        var itemId: String
        var path: String
        var file: URL
        var size: Int64
        var attempts = 1
    }

    private let lock = NSLock()
    private var entries: [Entry]
    private var bodies: [Int: Data] = [:]
    private var lastProgress: [String: Date] = [:]
    private let ledger: URL
    /// The paired box, as of the last sync. Not written down: the token stays in the Keychain, and
    /// after a relaunch the next sync hands its client over again.
    private var client: CarClient?

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        // The box is on the hotspot or the car's Wi-Fi, never behind cellular.
        configuration.allowsCellularAccess = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    override init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        ledger = support.appendingPathComponent("car-uploads.json")
        entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: ledger))) ?? []
        super.init()
    }

    /// Connects to the session and its uploads from earlier launches.
    @MainActor func activate(_ model: CarSyncModel) {
        self.model = model
        model.transfer = self
        _ = session
    }

    private static func description(_ itemId: String) -> String { itemId + ".video" }

    private func save() {
        try? JSONEncoder().encode(entries).write(to: ledger, options: .atomic)
    }

    // MARK: CarUploadTransfer

    func queued() async -> [String: Int64] {
        let tasks = await session.allTasks
        return lock.withLock {
            var result: [String: Int64] = [:]
            for task in tasks {
                guard let id = task.taskDescription.map({ String($0.prefix(32)) }), task.state != .completed,
                      let entry = entries.first(where: { $0.itemId == id }) else { continue }
                result[id] = max(0, entry.size - task.countOfBytesSent)
            }
            return result
        }
    }

    func enqueue(_ uploads: [CarUpload], client: CarClient) {
        let new = uploads.map { upload in
            Entry(itemId: upload.itemId, path: upload.path, file: upload.file.url, size: upload.file.size)
        }
        lock.withLock {
            self.client = client
            entries.removeAll { entry in new.contains { $0.itemId == entry.itemId } }
            entries += new
            save()
        }
        for entry in new { start(entry) }
    }

    func prioritize(_ itemId: String) async {
        let tasks = await session.allTasks.filter { $0.state != .completed }
        let running = tasks.first { $0.countOfBytesSent > 0 }
        if running?.taskDescription == Self.description(itemId) { return }
        // A video nearly sent is let finish; the rest wait behind the wanted one.
        if let running, running.countOfBytesExpectedToSend > 0,
           Double(running.countOfBytesSent) / Double(running.countOfBytesExpectedToSend) > 0.8 {
            return
        }
        let order: [Entry] = lock.withLock {
            guard let wanted = entries.firstIndex(where: { $0.itemId == itemId }) else { return [] }
            let entry = entries.remove(at: wanted)
            entries.insert(entry, at: 0)
            save()
            return entries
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
        session.getAllTasks { $0.forEach { $0.cancel() } }
    }

    /// False when there is no client yet (relaunched without a sync since).
    @discardableResult
    private func start(_ entry: Entry) -> Bool {
        guard let client = lock.withLock({ client }) else { return false }
        let task = session.uploadTask(with: client.request(forUploadOf: entry.path, size: entry.size), fromFile: entry.file)
        task.taskDescription = Self.description(entry.itemId)
        task.resume()
        return true
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { bodies[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let id = task.taskDescription.map({ String($0.prefix(32)) }), totalBytesExpectedToSend > 0 else { return }
        let due = lock.withLock {
            guard Date().timeIntervalSince(lastProgress[id] ?? .distantPast) > 0.5 else { return false }
            lastProgress[id] = Date()
            return true
        }
        guard due else { return }
        let fraction = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        Task { @MainActor in self.model?.uploadProgress(id, fraction: fraction) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription.map({ String($0.prefix(32)) }) else { return }
        let body = lock.withLock { bodies.removeValue(forKey: task.taskIdentifier) }
        if let error = error as NSError?, error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        var outcome: CarError?
        if let status {
            outcome = CarClient.outcome(status: status, body: body)
        } else {
            // No answer: the connection broke. Try again, a few times.
            let retry: Entry? = lock.withLock {
                guard let index = entries.firstIndex(where: { $0.itemId == id }), entries[index].attempts < Self.maxAttempts else { return nil }
                entries[index].attempts += 1
                save()
                return entries[index]
            }
            if let retry, start(retry) { return }
            outcome = .connection(error?.localizedDescription ?? "no answer")
        }
        let entry: Entry? = lock.withLock {
            lastProgress[id] = nil
            guard let index = entries.firstIndex(where: { $0.itemId == id }) else { return nil }
            let entry = entries.remove(at: index)
            save()
            return entry
        }
        guard let entry else { return }
        Task { @MainActor in
            self.model?.uploadFinished(id, path: entry.path, size: entry.size, error: outcome)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }
}
