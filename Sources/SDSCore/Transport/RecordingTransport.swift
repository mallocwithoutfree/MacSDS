import Foundation

/// Wraps another transport and writes everything that passes through to a capture file.
///
/// The file is written as events happen (header first, one line per event), so a crash keeps
/// everything recorded so far. Each literal in `redactions` is replaced by `<redacted:N>` (N counts
/// from 1 in list order) in the file only; the live session is unchanged. sdsctl does the same.
public actor RecordingTransport: Transport {
    public nonisolated let endpoint: String
    public nonisolated let events: AsyncStream<TransportEvent>
    private let continuation: AsyncStream<TransportEvent>.Continuation
    private let inner: any Transport
    private let redactions: [String]
    private let file: FileHandle
    private let clock = ContinuousClock()
    private var lastEvent: ContinuousClock.Instant
    private var pump: Task<Void, Never>?
    private var connected = false

    public init(_ inner: any Transport, recordingTo url: URL, redactions: [String] = [],
                createdAt: Date = Date()) throws {
        self.inner = inner
        self.endpoint = inner.endpoint
        self.redactions = redactions.filter { !$0.isEmpty }
        (events, continuation) = AsyncStream.makeStream()
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw TransportError.openFailed("cannot create \(url.path)")
        }
        file = try FileHandle(forWritingTo: url)
        lastEvent = clock.now
        let header = Capture.Header(
            endpoint: Self.redact(inner.endpoint, self.redactions),
            createdAt: ISO8601DateFormatter().string(from: createdAt))
        try file.write(contentsOf: Data((Capture.jsonLine(for: header) + "\n").utf8))
    }

    public func open() async throws {
        // Runs on this actor (it inherits the actor's isolation), one event at a time, in order.
        pump = Task { [inner] in
            for await event in inner.events { self.forward(event) }
            self.innerFinished()
        }
        try await inner.open()
    }

    /// Records the command before sending it: replies can arrive (and be recorded) before the inner
    /// transport's `send` returns, and the capture must show the command first.
    public func send(_ line: String) async throws {
        try TransportError.checkCommand(line)
        record(.tx(line))
        try await inner.send(line)
    }

    public func close() async {
        await inner.close()
        await pump?.value
    }

    private func forward(_ event: TransportEvent) {
        switch event {
        case .connected:
            if !connected { connected = true; record(.connection(true)) }
        case let .line(text, datagram):
            record(.rx(text, datagram: datagram))
        case .lineOverflow:
            break  // nothing usable to record; the live consumer still sees it
        case .disconnected:
            if connected { connected = false; record(.connection(false)) }
        }
        continuation.yield(event)
    }

    private func innerFinished() {
        continuation.finish()
        try? file.synchronize()
        try? file.close()
    }

    private func record(_ kind: Capture.Event.Kind) {
        let now = clock.now
        let elapsed = now - lastEvent
        lastEvent = now
        let delay = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        let redacted: Capture.Event.Kind = switch kind {
        case let .tx(text): .tx(Self.redact(text, redactions))
        case let .rx(text, datagram): .rx(Self.redact(text, redactions), datagram: datagram)
        case .connection: kind
        }
        let line = Capture.jsonLine(for: .init(redacted, delayMS: delay)) + "\n"
        try? file.write(contentsOf: Data(line.utf8))
    }

    static func redact(_ text: String, _ redactions: [String]) -> String {
        var result = text
        for (index, secret) in redactions.enumerated() {
            result = result.replacingOccurrences(of: secret, with: "<redacted:\(index + 1)>")
        }
        return result
    }
}
