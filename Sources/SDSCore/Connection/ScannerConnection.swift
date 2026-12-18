/// A reply to one command.
public enum ScannerReply: Sendable, Equatable {
    /// A one-line reply, e.g. `MDL,SDS100` or `VOL,OK`.
    case line(String)
    /// An XML reply, put back together if it came in parts.
    case document(XMLReply)
}

/// Everything the scanner sent that answers no command.
public enum UnsolicitedEvent: Sendable, Equatable {
    /// An XML document, e.g. a `PSI` status push.
    case document(XMLReply)
    /// A line that matched no command in flight.
    case line(String)
    /// A reply to a command that had already timed out (or was sent twice on UDP), with its token.
    case lateReply(token: String)
    /// Something that could not be used: a cut-off document, an over-long line.
    case malformed(String)
    /// The connection ended. `reason` is nil for a requested close. Always the last event.
    case disconnected(reason: String?)
}

public enum ScannerError: Error, Equatable, CustomStringConvertible {
    case notOpen
    /// No reply within the command's time limit.
    case timeout(command: String)
    /// The scanner answered `NG` or `ERR`.
    case rejected(command: String, reply: String)
    /// Some parts of a multi-part UDP reply never arrived, even after asking again.
    case incompleteReply(command: String, receivedParts: [Int])
    /// The reply did not have the expected form.
    case unexpectedReply(command: String, reply: String)
    case sendFailed(command: String, reason: String)
    case disconnected(reason: String?)

    public var description: String {
        switch self {
        case .notOpen: "Not connected to a scanner."
        case let .timeout(command): "The scanner did not answer \(command) in time."
        case let .rejected(command, reply): "The scanner refused \(command) (\(reply))."
        case let .incompleteReply(command, parts):
            "Part of the scanner's reply to \(command) was lost (received parts \(parts.map(String.init).joined(separator: ", ")))."
        case let .unexpectedReply(command, reply): "Unexpected reply to \(command): \(reply)"
        case let .sendFailed(command, reason): "Could not send \(command): \(reason)"
        case let .disconnected(reason): "The connection to the scanner ended" + (reason.map { ": \($0)" } ?? ".")
        }
    }
}

/// The single owner of a transport, and the only reader of it.
///
/// - One command on the wire at a time; callers of `send` queue in order.
/// - Each command has a time limit. On a timeout its caller gets `ScannerError.timeout` and the next
///   command goes out.
/// - A line answers the command in flight only if its leading token matches and its shape is the one
///   the command expects (a `PSI` command is answered by `PSI,OK`; `PSI,<XML>,` documents are pushes).
///   Everything else goes to `unsolicited`.
/// - A reply that arrives after its command timed out is reported as `lateReply`, not taken as the
///   answer to the next command with the same token (the scanner answers in order).
/// - On UDP, a multi-part reply is put back together; when parts are lost, a repeatable command is
///   sent again (Uniden's network spec says to re-send the request).
/// - When the transport ends, the command in flight and every queued one fail with `disconnected`.
///   Reconnecting is the caller's decision.
public actor ScannerConnection {
    public struct Options: Sendable {
        /// Time limit for one reply. Replies on the test scanners took 1-30 ms.
        public var timeout: Duration
        /// How many times a repeatable command is sent again after a timeout or a lost part.
        public var resendAttempts: Int
        /// How long to wait for missing parts once the last part of a UDP reply has arrived.
        public var partGrace: Duration
        /// How long a timed-out command's reply is still expected, and set aside as late.
        public var lateReplyWindow: Duration

        public init(timeout: Duration = .seconds(2), resendAttempts: Int = 0,
                    partGrace: Duration = .milliseconds(250), lateReplyWindow: Duration = .seconds(5)) {
            self.timeout = timeout
            self.resendAttempts = resendAttempts
            self.partGrace = partGrace
            self.lateReplyWindow = lateReplyWindow
        }

        /// USB is a reliable stream: never repeat. UDP may lose a datagram: repeat repeatable
        /// commands once.
        public static func `default`(for endpoint: String) -> Options {
            Options(resendAttempts: endpoint.hasPrefix("udp://") ? 1 : 0)
        }
    }

    public nonisolated let endpoint: String
    /// Status pushes and anything else unasked. Exactly one consumer may read it. Finishes after
    /// `.disconnected`.
    public nonisolated let unsolicited: AsyncStream<UnsolicitedEvent>

    private let transport: any Transport
    private let options: Options
    private let unsolicitedContinuation: AsyncStream<UnsolicitedEvent>.Continuation
    private let clock = ContinuousClock()

    private enum State { case idle, open, closed(String?) }
    private var state = State.idle
    private var readerTask: Task<Void, Never>?
    private var framer = DocumentFramer()

    private struct Pending {
        var id: Int
        var command: ScannerCommand
        var wire: String
        var continuation: CheckedContinuation<ScannerReply, Error>?
    }

    private struct InFlight {
        var pending: Pending
        var sends = 0
        var generation = 0
        var parts = FragmentSet()
        var deadline: Task<Void, Never>?
    }

    private var queue: [Pending] = []
    private var inFlight: InFlight?
    private var nextID = 0
    private var generation = 0
    /// Replies still expected for commands that timed out or were sent twice: token -> expiry times.
    private var lateReplies: [String: [ContinuousClock.Instant]] = [:]

    public init(transport: any Transport, options: Options? = nil) {
        self.transport = transport
        self.endpoint = transport.endpoint
        self.options = options ?? .default(for: transport.endpoint)
        (unsolicited, unsolicitedContinuation) = AsyncStream.makeStream()
    }

    /// Opens the transport and starts reading. Call once.
    public func open() async throws {
        guard case .idle = state else { throw TransportError.alreadyOpen }
        let events = transport.events
        readerTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                await self.handle(event)
            }
            await self?.transportEnded(reason: "the transport stopped")
        }
        do {
            try await transport.open()
            if case .idle = state { state = .open }
        } catch {
            transportEnded(reason: "\(error)")
            throw error
        }
    }

    /// Sends a command and waits for its reply. Commands go out one at a time, in call order.
    public func send(_ command: ScannerCommand) async throws -> ScannerReply {
        let wire = try command.encoded()
        guard case .open = state else {
            if case let .closed(reason) = state { throw ScannerError.disconnected(reason: reason) }
            throw ScannerError.notOpen
        }
        let id = nextID
        nextID += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.append(Pending(id: id, command: command, wire: wire, continuation: continuation))
                startNext()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    /// Closes the transport. Pending commands fail with `disconnected(reason: nil)`.
    public func close() async {
        if case .closed = state { return }
        await transport.close()
        transportEnded(reason: nil)
        await readerTask?.value
    }

    // MARK: Sending

    private func startNext() {
        guard inFlight == nil, case .open = state, !queue.isEmpty else { return }
        inFlight = InFlight(pending: queue.removeFirst())
        transmit()
    }

    private func transmit() {
        guard var flight = inFlight else { return }
        generation += 1
        flight.generation = generation
        flight.sends += 1
        flight.parts = FragmentSet()
        flight.deadline?.cancel()
        flight.deadline = deadlineTask(after: options.timeout, generation: generation)
        inFlight = flight
        let wire = flight.pending.wire
        let expected = generation
        Task {
            do {
                try await transport.send(wire)
            } catch {
                sendFailed(generation: expected, reason: "\(error)")
            }
        }
    }

    private func deadlineTask(after delay: Duration, generation: Int) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.deadlinePassed(generation: generation)
        }
    }

    private func deadlinePassed(generation: Int) {
        guard let flight = inFlight, flight.generation == generation else { return }
        if flight.pending.command.isRepeatable, flight.sends <= options.resendAttempts {
            transmit()
            return
        }
        let wire = flight.pending.wire
        let error: ScannerError = flight.parts.isEmpty
            ? .timeout(command: wire)
            : .incompleteReply(command: wire, receivedParts: flight.parts.received)
        finishInFlight(.failure(error), extraRepliesExpected: flight.sends)
    }

    private func sendFailed(generation: Int, reason: String) {
        guard let flight = inFlight, flight.generation == generation else { return }
        finishInFlight(.failure(ScannerError.sendFailed(command: flight.pending.wire, reason: reason)),
                       extraRepliesExpected: flight.sends - 1)
    }

    /// Ends the command in flight. `extraRepliesExpected` replies that may still arrive for it are set
    /// aside as late when they come.
    private func finishInFlight(_ result: Result<ScannerReply, Error>, extraRepliesExpected: Int) {
        guard let flight = inFlight else { return }
        flight.deadline?.cancel()
        inFlight = nil
        if extraRepliesExpected > 0 {
            let expiry = clock.now.advanced(by: options.lateReplyWindow)
            lateReplies[flight.pending.command.token, default: []]
                .append(contentsOf: Array(repeating: expiry, count: extraRepliesExpected))
        }
        flight.pending.continuation?.resume(with: result)
        startNext()
    }

    private func cancel(_ id: Int) {
        if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index).continuation?.resume(throwing: CancellationError())
        } else if inFlight?.pending.id == id {
            // The command is already on the wire: keep its slot until the reply or the timeout, so the
            // next command cannot take its reply. Only the caller stops waiting.
            inFlight?.pending.continuation?.resume(throwing: CancellationError())
            inFlight?.pending.continuation = nil
        }
    }

    // MARK: Receiving

    private func handle(_ event: TransportEvent) {
        switch event {
        case .connected:
            break
        case let .line(text, datagram):
            for output in framer.feed(text, datagram: datagram) { route(output) }
        case let .lineOverflow(discarded):
            unsolicitedContinuation.yield(.malformed("an over-long line (\(discarded) bytes) was dropped"))
        case let .disconnected(reason):
            transportEnded(reason: reason)
        }
    }

    private func route(_ output: DocumentFramer.Output) {
        switch output {
        case let .line(text):
            routeLine(text)
        case let .truncated(token, count):
            unsolicitedContinuation.yield(.malformed("a \(token) document was cut off after \(count) lines"))
        case let .document(document):
            routeDocument(document)
        }
    }

    private func routeLine(_ text: String) {
        let token = Self.token(of: text)
        guard let flight = inFlight else { return unmatched(.line(text), token: token) }
        let command = flight.pending.command
        let isRefusal = text == "ERR" || text == "NG"
            || (token == command.token && (text == "\(token),NG" || text.hasPrefix("\(token),ERR")))
        guard isRefusal || (token == command.token && command.replyKind == .line) else {
            return unmatched(.line(text), token: token)
        }
        if takeLateReply(token: command.token) { return }
        if isRefusal {
            finishInFlight(.failure(ScannerError.rejected(command: flight.pending.wire, reply: text)),
                           extraRepliesExpected: flight.sends - 1)
        } else {
            finishInFlight(.success(.line(text)), extraRepliesExpected: flight.sends - 1)
        }
    }

    private func routeDocument(_ document: DocumentFramer.Document) {
        let footer = FragmentSet.footer(of: document)
        guard var flight = inFlight, flight.pending.command.token == document.token,
              flight.pending.command.replyKind == .xml
        else {
            let reply = footer == nil
                ? XMLReply(token: document.token, root: document.root, lines: document.lines)
                : nil
            return unmatched(reply.map(UnsolicitedEvent.document) ?? .malformed("an unasked \(document.token) part"),
                             token: document.token)
        }
        guard let footer else {
            if takeLateReply(token: document.token) { return }
            let reply = XMLReply(token: document.token, root: document.root, lines: document.lines)
            return finishInFlight(.success(.document(reply)), extraRepliesExpected: flight.sends - 1)
        }
        if footer.number == 1, !flight.parts.isEmpty, flight.parts.received.contains(1) {
            // A part 1 again: a late copy of an earlier reply. Start over with this one.
            flight.parts = FragmentSet()
        }
        flight.parts.add(document, footer: footer)
        inFlight = flight
        if let reply = flight.parts.assembled(token: document.token) {
            if takeLateReply(token: document.token) {
                inFlight?.parts = FragmentSet()
                return
            }
            finishInFlight(.success(.document(reply)), extraRepliesExpected: flight.sends - 1)
        } else if flight.parts.hasGap {
            // The last part is in but some earlier one is not. Give stragglers a moment, then the
            // timeout path asks again (or gives up).
            inFlight?.deadline?.cancel()
            inFlight?.deadline = deadlineTask(after: options.partGrace, generation: flight.generation)
        }
    }

    private func unmatched(_ event: UnsolicitedEvent, token: String) {
        if case .document = event {
            // A document whose token was timed out earlier is a late reply, not a push. PSI documents
            // are never replies, so they are never taken as late.
            if token != "PSI", takeLateReply(token: token) { return }
        } else if case .line = event, takeLateReply(token: token) {
            return
        }
        unsolicitedContinuation.yield(event)
    }

    /// If a reply with this token is still expected from an earlier command, takes it as that late
    /// reply and reports it.
    private func takeLateReply(token: String) -> Bool {
        guard var expiries = lateReplies[token] else { return false }
        let now = clock.now
        expiries.removeAll { $0 < now }
        guard !expiries.isEmpty else {
            lateReplies[token] = nil
            return false
        }
        expiries.removeFirst()
        lateReplies[token] = expiries.isEmpty ? nil : expiries
        unsolicitedContinuation.yield(.lateReply(token: token))
        return true
    }

    private func transportEnded(reason: String?) {
        if case .closed = state { return }
        state = .closed(reason)
        if let output = framer.flush() { route(output) }
        let error = ScannerError.disconnected(reason: reason)
        if let flight = inFlight {
            flight.deadline?.cancel()
            inFlight = nil
            flight.pending.continuation?.resume(throwing: error)
        }
        let waiting = queue
        queue = []
        for pending in waiting { pending.continuation?.resume(throwing: error) }
        unsolicitedContinuation.yield(.disconnected(reason: reason))
        unsolicitedContinuation.finish()
    }

    /// The text before the first comma: `VOL,7` -> `VOL`.
    static func token(of line: String) -> String {
        String(line.prefix(while: { $0 != "," }))
    }
}
