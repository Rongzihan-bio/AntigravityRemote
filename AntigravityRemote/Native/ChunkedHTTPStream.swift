import Foundation

/// A single-consumer stream. Backpressure is measured in bytes, never a count of network callbacks.
final class ChunkedHTTPStream: @unchecked Sendable {
    enum Event: @unchecked Sendable { case response(HTTPURLResponse), data(Data) }
    struct Events: AsyncSequence {
        typealias Element = Event
        let source: AsyncThrowingStream<Event, Error>
        let budget: StreamBufferBudget
        func makeAsyncIterator() -> Iterator { Iterator(source: source.makeAsyncIterator(), budget: budget) }
        struct Iterator: AsyncIteratorProtocol {
            var source: AsyncThrowingStream<Event, Error>.Iterator
            let budget: StreamBufferBudget
            var outstanding = 0
            mutating func next() async throws -> Event? {
                // Release only after the caller has processed the previous chunk.
                budget.release(outstanding); outstanding = 0
                let event = try await source.next()
                if case .data(let bytes) = event { outstanding = StreamBufferBudget.cost(bytes.count) }
                return event
            }
        }
    }
    let events: Events
    private let session: URLSession
    private let budget: StreamBufferBudget
    private let continuation: AsyncThrowingStream<Event, Error>.Continuation

    init(request: URLRequest, configuration: URLSessionConfiguration) {
        var continuation: AsyncThrowingStream<Event, Error>.Continuation!
        let source = AsyncThrowingStream<Event, Error> { continuation = $0 }
        self.continuation = continuation
        let budget = StreamBufferBudget()
        self.budget = budget
        let delegate = Delegate(continuation, budget: budget)
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        events = Events(source: source, budget: budget)
        let session = self.session
        let task = session.dataTask(with: request)
        budget.attach(suspend: { [weak task] in task?.suspend() }, resume: { [weak task] in task?.resume() })
        continuation.onTermination = { _ in budget.stop(); session.invalidateAndCancel() }
        task.resume()
    }
    func cancel(throwing error: Error = CancellationError()) {
        budget.stop()
        continuation.finish(throwing: error)
        session.invalidateAndCancel()
    }
    deinit { cancel() }

    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let continuation: AsyncThrowingStream<Event, Error>.Continuation
        let budget: StreamBufferBudget
        init(_ continuation: AsyncThrowingStream<Event, Error>.Continuation, budget: StreamBufferBudget) {
            self.continuation = continuation; self.budget = budget
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let response = response as? HTTPURLResponse else { continuation.finish(throwing: RemoteError.malformed); completionHandler(.cancel); return }
            continuation.yield(.response(response)); completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !data.isEmpty else { return }
            do {
                try budget.reserve(StreamBufferBudget.cost(data.count))
                if case .terminated = continuation.yield(.data(data)) { dataTask.cancel() }
            } catch { continuation.finish(throwing: error); dataTask.cancel() }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { continuation.finish(throwing: error) } else { continuation.finish() }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
}

/// The lock also serializes suspend/resume calls, so concurrent drain/receive cannot unbalance them.
/// URLSession may deliver already queued callbacks after suspension; retain a separate hard ceiling.
final class StreamBufferBudget: @unchecked Sendable {
    private let lock = NSLock()
    private let high: Int, low: Int, limit: Int
    private var buffered = 0
    private var paused = false
    private var stopped = false
    private var suspend: () -> Void = {}
    private var resume: () -> Void = {}
    init(high: Int = 1024 * 1024, low: Int = 256 * 1024, limit: Int = 32 * 1024 * 1024) {
        precondition(low >= 0 && low < high && high <= limit)
        self.high = high; self.low = low; self.limit = limit
    }
    static func cost(_ bytes: Int) -> Int { bytes + 256 } // Account for queue object overhead too.
    func attach(suspend: @escaping () -> Void, resume: @escaping () -> Void) {
        lock.lock(); defer { lock.unlock() }
        self.suspend = suspend; self.resume = resume
    }
    func reserve(_ count: Int) throws {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { throw CancellationError() }
        guard count <= limit - buffered else { throw RemoteError.streamBufferLimit }
        buffered += count
        if buffered >= high && !paused { paused = true; suspend() }
    }
    func release(_ count: Int) {
        guard count > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        buffered = max(0, buffered - count)
        if !stopped && paused && buffered <= low { paused = false; resume() }
    }
    func stop() { lock.lock(); stopped = true; lock.unlock() }
}
