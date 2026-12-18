import Foundation
import Network

/// One TCP connection with async open, send and receive, each bounded by a timeout.
///
/// Network.framework has no read timeout of its own. Each operation here arms a timer; if it fires
/// first, the operation fails with `FTPError.timedOut` and the connection is cancelled, because a
/// stream whose state is unknown cannot be trusted for the next command.
final class NetworkChannel: @unchecked Sendable {
    // @unchecked: mutable state is touched only on `queue`, which is also the connection's queue.
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "MacSDS.NetworkChannel")
    private var atEnd = false
    /// Set once the task waiting on this channel is cancelled; the connection is cancelled with it.
    private var cancelled = false
    /// Fails the operation in flight, if any. One operation at a time per channel.
    private var failPending: ((Error) -> Void)?

    convenience init(host: String, port: UInt16) throws {
        try self.init(host: NWEndpoint.Host(host), port: port)
    }

    init(host: NWEndpoint.Host, port: UInt16) throws {
        guard let port = NWEndpoint.Port(rawValue: port), port.rawValue != 0 else {
            throw FTPError.connectionFailed("port \(port) is not usable")
        }
        connection = NWConnection(host: host, port: port, using: .tcp)
    }

    func open(timeout: Duration, what: String) async throws {
        try await perform(what, timeout: timeout) { [connection] finish in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.success(()))
                case let .failed(error), let .waiting(error):
                    // .waiting means Network.framework would retry later (e.g. refused); for a
                    // single download that is a failure now, not a hang.
                    finish(.failure(FTPError.connectionFailed("\(error)")))
                case .cancelled:
                    finish(.failure(FTPError.connectionClosed))
                default:
                    break
                }
            }
            connection.start(queue: self.queue)
        }
    }

    func send(_ data: Data, timeout: Duration, what: String) async throws {
        let _: Void = try await perform(what, timeout: timeout) { [connection] finish in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    finish(.failure(FTPError.connectionFailed("\(error)")))
                } else {
                    finish(.success(()))
                }
            })
        }
    }

    /// The next bytes, or nil once the peer has closed its side.
    func receive(timeout: Duration, what: String) async throws -> Data? {
        try await perform(what, timeout: timeout) { [connection] finish in
            if self.atEnd {
                return finish(.success(nil))
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if isComplete {
                    self.atEnd = true
                }
                if let data, !data.isEmpty {
                    finish(.success(data))
                } else if isComplete {
                    finish(.success(nil))
                } else if let error {
                    finish(.failure(FTPError.connectionFailed("\(error)")))
                } else {
                    finish(.failure(FTPError.connectionFailed("empty receive")))
                }
            }
        }
    }

    func cancel() {
        connection.cancel()
    }

    /// The address actually connected to (after `open`), e.g. `127.0.0.1` for `localhost`.
    var remoteHost: NWEndpoint.Host? {
        queue.sync {
            if case let .hostPort(host, _)? = connection.currentPath?.remoteEndpoint {
                return host
            }
            return nil
        }
    }

    /// Runs `start` on the queue and waits for the first of: its result, the timeout, or the calling
    /// task's cancellation (which fails with `CancellationError` and cancels the connection).
    private func perform<T: Sendable>(
        _ what: String, timeout: Duration,
        _ start: @escaping @Sendable (@escaping @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<T, Error>) in
                queue.async { [self] in
                    let once = OneShot(waiter)
                    guard !cancelled else { return once.resume(.failure(CancellationError())) }
                    failPending = { once.resume(.failure($0)) }
                    let timer = DispatchWorkItem { [connection] in
                        once.resume(.failure(FTPError.timedOut(what)))
                        connection.cancel()
                    }
                    once.timer = timer
                    queue.asyncAfter(deadline: .now() + timeout.seconds, execute: timer)
                    start { result in once.resume(result) }
                }
            }
        } onCancel: {
            queue.async { [self] in
                cancelled = true
                failPending?(CancellationError())
                failPending = nil
                connection.cancel()
            }
        }
    }
}

/// Resumes a continuation at most once, and stops its timeout timer when it does.
/// Touched only on the channel's queue.
private final class OneShot<T: Sendable>: @unchecked Sendable {
    private var waiter: CheckedContinuation<T, Error>?
    var timer: DispatchWorkItem?

    init(_ waiter: CheckedContinuation<T, Error>) {
        self.waiter = waiter
    }

    func resume(_ result: Result<T, Error>) {
        timer?.cancel()
        timer = nil
        waiter?.resume(with: result)
        waiter = nil
    }
}

extension Duration {
    /// This duration in seconds, for Dispatch.
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
