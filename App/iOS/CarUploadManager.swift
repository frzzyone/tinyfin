import CarSync
import Foundation
import PlayerCore
import UIKit

/// The iPhone's `CarUploadTransfer`. Two lanes: large files (videos, big picture subtitles) one at a
/// time, as the box takes one large upload at a time; small ones (posters, subtitles) a few at once.
/// While the app is open they go through ordinary sessions; when it leaves the foreground, what's
/// left moves to background sessions (allowed on any network: the box is on a local Wi-Fi or the
/// hotspot, and a background session told "no cellular" waited forever there), and back when it
/// returns. A large upload cut short resumes where the box got to (contract v1.2): background
/// uploads can only send whole files, so the rest of the file is copied to a slice first.
/// What is queued is written down (`car-uploads.json`) for retries and reordering.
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
        /// The file's path inside Application Support: the app's container can move on an update,
        /// and a task given a path that no longer exists sends an empty body.
        var file: String
        var size: Int64
        /// Where the upload starts: the bytes the box already holds.
        var offset: Int64 = 0
        var attempts = 1
        var isLarge: Bool { size >= CarUpload.largeBytes }
    }

    private let lock = NSLock()
    /// In sending order; the large session takes them in this order.
    private var entries: [Entry]
    private var bodies: [Int: Data] = [:]
    /// Resumed uploads in the ordinary sessions: which file, from where (`needNewBodyStream`).
    private var streams: [String: (url: URL, offset: Int64)] = [:]
    private var lastProgress: [String: Date] = [:]
    /// When each upload's body started going out, and how much had gone then, for the rate.
    private var started: [String: (date: Date, bytes: Int64)] = [:]
    private let ledger: URL
    private let support: URL
    private let slices: URL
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

    override init() {
        support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        ledger = support.appendingPathComponent("car-uploads.json")
        slices = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("car-slices", isDirectory: true)
        entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: ledger))) ?? []
        super.init()
    }

    /// Connects to the sessions. Opened on screen, it also drops what earlier launches left queued:
    /// such tasks can point at files the app no longer has, and the sync queues afresh, resuming
    /// whatever the box kept. Woken in the background, it leaves them to finish.
    @MainActor func activate(_ model: CarSyncModel) {
        self.model = model
        let isForeground = UIApplication.shared.applicationState != .background
        lock.withLock { foreground = isForeground }
        model.transfer = self
        _ = large
        _ = small
        if isForeground { cancelAll() }
    }

    private func save() {
        try? JSONEncoder().encode(entries).write(to: ledger, options: .atomic)
    }

    private func entry(for task: URLSessionTask) -> Entry? {
        guard let path = task.taskDescription else { return nil }
        return lock.withLock { entries.first { $0.path == path } }
    }

    private func fileURL(_ entry: Entry) -> URL { support.appendingPathComponent(entry.file) }

    private func relative(_ url: URL) -> String? {
        let base = support.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }

    /// The rest of `path` from `offset`, for a background upload. Named by the offset, so a retry
    /// from the same point reuses it instead of copying the rest again.
    private func sliceURL(_ path: String, offset: Int64) -> URL {
        slices.appendingPathComponent(path.replacingOccurrences(of: "/", with: "_") + ".\(offset).rest")
    }

    private func removeSlices(_ path: String) {
        let prefix = path.replacingOccurrences(of: "/", with: "_") + "."
        for name in (try? FileManager.default.contentsOfDirectory(atPath: slices.path)) ?? [] where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: slices.appendingPathComponent(name))
        }
    }

    // MARK: CarUploadTransfer

    func queued() async -> [String: Int64] {
        var tasks: [URLSessionTask] = []
        for session in allSessions { tasks += await session.allTasks }
        return lock.withLock {
            var result: [String: Int64] = [:]
            for task in tasks where task.state != .completed {
                guard let path = task.taskDescription, let entry = entries.first(where: { $0.path == path }) else { continue }
                result[path] = max(0, entry.size - entry.offset - task.countOfBytesSent)
            }
            return result
        }
    }

    func enqueue(_ uploads: [CarUpload], client: CarClient) {
        let new = uploads.compactMap { upload in
            relative(upload.file.url).map { Entry(itemId: upload.itemId, path: upload.path, file: $0, size: upload.file.size, offset: upload.offset) }
        }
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
        for task in tasks { task.cancel() }   // their cancellation is ignored: they resume below
        await restart(order)
    }

    func cancelAll() {
        lock.withLock {
            entries = []
            save()
        }
        for session in allSessions { session.getAllTasks { $0.forEach { $0.cancel() } } }
        try? FileManager.default.removeItem(at: slices)
    }

    /// The app came to the foreground or left it: what's still to send moves to the other sessions,
    /// resuming where the box got to.
    @MainActor func setForeground(_ isForeground: Bool) {
        let changed: Bool = lock.withLock {
            defer { foreground = isForeground }
            return foreground != isForeground
        }
        guard changed else { return }
        let from = isForeground ? [large, small] : [liveLarge, liveSmall]
        // Leaving the foreground (or locking) suspends the app in seconds: without asking for time,
        // the uploads were cancelled here and never started again in the background sessions.
        let release = BackgroundTime.begin("Car uploads to the background")
        Task {
            defer { release() }
            var moved: Set<String> = []
            for session in from {
                for task in await session.allTasks where task.state != .completed {
                    if let path = task.taskDescription { moved.insert(path) }
                    task.cancel()   // its cancellation is ignored; it resumes below
                }
            }
            await restart(lock.withLock { entries.filter { moved.contains($0.path) } })
        }
    }

    /// Starts `entries` again, each from what the box kept of it (its `partial`), or from 0.
    private func restart(_ restarting: [Entry]) async {
        guard !restarting.isEmpty else { return }
        let client = lock.withLock { self.client }
        let partials = (try? await client?.fileList())?.partial ?? []
        for var entry in restarting {
            let kept = partials.first { $0.path == entry.path && $0.total == entry.size }
            entry.offset = kept?.received ?? 0
            lock.withLock {
                if let index = entries.firstIndex(where: { $0.path == entry.path }) { entries[index].offset = entry.offset }
                save()
            }
            start(entry)
        }
    }

    /// False when it couldn't start (no client yet after a relaunch, or the file isn't what was
    /// planned: never send a body that isn't the file).
    @discardableResult
    private func start(_ entry: Entry) -> Bool {
        guard let (client, foreground) = lock.withLock({ client.map { ($0, foreground) } }) else { return false }
        let url = fileURL(entry)
        let onDisk = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? -1
        guard onDisk == entry.size, entry.size > 0 else {
            PlayerLog.network("Car: \(entry.path) not sent: \(onDisk) bytes on the phone, \(entry.size) planned")
            finish(entry.path, error: .size(expected: entry.size))
            return false
        }
        var offset = entry.offset
        let session = entry.isLarge ? (foreground ? liveLarge : large) : (foreground ? liveSmall : small)
        let task: URLSessionUploadTask
        if offset > 0 && foreground {
            // An ordinary session reads the file from the offset (`needNewBodyStream`): no copy.
            task = session.uploadTask(withStreamedRequest: client.request(forUploadOf: entry.path, size: entry.size, offset: offset))
            lock.withLock { streams[entry.path] = (url, offset) }
        } else {
            // A background session sends whole files only, so the rest is copied once (reused if
            // already there from the same offset).
            var body = url
            if offset > 0 {
                let slice = sliceURL(entry.path, offset: offset)
                let ready = (try? slice.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) == entry.size - offset
                do {
                    if !ready {
                        removeSlices(entry.path)
                        try FileManager.default.createDirectory(at: slices, withIntermediateDirectories: true)
                        try CarSlice.make(from: url, offset: offset, to: slice)
                    }
                    body = slice
                } catch {
                    offset = 0   // no room for the rest of it: send the whole file
                }
            }
            task = session.uploadTask(with: client.request(forUploadOf: entry.path, size: entry.size, offset: offset), fromFile: body)
        }
        task.taskDescription = entry.path
        task.resume()
        if offset > 0 { PlayerLog.network("Car: \(entry.path) resumes at \(offset) of \(entry.size)") }
        return true
    }

    // MARK: URLSessionDataDelegate

    /// The body of a resumed upload in an ordinary session: the file from where the box got to.
    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping @Sendable (InputStream?) -> Void) {
        guard let path = task.taskDescription, let (url, offset) = lock.withLock({ streams[path] }),
              let stream = InputStream(url: url) else { return completionHandler(nil) }
        stream.setProperty(NSNumber(value: offset), forKey: .fileCurrentOffsetKey)
        completionHandler(stream)
    }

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
        // Of the whole file, counting what the box already had.
        let fraction = Double(entry.offset + totalBytesSent) / Double(entry.size)
        let left = entry.size - entry.offset - totalBytesSent
        Task { @MainActor in
            self.model?.uploadProgress(entry.itemId, fraction: fraction, bytesPerSecond: rate, path: entry.path, left: left)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let path = task.taskDescription else { return }
        let body = lock.withLock { bodies.removeValue(forKey: task.taskIdentifier) }
        if let error = error as NSError?, error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        lock.withLock { streams[path] = nil }
        removeSlices(path)
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let answer = status.map { "\($0)" } ?? (error?.localizedDescription ?? "no answer")
        Task { @MainActor in self.model?.noteAnswer(answer) }
        let outcome: CarError? = status.flatMap { CarClient.outcome(status: $0, body: body) }
            ?? (status == nil ? .connection(error?.localizedDescription ?? "no answer") : nil)

        if let start = lock.withLock({ started.removeValue(forKey: path) }), let entry = entry(for: task) {
            let elapsed = Date().timeIntervalSince(start.date)
            let bytes = task.countOfBytesSent - start.bytes
            let rate = elapsed > 0 ? Double(bytes) / elapsed / 1_000_000 : 0
            PlayerLog.network("Car: \(entry.path) \(bytes) bytes in \(String(format: "%.1f", elapsed)) s (\(String(format: "%.2f", rate)) MB/s), "
                              + (outcome.map { "\($0)" } ?? "done"))
        }

        // Cut short, or resumed from the wrong place: go on from what the box holds, a few times.
        switch outcome {
        case .connection?, .offset?:
            let retry: Entry? = lock.withLock {
                guard let index = entries.firstIndex(where: { $0.path == path }), entries[index].attempts < Self.maxAttempts else { return nil }
                entries[index].attempts += 1
                if case let .offset(received)? = outcome { entries[index].offset = received }
                save()
                return entries[index]
            }
            if let retry {
                if case .offset? = outcome { if start(retry) { return } }
                else { Task { await restart([retry]) }; return }
            }
        default:
            break
        }
        finish(path, error: outcome)
    }

    /// The file is done with: sent, or given up on for this sync.
    private func finish(_ path: String, error: CarError?) {
        let entry: Entry? = lock.withLock {
            lastProgress[path] = nil
            guard let index = entries.firstIndex(where: { $0.path == path }) else { return nil }
            let entry = entries.remove(at: index)
            save()
            return entry
        }
        guard let entry else { return }
        Task { @MainActor in
            self.model?.uploadFinished(entry.itemId, path: entry.path, size: entry.size, error: error)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier ?? ""
        Task { @MainActor in
            self.backgroundCompletion.removeValue(forKey: identifier)?()
        }
    }
}
