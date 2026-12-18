/// Plays back a capture as if it were a scanner.
///
/// Strict: each `send` must match the capture's next `tx` exactly, or it throws `replayMismatch`.
/// Received lines and connection changes between two commands are delivered when the earlier
/// command is sent (or on `open` for those before the first command). With `speed` 0 everything is
/// delivered at once; with 1 the captured delays are reproduced; 2 runs twice as fast.
public actor ReplayTransport: Transport {
    public nonisolated let endpoint: String
    public nonisolated let events: AsyncStream<TransportEvent>
    private let continuation: AsyncStream<TransportEvent>.Continuation
    private let capture: Capture
    private let speed: Double
    private var position = 0
    private var isOpen = false
    private var finished = false

    public init(_ capture: Capture, speed: Double = 0) {
        precondition(speed >= 0)
        self.capture = capture
        self.speed = speed
        self.endpoint = "replay:" + capture.header.endpoint
        (events, continuation) = AsyncStream.makeStream()
    }

    public func open() async throws {
        guard !isOpen, !finished else { throw TransportError.alreadyOpen }
        isOpen = true
        await deliverUntilNextCommand()
    }

    public func send(_ line: String) async throws {
        guard isOpen else { throw TransportError.notOpen }
        try TransportError.checkCommand(line)
        guard position < capture.events.count, case let .tx(expected) = capture.events[position].kind else {
            throw TransportError.replayMismatch(expected: nil, actual: line)
        }
        guard expected == line else { throw TransportError.replayMismatch(expected: expected, actual: line) }
        position += 1
        await deliverUntilNextCommand()
    }

    public func close() async {
        guard !finished else { return }
        finish(reason: nil)
    }

    /// True once every event in the capture has been consumed.
    public var isExhausted: Bool { position == capture.events.count }

    private func deliverUntilNextCommand() async {
        while position < capture.events.count {
            let event = capture.events[position]
            if case .tx = event.kind { return }
            if speed > 0, event.delayMS > 0 {
                try? await Task.sleep(for: .milliseconds(event.delayMS / speed))
            }
            position += 1
            switch event.kind {
            case let .rx(text, datagram): continuation.yield(.line(text, datagram: datagram))
            case .connection(true): continuation.yield(.connected)
            case .connection(false):
                finish(reason: "capture recorded a disconnect")
                return
            case .tx: break
            }
        }
    }

    private func finish(reason: String?) {
        finished = true
        isOpen = false
        continuation.yield(.disconnected(reason: reason))
        continuation.finish()
    }
}
