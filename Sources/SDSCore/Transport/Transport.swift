/// What a transport reports. Lines never include the CR.
public enum TransportEvent: Sendable, Equatable {
    case connected
    /// One received line. `datagram` is the UDP packet number it arrived in; nil for USB.
    case line(String, datagram: Int? = nil)
    /// A received line was too long and was dropped.
    case lineOverflow(discardedBytes: Int)
    /// The transport closed. `reason` is nil for a requested close.
    case disconnected(reason: String?)
}

/// One way of reaching a scanner: USB serial, UDP, or a replayed capture.
///
/// A transport moves lines and nothing else: it does not know which line answers which command.
/// That is `ScannerConnection`'s job (plan M2). Exactly one consumer may read `events`.
public protocol Transport: AnyObject, Sendable {
    /// Where this transport goes, in capture-header form, e.g. `usb://SDS100`.
    var endpoint: String { get }
    /// Everything the transport reports, in order. Finishes after `.disconnected`.
    var events: AsyncStream<TransportEvent> { get }
    func open() async throws
    /// Sends one command line. The transport appends the CR.
    func send(_ line: String) async throws
    func close() async
}

public enum TransportError: Error, Equatable, CustomStringConvertible {
    case notOpen
    case alreadyOpen
    case openFailed(String)
    /// macOS's Local Network privacy setting blocks this app (Network.framework then reports
    /// "Network is down", POSIX 50, although the network is up; seen 2026-12-17 after a bundle ID change).
    case localNetworkDenied
    /// The Mac has no network path to the host: no link (scanner off, cable out) or no route.
    /// Network.framework says "Network is down" (POSIX 50) or "unreachable" (51, 65).
    case noNetworkPath(host: String)
    case writeFailed(String)
    /// The command contains a CR or LF, which would split it into two commands on the wire.
    case lineBreakInCommand
    /// Replay: the command sent is not the one the capture expects next.
    case replayMismatch(expected: String?, actual: String)

    public var description: String {
        switch self {
        case .notOpen: "Transport is not open."
        case .alreadyOpen: "Transport is already open."
        case let .openFailed(why): "Could not open transport: \(why)"
        case .localNetworkDenied:
            "macOS does not allow this app on the local network. Turn it on in System Settings > Privacy & Security > Local Network, then try again."
        case let .noNetworkPath(host):
            "This Mac has no network path to \(host). Check that the scanner is on, its network cable is connected, and the address is on a network this Mac is connected to."
        case let .writeFailed(why): "Could not send: \(why)"
        case .lineBreakInCommand: "Command contains a line break."
        case let .replayMismatch(expected, actual):
            "Replay expected \(expected.map { "\"\($0)\"" } ?? "no further command") but got \"\(actual)\"."
        }
    }
}

extension TransportError {
    static func checkCommand(_ line: String) throws {
        if line.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" }) { throw lineBreakInCommand }
    }
}
