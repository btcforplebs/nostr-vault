import Foundation

/// The media engine's downloads (NV 3.5, E3). One session for pictures:
/// - one transfer per link, however many views ask for it;
/// - a transfer is cancelled when the last view that asked for it goes away
///   (scrolled off), instead of running on;
/// - an optional byte cap: a file that says (or turns out) to be bigger stops
///   and reports `tooBig`, so Low data never reads past it;
/// - 20 s without a byte gives up (MediaLoadRetry.downloadTimeout), and no
///   download runs past 5 min or 50 MB.
/// Retries are the caller's (MediaEngine), so a cancelled view retries nothing.
final class MediaFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = MediaFetcher()

    enum Failure: Error, Equatable {
        /// The file is over the cap; `bytes` when the server said how big.
        case tooBig(bytes: Int64?)
        /// An HTTP status that isn't 200.
        case status(Int)
        /// The link failed (`URLError` code).
        case transport(Int)
        /// Every view that asked went away.
        case cancelled
        /// Over `maxBytes`, the most any picture may be: not a tap, a failure.
        case overLimit
    }

    /// The most any picture download may read, capped or not, so a link that
    /// streams forever can't fill memory (Tron #3598 review).
    static let maxBytes: Int64 = 50 << 20
    /// The most one download may take, start to end.
    static let resourceTimeout: TimeInterval = 300

    private final class Transfer {
        let cap: Int64
        var task: URLSessionDataTask?
        var listeners: [UUID: CheckedContinuation<Data, Error>] = [:]
        var data = Data()
        var failure: Failure?
        init(cap: Int64) { self.cap = cap }
    }

    private let lock = NSLock()
    private var transfers: [String: Transfer] = [:]
    private var byTask: [Int: String] = [:]
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = MediaLoadRetry.downloadTimeout
        config.timeoutIntervalForResource = Self.resourceTimeout
        config.httpMaximumConnectionsPerHost = 4
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "com.haven.media-fetcher"
        return URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }()

    /// The file at `url`, at most `cap` bytes (0 = no cap). Joins a transfer
    /// already running for the same link and cap. Cancelling the calling task
    /// lets go of it; the transfer stops when nobody is left.
    /// `background` (feed prefetch) goes behind what is on screen; a view
    /// joining it later lifts it.
    func data(from url: URL, cap: Int64 = 0, background: Bool = false) async throws -> Data {
        let key = "\(cap)|\(url.absoluteString)"
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: Failure.cancelled)
                    return
                }
                if let transfer = transfers[key] {
                    transfer.listeners[id] = continuation
                    if !background { transfer.task?.priority = URLSessionTask.defaultPriority }
                    lock.unlock()
                    return
                }
                let transfer = Transfer(cap: cap)
                transfer.listeners[id] = continuation
                var request = URLRequest(url: url)
                request.timeoutInterval = MediaLoadRetry.downloadTimeout
                let task = session.dataTask(with: request)
                task.priority = background ? URLSessionTask.lowPriority : URLSessionTask.defaultPriority
                transfer.task = task
                transfers[key] = transfer
                byTask[task.taskIdentifier] = key
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            leave(key: key, id: id)
        }
    }

    /// Transfers running now, for tests and the debug log.
    var runningCount: Int {
        lock.lock(); defer { lock.unlock() }
        return transfers.count
    }

    private func leave(key: String, id: UUID) {
        lock.lock()
        guard let transfer = transfers[key], let continuation = transfer.listeners.removeValue(forKey: id) else {
            lock.unlock()
            return
        }
        let stop = transfer.listeners.isEmpty
        if stop {
            transfers.removeValue(forKey: key)
            if let task = transfer.task { byTask.removeValue(forKey: task.taskIdentifier) }
        }
        lock.unlock()
        continuation.resume(throwing: Failure.cancelled)
        if stop { transfer.task?.cancel() }
    }

    private func transfer(for task: URLSessionTask) -> Transfer? {
        lock.lock(); defer { lock.unlock() }
        return byTask[task.taskIdentifier].flatMap { transfers[$0] }
    }

    // MARK: URLSessionDataDelegate (on the session's serial queue)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let transfer = transfer(for: dataTask) else { return completionHandler(.cancel) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status != 200 {
            transfer.failure = .status(status)
            return completionHandler(.cancel)
        }
        let length = response.expectedContentLength
        if transfer.cap > 0, length > transfer.cap {
            transfer.failure = .tooBig(bytes: length)
            return completionHandler(.cancel)
        }
        if length > Self.maxBytes {
            transfer.failure = .overLimit
            return completionHandler(.cancel)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = transfer(for: dataTask) else { return }
        transfer.data.append(data)
        if transfer.cap > 0, Int64(transfer.data.count) > transfer.cap {
            transfer.failure = .tooBig(bytes: nil)
            dataTask.cancel()
        } else if Int64(transfer.data.count) > Self.maxBytes {
            transfer.failure = .overLimit
            transfer.data = Data()
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard let key = byTask.removeValue(forKey: task.taskIdentifier), let transfer = transfers.removeValue(forKey: key) else {
            lock.unlock()
            return
        }
        let listeners = transfer.listeners
        transfer.listeners = [:]
        lock.unlock()

        let result: Result<Data, Error>
        if let failure = transfer.failure {
            result = .failure(failure)
        } else if let error = error as? URLError {
            result = .failure(Failure.transport(error.code.rawValue))
        } else if error != nil {
            result = .failure(Failure.transport(NSURLErrorUnknown))
        } else {
            result = .success(transfer.data)
        }
        for continuation in listeners.values { continuation.resume(with: result) }
    }
}
