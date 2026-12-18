/// Everything that can go wrong talking to an FTP server.
public enum FTPError: Error, Equatable, CustomStringConvertible {
    /// A control line that is not a reply (`ddd text` or `ddd-text`).
    case malformedReply(String)
    /// A `LIST` line in a format this client does not read.
    case unparsableListing(String)
    /// An `MDTM` reply that is not `YYYYMMDDhhmmss[.sss]`.
    case unparsableTime(String)
    /// The server refused the login; the reply is attached.
    case loginRejected(String)
    /// A command got a reply other than the one it needs (e.g. `550` for a missing file).
    case unexpectedReply(command: String, reply: String)
    /// Nothing arrived within the timeout while doing this (a command, or `connect`).
    case timedOut(String)
    /// The connection could not be made, or failed.
    case connectionFailed(String)
    /// The server closed the connection.
    case connectionClosed
    case notConnected
    case alreadyConnected
    /// A download's byte count differs from what `SIZE` reported.
    case sizeMismatch(name: String, expected: Int64, received: Int64)

    /// After these the stream's state is unknown, so the session must be closed.
    var endsSession: Bool {
        switch self {
        case .timedOut, .connectionFailed, .connectionClosed, .malformedReply: true
        default: false
        }
    }

    public var description: String {
        switch self {
        case let .loginRejected(reply): "Uniden's update server refused the login: \(reply)"
        case let .unexpectedReply(command, reply): "The FTP server answered \(command) with: \(reply)"
        case let .timedOut(what): "The FTP server did not answer in time (\(what))."
        case let .connectionFailed(reason): "Could not reach the FTP server: \(reason)"
        case .connectionClosed: "The FTP server closed the connection."
        case .notConnected: "Not connected to the FTP server."
        case .alreadyConnected: "Already connected to the FTP server."
        case let .sizeMismatch(name, expected, received):
            "Download of \(name) is incomplete: \(received) of \(expected) bytes."
        case let .malformedReply(line): "The FTP server sent a line that is not a reply: \(line)"
        case let .unparsableListing(line): "The FTP server's directory listing has a line this app cannot read: \(line)"
        case let .unparsableTime(text): "The FTP server sent a file time this app cannot read: \(text)"
        }
    }
}
