import Foundation
import Network

/// An SDS200 over Ethernet: Uniden's "Virtual Serial on Network" protocol.
///
/// Each command goes out as one UDP datagram (`CMD\r`) to port 50536; no negotiation, no header
/// (Uniden spec V1.00). Every received datagram is split into lines, each tagged with the datagram's
/// sequence number (from 1) so the layer above can see packet boundaries. XML replies arrive as
/// several datagrams with a `Footer No="n" EOT="0|1"` element; reassembling them and re-sending on a
/// lost fragment belongs to `ScannerConnection` (plan M2), which knows which command is in flight.
///
/// UDP has no connection: `.connected` means the local socket is ready, not that a scanner answered.
/// The network control protocol has no authentication; keep it on a trusted LAN.
public final class UDPTransport: Transport, @unchecked Sendable {
    // @unchecked: mutable state is touched only on `queue`.
    public static let defaultPort: UInt16 = 50536

    public let endpoint: String
    public let events: AsyncStream<TransportEvent>
    private let continuation: AsyncStream<TransportEvent>.Continuation
    private let queue = DispatchQueue(label: "MacSDS.UDPTransport")
    private let connection: NWConnection
    private var datagramCount = 0
    private var started = false
    private var ready = false
    private var finished = false
    private var openWaiter: CheckedContinuation<Void, Error>?

    private let host: String

    public init(host: String, port: UInt16 = UDPTransport.defaultPort) {
        self.host = host
        endpoint = "udp://\(host):\(port)"
        connection = NWConnection(
            host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .udp)
        (events, continuation) = AsyncStream.makeStream()
    }

    public func open() async throws {
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !started else { return waiter.resume(throwing: TransportError.alreadyOpen) }
                started = true
                openWaiter = waiter
                connection.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
                connection.start(queue: queue)
            }
        }
    }

    public func send(_ line: String) async throws {
        try TransportError.checkCommand(line)
        let data = Data((line + "\r").utf8)
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard ready, !finished else { return waiter.resume(throwing: TransportError.notOpen) }
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { waiter.resume(throwing: TransportError.writeFailed("\(error)")) }
                    else { waiter.resume() }
                })
            }
        }
    }

    public func close() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                finish(reason: nil)
                done.resume()
            }
        }
    }

    /// The error to report for a connection that could not open: the Local Network setting gets its
    /// own error, because Network.framework calls it "Network is down".
    static func openError(_ error: NWError, path: NWPath?, host: String) -> TransportError {
        if path?.unsatisfiedReason == .localNetworkDenied { return .localNetworkDenied }
        if case let .posix(code) = error, [.ENETDOWN, .ENETUNREACH, .EHOSTUNREACH].contains(code) {
            return .noNetworkPath(host: host)
        }
        return .openFailed("\(error)")
    }

    // MARK: Queue-confined

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard !ready else { return }
            ready = true
            continuation.yield(.connected)
            openWaiter?.resume()
            openWaiter = nil
            receive()
        case let .waiting(error):
            // No route yet (e.g. cable unplugged), or the Local Network setting blocks us.
            if let waiter = openWaiter {
                openWaiter = nil
                let failure = Self.openError(error, path: connection.currentPath, host: host)
                finish(reason: "network unavailable: \(failure)")
                waiter.resume(throwing: failure)
            }
        case let .failed(error):
            let waiter = openWaiter
            openWaiter = nil
            let failure = Self.openError(error, path: connection.currentPath, host: host)
            finish(reason: "network failed: \(failure)")
            waiter?.resume(throwing: failure)
        case .cancelled:
            finish(reason: nil)
        default:
            break
        }
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, !self.finished else { return }
            if let data, !data.isEmpty { self.deliver(data) }
            if let error {
                self.finish(reason: "receive failed: \(error)")
            } else {
                self.receive()
            }
        }
    }

    private func deliver(_ data: Data) {
        datagramCount += 1
        var framer = LineFramer()
        for output in framer.append(data) {
            switch output {
            case let .line(text): continuation.yield(.line(text, datagram: datagramCount))
            case let .overflow(dropped): continuation.yield(.lineOverflow(discardedBytes: dropped))
            }
        }
        // A datagram is a complete unit: text after its last CR is still a line.
        if framer.pendingByteCount > 0, case let .line(rest)? = framer.append([0x0D]).first {
            continuation.yield(.line(rest, datagram: datagramCount))
        }
    }

    private func finish(reason: String?) {
        guard !finished else { return }
        finished = true
        ready = false
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.yield(.disconnected(reason: reason))
        continuation.finish()
    }
}
