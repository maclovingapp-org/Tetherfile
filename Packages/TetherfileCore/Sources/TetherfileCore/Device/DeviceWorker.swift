import Foundation
import Synchronization

/// Runs every operation for one device on its own thread, one at a time, because MTP allows only one
/// operation per device and libmtp blocks.
///
/// Work is queued in lanes. Browsing (`interactive`) always goes first, then thumbnails (newest request
/// first, so the rows on screen win), then transfers. A long transfer calls `yieldToWaitingWork()` between
/// chunks, so browsing stays responsive while a big file copies.
public final class DeviceWorker: Sendable {
    public enum Lane: Int, Sendable, CaseIterable {
        case interactive = 0
        case thumbnail = 1
        case transfer = 2
    }

    /// The worker thread's own state. Only touched on that thread.
    final class Context {
        var connection: (any DeviceConnection)?
    }

    private struct Job: Sendable {
        let id: UInt64
        let lane: Lane
        let run: @Sendable (Context) -> Void
        let fail: @Sendable (any Error) -> Void
    }

    private struct State: ~Copyable {
        var lanes: [[Job]] = [[], [], []]
        var nextID: UInt64 = 1
        var dead: DeviceError?
        var stopping = false
    }

    private let state = Mutex(State())
    private let wake = DispatchSemaphore(value: 0)
    private let contextBox: ContextBox
    public let name: String

    /// Holds the context so `yieldToWaitingWork()` can reach it from inside a running job.
    private final class ContextBox: @unchecked Sendable {
        let context = Context()
    }

    public init(name: String) {
        self.name = name
        contextBox = ContextBox()
        let thread = Thread { [self] in self.runLoop() }
        thread.name = "Tetherfile device worker: \(name)"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Opens the device on the worker thread. Must be the first call.
    public func open(_ id: DeviceID, using transport: any DeviceTransport) async throws -> (DeviceDescriptor, DeviceCapabilities) {
        try await enqueue(.interactive) { context in
            let connection = try transport.open(id)
            context.connection = connection
            return (connection.descriptor, connection.capabilities)
        }
    }

    /// Runs `body` with the open connection, in `lane`, and returns its result.
    public func perform<T: Sendable>(
        _ lane: Lane = .interactive, _ body: @escaping @Sendable (any DeviceConnection) throws -> T
    ) async throws -> T {
        try await enqueue(lane) { context in
            guard let connection = context.connection else { throw DeviceError.disconnected }
            return try body(connection)
        }
    }

    /// Called from inside a running job (on the worker thread) between chunks of a long transfer: runs the
    /// browsing operations that are waiting, and a few thumbnails, then returns.
    public func yieldToWaitingWork(thumbnailBudget: Int = 4) {
        var thumbnails = 0
        while true {
            let job: Job? = state.withLock { state in
                if !state.lanes[Lane.interactive.rawValue].isEmpty {
                    return state.lanes[Lane.interactive.rawValue].removeFirst()
                }
                if thumbnails < thumbnailBudget, !state.lanes[Lane.thumbnail.rawValue].isEmpty {
                    thumbnails += 1
                    return state.lanes[Lane.thumbnail.rawValue].removeLast()
                }
                return nil
            }
            guard let job else { return }
            job.run(contextBox.context)
        }
    }

    /// Whether browsing work is waiting (a transfer can check this to decide when to yield).
    public var hasWaitingInteractiveWork: Bool {
        state.withLock { !$0.lanes[Lane.interactive.rawValue].isEmpty }
    }

    /// Set once the device is gone. Every later call fails at once with this error.
    public var deadError: DeviceError? { state.withLock { $0.dead } }

    /// Marks the device as gone (an unplug event arrived) and fails everything queued.
    public func markDisconnected() {
        let failed: [Job] = state.withLock { state in
            if state.dead == nil { state.dead = .disconnected }
            // Nothing more can run: let the thread finish once its current job (if any) returns.
            state.stopping = true
            let jobs = state.lanes.flatMap { $0 }
            state.lanes = [[], [], []]
            return jobs
        }
        failed.forEach { $0.fail(DeviceError.disconnected) }
        wake.signal()
    }

    /// Closes the session (after the work already running) and stops the thread.
    public func close() async {
        _ = try? await enqueue(.interactive) { context in
            context.connection?.close()
            context.connection = nil
            return true
        }
        let leftovers: [Job] = state.withLock { state in
            state.stopping = true
            if state.dead == nil { state.dead = .disconnected }
            let jobs = state.lanes.flatMap { $0 }
            state.lanes = [[], [], []]
            return jobs
        }
        leftovers.forEach { $0.fail(DeviceError.disconnected) }
        wake.signal()
    }

    // MARK: - Queue

    private func enqueue<T: Sendable>(
        _ lane: Lane, _ body: @escaping @Sendable (Context) throws -> T
    ) async throws -> T {
        let box = ResumeOnce<T>()
        let id: UInt64 = state.withLock { state in
            defer { state.nextID += 1 }
            return state.nextID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                box.set(continuation)
                if Task.isCancelled {
                    box.resume(throwing: CancellationError())
                    return
                }
                let job = Job(id: id, lane: lane, run: { [weak self] context in
                    do {
                        box.resume(returning: try body(context))
                    } catch {
                        if let deviceError = error as? DeviceError, deviceError == .disconnected {
                            self?.markDisconnected()
                        }
                        box.resume(throwing: error)
                    }
                }, fail: { error in box.resume(throwing: error) })
                let refused: DeviceError? = state.withLock { state in
                    if let dead = state.dead { return dead }
                    state.lanes[lane.rawValue].append(job)
                    return nil
                }
                if let refused {
                    box.resume(throwing: refused)
                } else {
                    wake.signal()
                }
            }
        } onCancel: {
            let removed = state.withLock { state in
                for index in state.lanes.indices {
                    if let position = state.lanes[index].firstIndex(where: { $0.id == id }) {
                        state.lanes[index].remove(at: position)
                        return true
                    }
                }
                return false
            }
            if removed { box.resume(throwing: CancellationError()) }
        }
    }

    private func runLoop() {
        while true {
            wake.wait()
            let (job, stop): (Job?, Bool) = state.withLock { state in
                for lane in Lane.allCases where !state.lanes[lane.rawValue].isEmpty {
                    // Thumbnails: newest first, so the rows on screen now are served before older requests.
                    let job = lane == .thumbnail ? state.lanes[lane.rawValue].removeLast() : state.lanes[lane.rawValue].removeFirst()
                    return (job, false)
                }
                return (nil, state.stopping)
            }
            if let job {
                autoreleasepool { job.run(contextBox.context) }
            } else if stop {
                return
            }
        }
    }
}

/// A continuation that is resumed exactly once, whichever of the job, a failure or a cancellation gets there first.
final class ResumeOnce<T: Sendable>: Sendable {
    private let continuation = Mutex<CheckedContinuation<T, any Error>?>(nil)

    func set(_ continuation: CheckedContinuation<T, any Error>) {
        self.continuation.withLock { $0 = continuation }
    }

    func resume(returning value: T) {
        continuation.withLock { $0.take() }?.resume(returning: value)
    }

    func resume(throwing error: any Error) {
        continuation.withLock { $0.take() }?.resume(throwing: error)
    }
}
