import Foundation
import Network

/// A login for an FTP server. Uniden's update-server login is never compiled in or committed:
/// it comes from the Keychain (app) or the environment (CLI).
public struct FTPLogin: Sendable, Equatable {
    public var user: String
    public var password: String

    public init(user: String, password: String) {
        self.user = user
        self.password = password
    }
}

/// A small FTP client for Uniden's update server (`ftp.homepatrol.com`, Microsoft FTP Service).
///
/// Plain FTP only: the server refuses TLS (`534` to `AUTH TLS`, 2026-12-16). Passive mode only:
/// `EPSV`, falling back to `PASV` for the rest of the session if the server refuses `EPSV`. Data
/// connections always go to the control connection's host, never to the address in a `PASV` reply,
/// so a server (or anything in the path) cannot point the client elsewhere. Binary mode throughout.
///
/// One command is on the wire at a time: calls that overlap wait their turn. Every network wait is
/// bounded by `timeout`. A timeout or a dropped connection closes the session (its state is
/// unknown); a refused command (`4yz`/`5yz`) leaves it usable.
public actor FTPClient {
    public static let defaultPort: UInt16 = 21

    public nonisolated let host: String
    public nonisolated let port: UInt16
    private let login: FTPLogin
    private let timeout: Duration

    private var control: NetworkChannel?
    /// Where data connections go; nil when not connected.
    private(set) var dataHost: NWEndpoint.Host?
    private var received = Data()
    private var lines: [String] = []
    private var parser = FTPReplyParser()
    private var tryEPSV = true
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(host: String, port: UInt16 = FTPClient.defaultPort, login: FTPLogin, timeout: Duration = .seconds(30)) {
        self.host = host
        self.port = port
        self.login = login
        self.timeout = timeout
    }

    // MARK: Session

    /// Connects, logs in and switches to binary mode.
    public func connect() async throws {
        try await exclusive {
            guard control == nil else { throw FTPError.alreadyConnected }
            let channel = try NetworkChannel(host: host, port: port)
            control = channel
            received = Data()
            lines = []
            parser = FTPReplyParser()
            tryEPSV = true
            // Any failure here leaves a socket that is not a usable session: close it.
            do {
                try await channel.open(timeout: timeout, what: "connect")
                // RFC 2428 section 3: data goes to the control connection's address. Resolving the
                // name again could pick another address or family, which IIS refuses.
                guard let peer = channel.remoteHost else {
                    throw FTPError.connectionFailed("no peer address for \(host)")
                }
                dataHost = peer
                let banner = try await readReply(for: "connect")
                guard banner.code == 220 else {
                    throw FTPError.unexpectedReply(command: "connect", reply: banner.joined)
                }
                var reply = try await command("USER \(login.user)")
                if reply.code == 331 {
                    reply = try await command("PASS \(login.password)", shown: "PASS ****")
                }
                guard reply.code == 230 else { throw FTPError.loginRejected(reply.joined) }
                try await expect("TYPE I", 200)
            } catch {
                disconnect()
                throw error
            }
        }
    }

    /// Says `QUIT` and closes. A failure to say goodbye is not reported: the connection is being
    /// dropped either way, and nothing the server could answer changes that.
    public func close() async {
        try? await exclusive {
            guard control != nil else { return }
            _ = try? await command("QUIT")
            disconnect()
        }
    }

    // MARK: Commands

    public func changeDirectory(_ path: String) async throws {
        try await exclusive { _ = try await expect("CWD \(path)", 250) }
    }

    /// `NLST` of the current directory: names only.
    public func nameList() async throws -> [String] {
        try await exclusive {
            FTPListing.parse(nameList: Self.text(try await transferToMemory("NLST")))
        }
    }

    /// `LIST` of the current directory: names, sizes, listed dates.
    public func list() async throws -> [FTPListEntry] {
        try await exclusive {
            try FTPListing.parse(list: Self.text(try await transferToMemory("LIST")))
        }
    }

    public func size(of name: String) async throws -> Int64 {
        try await exclusive { try await size(name) }
    }

    /// The file's modification time (UTC, from `MDTM`).
    public func modificationTime(of name: String) async throws -> Date {
        try await exclusive {
            let reply = try await expect("MDTM \(name)", 213)
            return try FTPListing.parse(modificationTime: reply.text)
        }
    }

    /// Downloads `name` to `destination`, replacing it, and returns the byte count. The file is
    /// written beside the destination as `<name>.partial` and moved into place only if its size
    /// matches what `SIZE` reported; otherwise the partial file is deleted and the call fails.
    @discardableResult
    public func download(_ name: String, to destination: URL) async throws -> Int64 {
        try await exclusive {
            let expected = try await size(name)
            let files = FileManager.default
            let partial = destination.appendingPathExtension("partial")
            try? files.removeItem(at: partial)
            guard files.createFile(atPath: partial.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: partial.path])
            }
            var count: Int64 = 0
            do {
                let handle = try FileHandle(forWritingTo: partial)
                defer { try? handle.close() }
                try await transfer("RETR \(name)") { chunk in
                    try handle.write(contentsOf: chunk)
                    count += Int64(chunk.count)
                }
                try handle.synchronize()
                guard count == expected else {
                    throw FTPError.sizeMismatch(name: name, expected: expected, received: count)
                }
                if files.fileExists(atPath: destination.path) {
                    _ = try files.replaceItemAt(destination, withItemAt: partial)
                } else {
                    try files.moveItem(at: partial, to: destination)
                }
            } catch {
                try? files.removeItem(at: partial)
                throw error
            }
            return count
        }
    }

    // MARK: Internals (callers hold the turn)

    private func size(_ name: String) async throws -> Int64 {
        let reply = try await expect("SIZE \(name)", 213)
        guard let size = Int64(reply.text) else {
            throw FTPError.unexpectedReply(command: "SIZE \(name)", reply: reply.joined)
        }
        return size
    }

    @discardableResult
    private func expect(_ text: String, _ code: Int) async throws -> FTPReply {
        let reply = try await command(text)
        guard reply.code == code else { throw FTPError.unexpectedReply(command: text, reply: reply.joined) }
        return reply
    }

    /// Sends one command line and reads its reply. `shown` replaces the line in errors (passwords).
    private func command(_ text: String, shown: String? = nil) async throws -> FTPReply {
        let label = shown ?? text
        guard let control else { throw FTPError.notConnected }
        try await control.send(Data((text + "\r\n").utf8), timeout: timeout, what: label)
        return try await readReply(for: label)
    }

    private func readReply(for label: String) async throws -> FTPReply {
        while true {
            while !lines.isEmpty {
                if let reply = try parser.feed(lines.removeFirst()) {
                    return reply
                }
            }
            guard let control else { throw FTPError.notConnected }
            guard let data = try await control.receive(timeout: timeout, what: label) else {
                throw FTPError.connectionClosed
            }
            received.append(data)
            while let newline = received.firstIndex(of: 0x0A) {
                var line = received[received.startIndex..<newline]
                if line.last == 0x0D {
                    line = line.dropLast()
                }
                lines.append(Self.text(Data(line)))
                received.removeSubrange(...newline)
            }
        }
    }

    private func transferToMemory(_ text: String) async throws -> Data {
        var data = Data()
        try await transfer(text) { data.append($0) }
        return data
    }

    /// Opens a passive data connection, sends `text`, hands every received chunk to `sink`, and reads
    /// the final reply. Once the server has started the transfer, any failure closes the session:
    /// its final reply would otherwise be read as the answer to the next command.
    private func transfer(_ text: String, into sink: (Data) throws -> Void) async throws {
        let data = try await openData(for: text)
        defer { data.cancel() }
        let first = try await command(text)
        guard first.isPreliminary else { throw FTPError.unexpectedReply(command: text, reply: first.joined) }
        do {
            while let chunk = try await data.receive(timeout: timeout, what: text) {
                try sink(chunk)
            }
            data.cancel()
            let final = try await readReply(for: text)
            guard final.isSuccess else { throw FTPError.unexpectedReply(command: text, reply: final.joined) }
        } catch let error as FTPError where !error.endsSession {
            throw error
        } catch {
            disconnect()
            throw error
        }
    }

    private func openData(for text: String) async throws -> NetworkChannel {
        var dataPort: UInt16?
        if tryEPSV {
            let reply = try await command("EPSV")
            if reply.code == 229 {
                dataPort = Self.port(epsv: reply.text)
                guard dataPort != nil else { throw FTPError.unexpectedReply(command: "EPSV", reply: reply.joined) }
            } else if reply.code >= 500 {
                tryEPSV = false
            } else {
                throw FTPError.unexpectedReply(command: "EPSV", reply: reply.joined)
            }
        }
        if dataPort == nil {
            let reply = try await expect("PASV", 227)
            dataPort = Self.port(pasv: reply.text)
            guard dataPort != nil else { throw FTPError.unexpectedReply(command: "PASV", reply: reply.joined) }
        }
        guard let dataHost else { throw FTPError.notConnected }
        let channel = try NetworkChannel(host: dataHost, port: dataPort!)
        try await channel.open(timeout: timeout, what: "data connection for \(text)")
        return channel
    }

    private func disconnect() {
        control?.cancel()
        control = nil
        dataHost = nil
    }

    /// Runs `body` when no other call is on the wire. A failure that leaves the stream in an unknown
    /// state closes the session.
    private func exclusive<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        defer {
            if waiting.isEmpty {
                busy = false
            } else {
                waiting.removeFirst().resume()
            }
        }
        do {
            return try await body()
        } catch let error as FTPError where error.endsSession {
            disconnect()
            throw error
        } catch let error as CancellationError {
            // The cancelled operation's reply may still arrive; the stream cannot be trusted.
            disconnect()
            throw error
        }
    }

    // MARK: Reply text

    /// `229 Entering Extended Passive Mode (|||50097|)` -> 50097 (RFC 2428).
    static func port(epsv text: String) -> UInt16? {
        guard let match = text.firstMatch(of: /\(\|\|\|(\d{1,5})\|\)/) else { return nil }
        return UInt16(match.output.1)
    }

    /// `227 Entering Passive Mode (h1,h2,h3,h4,p1,p2).` -> p1*256+p2. The address is ignored.
    static func port(pasv text: String) -> UInt16? {
        guard let match = text.firstMatch(of: /(\d{1,3}),(\d{1,3}),(\d{1,3}),(\d{1,3}),(\d{1,3}),(\d{1,3})/),
              let high = UInt16(match.output.5), let low = UInt16(match.output.6), high < 256, low < 256
        else { return nil }
        return high * 256 + low
    }

    /// Server text is ASCII in practice; anything else is read as UTF-8, or Latin-1 if not valid UTF-8.
    static func text(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)!
    }
}

extension FTPReply {
    /// All lines, joined with newlines, for error messages.
    var joined: String { lines.joined(separator: "\n") }
}
