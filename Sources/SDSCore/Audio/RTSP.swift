import Foundation
import Network

/// One RTSP response: status, headers (looked up without regard to case: the scanner's own docs spell
/// `Cseq`), and body.
public struct RTSPResponse: Sendable, Equatable {
    public var status: Int
    public var reason: String
    public var headers: [(name: String, value: String)]
    public var body: String

    public subscript(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public static func == (a: RTSPResponse, b: RTSPResponse) -> Bool {
        a.status == b.status && a.reason == b.reason && a.body == b.body
            && a.headers.map(\.name) == b.headers.map(\.name) && a.headers.map(\.value) == b.headers.map(\.value)
    }
}

/// Splits a byte stream into RTSP responses (head up to a blank line, then `Content-Length` bytes).
public struct RTSPResponseParser: Sendable {
    private var buffer = Data()
    public static let maximumHeadLength = 16 * 1024

    public init() {}

    public enum ParseError: Error, Equatable { case badStatusLine(String), headTooLong, badContentLength(String) }

    /// Feeds bytes; returns every response they complete.
    public mutating func append(_ data: Data) throws(ParseError) -> [RTSPResponse] {
        buffer.append(data)
        var out: [RTSPResponse] = []
        // Blank lines between messages are skipped, as HTTP clients do (RFC 2616 4.1).
        func skipBlankLines() {
            if let first = buffer.firstIndex(where: { $0 != 0x0D && $0 != 0x0A }) {
                buffer.removeSubrange(buffer.startIndex..<first)
            } else {
                buffer.removeAll()
            }
        }
        skipBlankLines()
        while let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) {
            let head = String(decoding: buffer[buffer.startIndex..<headEnd.lowerBound], as: UTF8.self)
            var lines = head.components(separatedBy: "\r\n")
            let statusLine = lines.removeFirst()
            let parts = statusLine.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count >= 2, parts[0].hasPrefix("RTSP/"), let status = Int(parts[1]) else {
                throw .badStatusLine(statusLine)
            }
            var headers: [(String, String)] = []
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers.append((String(line[..<colon]).trimmingCharacters(in: .whitespaces),
                                String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
            }
            var response = RTSPResponse(status: status, reason: parts.count > 2 ? parts[2] : "", headers: headers, body: "")
            let length: Int
            if let text = response["Content-Length"] {
                guard let value = Int(text), value >= 0, value < 1 << 20 else { throw .badContentLength(text) }
                length = value
            } else {
                length = 0
            }
            let bodyStart = headEnd.upperBound
            guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { break }
            let bodyEnd = buffer.index(bodyStart, offsetBy: length)
            response.body = String(decoding: buffer[bodyStart..<bodyEnd], as: UTF8.self)
            out.append(response)
            buffer = Data(buffer[bodyEnd...])
            skipBlankLines()
        }
        if buffer.count > Self.maximumHeadLength, buffer.range(of: Data("\r\n\r\n".utf8)) == nil {
            throw .headTooLong
        }
        return out
    }
}

/// A two-way byte stream, so the RTSP client can be tested without a network.
public protocol ByteStream: AnyObject, Sendable {
    /// Received bytes. Finishes when the stream closes or fails.
    var incoming: AsyncStream<Data> { get }
    func open() async throws
    func send(_ data: Data) async throws
    func close() async
}

/// A TCP connection (Network.framework).
public final class TCPByteStream: ByteStream, @unchecked Sendable {
    // @unchecked: mutable state is touched only on `queue`.
    public let incoming: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "MacSDS.TCPByteStream")
    private var waiter: CheckedContinuation<Void, Error>?
    private var finished = false

    private let host: String

    public init(host: String, port: UInt16) {
        self.host = host
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        (incoming, continuation) = AsyncStream.makeStream()
    }

    public func open() async throws {
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                self.waiter = waiter
                connection.stateUpdateHandler = { [weak self] state in self?.changed(state) }
                connection.start(queue: queue)
            }
        }
    }

    public func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    public func close() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                finish(nil)
                done.resume()
            }
        }
    }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            waiter?.resume()
            waiter = nil
            receive()
        case let .waiting(error), let .failed(error):
            finish(UDPTransport.openError(error, path: connection.currentPath, host: host))
        case .cancelled:
            finish(nil)
        default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self, !self.finished else { return }
            if let data, !data.isEmpty { self.continuation.yield(data) }
            if complete || error != nil { self.finish(error) } else { self.receive() }
        }
    }

    private func finish(_ error: Error?) {
        guard !finished else { return }
        finished = true
        waiter?.resume(throwing: error ?? CancellationError())
        waiter = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.finish()
    }
}

public enum RTSPError: Error, Equatable, CustomStringConvertible {
    case connectFailed(String)
    case timeout(method: String)
    case status(method: String, code: Int, reason: String)
    case closed
    case badReply(String)

    public var description: String {
        switch self {
        case let .connectFailed(why): "Could not reach the scanner's audio server: \(why)"
        case let .timeout(method): "The scanner's audio server did not answer \(method)."
        case let .status(method, code, reason): "The scanner's audio server refused \(method): \(code) \(reason)"
        case .closed: "The scanner closed the audio connection."
        case let .badReply(why): "Unexpected reply from the scanner's audio server: \(why)"
        }
    }
}

/// The SDS200's audio server, as Uniden's RTSP.pdf describes it and as recorded on the test SDS200:
/// RTSP/1.0 on TCP 554, `rtsp://<ip>/au:scanner.au`, G.711 u-law over RTP to ONE client port.
/// OPTIONS, DESCRIBE, SETUP, PLAY; GET_PARAMETER keeps the session alive; TEARDOWN ends it.
public actor RTSPClient {
    public nonisolated let url: String
    public private(set) var session: String?
    /// From the SETUP reply's `Transport` header.
    public private(set) var serverPort: UInt16?
    public private(set) var ssrc: UInt32?

    private let stream: any ByteStream
    private let timeout: Duration
    private var parser = RTSPResponseParser()
    private var cseq = 0
    private var pending: (cseq: Int, continuation: CheckedContinuation<RTSPResponse, Error>)?
    private var reader: Task<Void, Never>?
    private var closed = false
    /// The URL PLAY, GET_PARAMETER and TEARDOWN go to: DESCRIBE's `Content-Base` (with its slash).
    private var base: String

    public init(host: String, port: UInt16 = 554, stream: (any ByteStream)? = nil, timeout: Duration = .seconds(5)) {
        url = "rtsp://\(host)/au:scanner.au"
        base = url + "/"
        self.stream = stream ?? TCPByteStream(host: host, port: port)
        self.timeout = timeout
    }

    /// Connects and runs OPTIONS, DESCRIBE, SETUP and PLAY. RTP then flows to `clientPort`.
    public func start(clientPort: UInt16) async throws {
        do {
            try await stream.open()
        } catch {
            throw RTSPError.connectFailed("\(error)")
        }
        let incoming = stream.incoming
        reader = Task { [weak self] in
            for await data in incoming { await self?.received(data) }
            await self?.streamEnded()
        }
        _ = try await request("OPTIONS", url)
        let describe = try await request("DESCRIBE", url, ["Accept: application/sdp"])
        guard describe.body.contains("m=audio"), describe.body.contains("RTP/AVP 0") else {
            throw RTSPError.badReply("no G.711 u-law audio in the session description")
        }
        if let contentBase = describe["Content-Base"] { base = contentBase.hasSuffix("/") ? contentBase : contentBase + "/" }
        let control = Self.control(in: describe.body) ?? "trackID=1"
        let trackURL = control.hasPrefix("rtsp://") ? control : base + control
        let setup = try await request("SETUP", trackURL, ["Transport: RTP/AVP;unicast;client_port=\(clientPort)"])
        guard let sessionHeader = setup["Session"] else { throw RTSPError.badReply("SETUP gave no Session") }
        session = String(sessionHeader.prefix(while: { $0 != ";" })).trimmingCharacters(in: .whitespaces)
        if let transport = setup["Transport"] {
            serverPort = Self.parameter("server_port", in: transport).flatMap { UInt16($0.prefix(while: \.isNumber)) }
            ssrc = Self.parameter("ssrc", in: transport).flatMap { UInt32($0) }
        }
        _ = try await request("PLAY", base, ["Range: npt=0.000-"])
    }

    /// GET_PARAMETER, which keeps the session alive (send well inside 60 s; sdsctl uses 15 s).
    public func keepAlive() async throws {
        _ = try await request("GET_PARAMETER", base)
    }

    /// TEARDOWN (best effort) and close.
    public func stop() async {
        if session != nil, !closed {
            _ = try? await request("TEARDOWN", base)
        }
        session = nil
        await stream.close()
        reader?.cancel()
    }

    // MARK: Requests

    private func request(_ method: String, _ target: String, _ extra: [String] = []) async throws -> RTSPResponse {
        guard !closed else { throw RTSPError.closed }
        cseq += 1
        let number = cseq
        var lines = ["\(method) \(target) RTSP/1.0", "CSeq: \(number)", "User-Agent: MacSDS"]
        if let session, method != "SETUP" { lines.append("Session: \(session)") }
        lines.append(contentsOf: extra)
        let text = lines.joined(separator: "\r\n") + "\r\n\r\n"
        let timeout = self.timeout
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { await self?.expire(number, method: method) }
        }
        defer { timer.cancel() }
        let response: RTSPResponse = try await withCheckedThrowingContinuation { continuation in
            pending = (number, continuation)
            let stream = self.stream
            Task {
                do { try await stream.send(Data(text.utf8)) } catch { self.fail(number, RTSPError.closed) }
            }
        }
        guard response.status == 200 else {
            throw RTSPError.status(method: method, code: response.status, reason: response.reason)
        }
        return response
    }

    private func received(_ data: Data) {
        do {
            for response in try parser.append(data) {
                guard let pending, response["CSeq"].flatMap(Int.init) == pending.cseq else { continue }
                self.pending = nil
                pending.continuation.resume(returning: response)
            }
        } catch {
            if let pending {
                self.pending = nil
                pending.continuation.resume(throwing: RTSPError.badReply("\(error)"))
            }
        }
    }

    private func expire(_ number: Int, method: String) {
        fail(number, RTSPError.timeout(method: method))
    }

    private func fail(_ number: Int, _ error: Error) {
        guard let pending, pending.cseq == number else { return }
        self.pending = nil
        pending.continuation.resume(throwing: error)
    }

    private func streamEnded() {
        closed = true
        if let pending {
            self.pending = nil
            pending.continuation.resume(throwing: RTSPError.closed)
        }
    }

    /// True once the TCP connection has closed.
    public var isClosed: Bool { closed }

    static func control(in sdp: String) -> String? {
        var inAudio = false
        for line in sdp.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("m=") { inAudio = line.hasPrefix("m=audio") }
            if inAudio, line.hasPrefix("a=control:") { return String(line.dropFirst(10)) }
        }
        return nil
    }

    static func parameter(_ name: String, in header: String) -> String? {
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces) == name {
                return String(pair[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}
