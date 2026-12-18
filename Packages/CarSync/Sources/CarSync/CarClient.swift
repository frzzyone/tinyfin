import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the box answered, as the phone acts on it.
public enum CarError: Error, Equatable, Sendable {
    /// The token is missing or no longer accepted: pair again.
    case unauthorized
    /// Not enough space (before or after receiving a file): stop sending.
    case full(freeBytes: Int64?)
    /// The title is playing in the car: try again at a later sync.
    case playing
    /// Pairing needs Tinyfin Car open on the car screen.
    case openApp
    case badCode
    case codeExpired
    /// Too many wrong codes; pairing is locked for a while.
    case locked
    /// The upload lost to a newer one of the same path, or to a DELETE.
    case incomplete
    /// A resume that doesn't match what the box holds: start again from `received`.
    case offset(received: Int64)
    /// The file isn't the size the catalog gives for it.
    case size(expected: Int64?)
    case notFound
    case status(Int, String?)
    /// No answer, or the connection broke: the only kind worth retrying.
    case connection(String)
    case badResponse
}

/// The car box's contract over HTTP. Everything here is small and short; videos go through the
/// app's background session instead (`request(forUploadOf:)` builds their request).
public struct CarClient: Sendable {
    public let baseURL: URL
    public var token: String?
    private let session: URLSession

    public init(baseURL: URL, token: String? = nil, session: URLSession = CarClient.defaultSession) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    public static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// http://<host>:8765/
    public static func baseURL(host: String, port: Int = CarContract.port) -> URL {
        URL(string: "http://\(host):\(port)/")!
    }

    /// The hotspot's client addresses (the iPhone is .1).
    public static let hotspotHosts = (2...14).map { "172.20.10.\($0)" }

    /// The Bonjour service the box advertises (TXT `api`, `boxId`).
    public static let serviceType = "_tboxdrop._tcp"

    /// Every other address of the /24 the phone's IPv4 address `own` is on (.1 to .254), for finding
    /// the box on a Wi-Fi network when Bonjour doesn't. Empty for anything that isn't a private
    /// IPv4 address, or for the hotspot's own network (probed on its own).
    public static func subnetHosts(own: String) -> [String] {
        let parts = own.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy((0...255).contains) else { return [] }
        let isPrivate = parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168)
        guard isPrivate, !(parts[0] == 172 && parts[1] == 20 && parts[2] == 10) else { return [] }
        let prefix = parts[0...2].map(String.init).joined(separator: ".")
        return (1...254).filter { $0 != parts[3] }.map { "\(prefix).\($0)" }
    }

    /// Asks every candidate for its info at once and returns the first box that answers.
    public static func find(_ candidates: [URL], timeout: TimeInterval = 2,
                            session: URLSession = CarClient.defaultSession) async -> (URL, CarInfo)? {
        await withTaskGroup(of: (URL, CarInfo)?.self) { group in
            for url in candidates {
                group.addTask {
                    try? await (url, CarClient(baseURL: url, session: session).info(timeout: timeout))
                }
            }
            for await found in group {
                if let found {
                    group.cancelAll()
                    return found
                }
            }
            return nil
        }
    }

    // MARK: Calls

    public func info(timeout: TimeInterval = 5) async throws -> CarInfo {
        try await json(CarInfo.self, "GET", "v1/info", timeout: timeout)
    }

    public func startPairing() async throws -> CarPairStart {
        try await json(CarPairStart.self, "POST", "v1/pair/start")
    }

    public func pair(code: String, deviceName: String) async throws -> String {
        try await json(CarPairResponse.self, "POST", "v1/pair",
                       body: JSONEncoder().encode(CarPairRequest(code: code, deviceName: deviceName))).token
    }

    public func files() async throws -> [CarFile] {
        try await fileList().files
    }

    /// The finished files and the large uploads that can be resumed.
    public func fileList() async throws -> CarFileList {
        try await json(CarFileList.self, "GET", "v1/files")
    }

    public func putCatalog(_ catalog: CarCatalog) async throws {
        _ = try await send("PUT", "v1/catalog", body: JSONEncoder().encode(catalog))
    }

    /// PUTs a small file (a poster or subtitles). Already there with that size counts as done.
    public func upload(_ data: Data, to path: String) async throws {
        _ = try await send("PUT", "v1/files/" + path, body: data, contentType: "application/octet-stream")
    }

    public func delete(_ path: String) async throws {
        do {
            _ = try await send("DELETE", "v1/files/" + path)
        } catch CarError.notFound {
            // Gone already.
        }
    }

    public func want() async throws -> [String] {
        try await json(CarWant.self, "GET", "v1/want").itemIds
    }

    public func played() async throws -> [CarPlayedEvent] {
        try await json(CarPlayedEvents.self, "GET", "v1/played").events
    }

    public func ack(upToSeq: Int64) async throws {
        _ = try await send("POST", "v1/played/ack", body: JSONEncoder().encode(CarPlayedAck(upToSeq: upToSeq)))
    }

    /// The request for a PUT whose body comes from a file: the whole file of `size` bytes, or with
    /// `offset` > 0 its remainder, as a resume (`Content-Range: bytes offset-(size-1)/size`).
    public func request(forUploadOf path: String, size: Int64, offset: Int64 = 0) -> URLRequest {
        var request = makeRequest("PUT", "v1/files/" + path, timeout: 120)
        request.setValue(String(size - offset), forHTTPHeaderField: "Content-Length")
        if offset > 0 { request.setValue("bytes \(offset)-\(size - 1)/\(size)", forHTTPHeaderField: "Content-Range") }
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        return request
    }

    /// What a finished upload's answer means: nil for success (201, or 200: already there).
    public static func outcome(status: Int, body: Data?) -> CarError? {
        switch status {
        case 200..<300: return nil
        default: return error(status: status, body: body)
        }
    }

    // MARK: Plumbing

    private func makeRequest(_ method: String, _ path: String, timeout: TimeInterval = 30) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        request.httpMethod = method
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return request
    }

    private func json<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, body: Data? = nil,
                                    timeout: TimeInterval = 30) async throws -> T {
        let data = try await send(method, path, body: body, timeout: timeout)
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw CarError.badResponse }
    }

    private func send(_ method: String, _ path: String, body: Data? = nil, contentType: String = "application/json",
                      timeout: TimeInterval = 30) async throws -> Data {
        var request = makeRequest(method, path, timeout: timeout)
        if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await perform(request)
        guard let http = response as? HTTPURLResponse else { throw CarError.badResponse }
        if let error = Self.outcome(status: http.statusCode, body: data) { throw error }
        return data
    }

    /// `dataTask` with a continuation: works the same on every platform's Foundation.
    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let response, error == nil {
                        continuation.resume(returning: (data ?? Data(), response))
                    } else {
                        continuation.resume(throwing: CarError.connection(error?.localizedDescription ?? "no answer"))
                    }
                }
                box.set(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }

    static func error(status: Int, body: Data?) -> CarError {
        let decoded = body.flatMap { try? JSONDecoder().decode(CarErrorBody.self, from: $0) }
        switch (status, decoded?.error) {
        case (401, _): return .unauthorized
        case (507, _): return .full(freeBytes: decoded?.freeBytes)
        case (409, CarContract.openAppError): return .openApp
        case (409, CarContract.offsetError): return .offset(received: decoded?.received ?? 0)
        case (409, CarContract.sizeError): return .size(expected: decoded?.expected)
        case (409, _): return .playing
        case (403, _): return .badCode
        case (410, _): return .codeExpired
        case (423, _): return .locked
        case (404, _): return .notFound
        case (400, CarContract.incompleteError): return .incomplete
        default: return .status(status, decoded?.error)
        }
    }
}

/// Holds a task for cancellation from another thread.
private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func set(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        let cancel = cancelled
        lock.unlock()
        if cancel { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}
