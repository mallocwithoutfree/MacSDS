import Foundation
import Network

/// An FTP server on 127.0.0.1 that answers with what Uniden's real server answered in the
/// transcript (`Tests/Fixtures/ftp/`). Each command gets the reply recorded for that exact command.
///
/// Edits to the recording, needed to run it locally: `EPSV` and `PASV` replies carry this server's own
/// data port (the `PASV` reply keeps the real server's address, 172.108.246.101, so a client that
/// trusts it fails); `RETR` sends filler bytes of the recorded length (the firmware is not
/// committed). The password `FakeFTPServer.password` gets the logged-in session's replies, any other
/// the failed session's. Hand-made, for fault cases only: `Faults`, and `502` for unrecorded commands.
final class FakeFTPServer: @unchecked Sendable {
    // @unchecked: mutable state is touched only on `queue`.
    static let password = "test-password"

    struct Faults {
        /// Answer `EPSV` with `500`, so the client must fall back to `PASV`.
        var refuseEPSV = false
        /// Send this many fewer bytes than recorded on `RETR`, then end normally with `226`.
        var shortenDownloadBy = 0
        /// Never answer this command.
        var silentOn: String?
        /// Close the control connection on receiving this command.
        var hangUpOn: String?
        /// Wait this many seconds before answering a command.
        var delays: [String: Double] = [:]
    }

    let transcript: FTPTranscript
    let faults: Faults
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "FakeFTPServer")
    private let listener: NWListener
    private var sessions: [ControlSession] = []
    private var commandLog: [String] = []

    /// Every command received, in order, across connections.
    var commands: [String] { queue.sync { commandLog } }

    init(_ transcript: FTPTranscript = .homepatrol, faults: Faults = Faults()) async throws {
        self.transcript = transcript
        self.faults = faults
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        port = try await Self.start(listener, on: queue)
    }

    func stop() {
        queue.sync {
            listener.cancel()
            for session in sessions { session.close() }
            sessions = []
        }
    }

    fileprivate func log(_ command: String) { commandLog.append(command) }

    private func accept(_ connection: NWConnection) {
        let session = ControlSession(server: self, connection: connection, queue: queue)
        sessions.append(session)
        session.start()
    }

    /// Starts a listener and returns its port once it is ready.
    static func start(_ listener: NWListener, on queue: DispatchQueue) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<UInt16, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                guard !once.done else { return }
                switch state {
                case .ready:
                    once.done = true
                    waiter.resume(returning: listener.port!.rawValue)
                case let .failed(error):
                    once.done = true
                    waiter.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// The recorded reply lines for `command`, or nil if the transcript never saw it.
    func recordedReply(to command: String) -> [String]? {
        if command.hasPrefix("PASS ") {
            let session = command == "PASS \(Self.password)" ? transcript.loggedIn : transcript.sessions[0]
            return transcript.replyLines(to: "PASS ****", in: session)
        }
        if command.hasPrefix("USER ") { return transcript.replyLines(to: "USER ****") }
        let lines = transcript.replyLines(to: command)
        return lines.isEmpty ? nil : lines
    }

    /// What the real server sent over the data connection for `command`.
    func recordedData(for command: String) -> Data? {
        for event in transcript.loggedIn {
            guard case let .data(recorded, text, bytes) = event, recorded == command else { continue }
            if let text { return Data(text.utf8) }
            if let bytes { return Data(repeating: 0x5A, count: max(0, bytes - faults.shortenDownloadBy)) }
        }
        return nil
    }
}

/// One client's control connection.
private final class ControlSession: @unchecked Sendable {
    /// Strong: a connection callback can still run after the test let go of the server.
    /// `stop()` breaks the cycle.
    let server: FakeFTPServer
    let connection: NWConnection
    let queue: DispatchQueue
    private var buffer = Data()
    private var inbox: [String] = []
    private var working = false
    private var dataListener: NWListener?
    private var dataConnection: NWConnection?
    private var waitingForData: (@Sendable (NWConnection) -> Void)?

    init(server: FakeFTPServer, connection: NWConnection, queue: DispatchQueue) {
        self.server = server
        self.connection = connection
        self.queue = queue
    }

    func start() {
        connection.start(queue: queue)
        let banner = server.transcript.received(in: server.transcript.loggedIn).prefix(1)
        reply(Array(banner))
        receive()
    }

    func close() {
        dataListener?.cancel()
        dataConnection?.cancel()
        connection.cancel()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, isComplete, error in
            if let data { buffer.append(data) }
            while let range = buffer.range(of: Data("\r\n".utf8)) {
                inbox.append(String(decoding: buffer[..<range.lowerBound], as: UTF8.self))
                buffer.removeSubrange(..<range.upperBound)
            }
            pump()
            if !isComplete, error == nil { receive() }
        }
    }

    /// Handles queued commands one at a time; a transfer holds the queue until it is done.
    private func pump() {
        guard !working, !inbox.isEmpty else { return }
        working = true
        let command = inbox.removeFirst()
        server.log(command)
        let delay = server.faults.delays[command] ?? 0
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            handle(command) {
                self.working = false
                self.pump()
            }
        }
    }

    private func handle(_ command: String, done: @escaping @Sendable () -> Void) {
        let faults = server.faults
        if command == faults.silentOn { return }
        if command == faults.hangUpOn { return connection.cancel() }
        switch command {
        case "EPSV" where faults.refuseEPSV:
            reply(["500 'EPSV': command not understood"])
            done()
        case "EPSV", "PASV":
            openDataListener { port in
                if command == "EPSV" {
                    self.reply(["229 Entering Extended Passive Mode (|||\(port)|)"])
                } else {
                    self.reply(["227 Entering Passive Mode (172,108,246,101,\(port / 256),\(port % 256))."])
                }
                done()
            }
        default:
            guard let lines = server.recordedReply(to: command) else {
                reply(["502 Command not implemented."])
                return done()
            }
            guard let payload = server.recordedData(for: command) else {
                reply(lines)
                return done()
            }
            withDataConnection { data in
                self.reply([lines[0]])
                data.send(content: payload, isComplete: true, completion: .contentProcessed { _ in
                    data.cancel()
                    self.reply(Array(lines.dropFirst()))
                    done()
                })
            }
        }
    }

    private func openDataListener(_ ready: @escaping @Sendable (UInt16) -> Void) {
        dataListener?.cancel()
        dataConnection = nil
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try! NWListener(using: parameters)
        dataListener = listener
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            listener.cancel()
            if let waiting = waitingForData {
                waitingForData = nil
                waiting(connection)
            } else {
                dataConnection = connection
            }
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready(listener.port!.rawValue) }
        }
        listener.start(queue: queue)
    }

    private func withDataConnection(_ body: @escaping @Sendable (NWConnection) -> Void) {
        if let connection = dataConnection {
            dataConnection = nil
            body(connection)
        } else {
            waitingForData = body
        }
    }

    private func reply(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        let text = lines.map { $0 + "\r\n" }.joined()
        connection.send(content: Data(text.utf8), completion: .idempotent)
    }
}

/// A flag touched only on one queue (the listener's).
private final class Once: @unchecked Sendable {
    var done = false
}
