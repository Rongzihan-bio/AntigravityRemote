import Foundation

/// Reuses one URLSession and assembles responses on its serial delegate queue, not byte-by-byte
/// on the main actor. Both declared and chunked response sizes are bounded before allocation grows.
final class BoundedHTTPTransport: @unchecked Sendable {
    private let session: URLSession
    private let delegate: Delegate
    init(configuration: URLSessionConfiguration, limit: Int = 32 * 1024 * 1024) {
        let delegate = Delegate(limit: limit)
        self.delegate = delegate
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let result: (Data, HTTPURLResponse) = try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                delegate.register(task, continuation: continuation)
                cancellation.attach(task)
                task.resume()
            }
            try Task.checkCancellation()
            return result
        } onCancel: { cancellation.cancel() }
    }
    deinit { session.invalidateAndCancel() }

    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?
        private var cancelled = false
        func attach(_ task: URLSessionTask) {
            lock.lock(); self.task = task; let cancel = cancelled; lock.unlock()
            if cancel { task.cancel() }
        }
        func cancel() {
            lock.lock(); cancelled = true; let current = task; lock.unlock()
            current?.cancel()
        }
    }
    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct Pending {
            var data = Data()
            var response: HTTPURLResponse?
            let continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>
        }
        private let limit: Int
        private let lock = NSLock()
        private var pending: [Int: Pending] = [:]
        init(limit: Int) { self.limit = limit }
        func register(_ task: URLSessionTask, continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) {
            lock.lock(); pending[task.taskIdentifier] = Pending(continuation: continuation); lock.unlock()
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse else { finish(dataTask, error: RemoteError.malformed); completionHandler(.cancel); return }
            guard response.expectedContentLength <= Int64(limit) else { finish(dataTask, error: RemoteError.oversized); completionHandler(.cancel); return }
            lock.lock(); pending[dataTask.taskIdentifier]?.response = http; lock.unlock()
            completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            guard let size = pending[dataTask.taskIdentifier]?.data.count else { lock.unlock(); return }
            guard data.count <= limit - size else {
                lock.unlock(); finish(dataTask, error: RemoteError.oversized); dataTask.cancel(); return
            }
            pending[dataTask.taskIdentifier]?.data.append(data)
            lock.unlock()
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { finish(task, error: error) }
        private func finish(_ task: URLSessionTask, error: Error?) {
            lock.lock(); let entry = pending.removeValue(forKey: task.taskIdentifier); lock.unlock()
            guard let entry else { return }
            if let error { entry.continuation.resume(throwing: error) }
            else if let response = entry.response { entry.continuation.resume(returning: (entry.data, response)) }
            else { entry.continuation.resume(throwing: RemoteError.malformed) }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
}
