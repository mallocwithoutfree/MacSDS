import Foundation
import Testing
@testable import SDSCore

/// A transport the test drives: `responder` answers each sent line (with how many times that exact
/// line has been sent so far), and `push` delivers events at any moment.
final class ScriptedTransport: Transport, @unchecked Sendable {
    typealias Responder = @Sendable (_ line: String, _ count: Int) -> [TransportEvent]

    let endpoint: String
    let events: AsyncStream<TransportEvent>
    private let continuation: AsyncStream<TransportEvent>.Continuation
    private let lock = NSLock()
    private var sentLines: [String] = []
    private let responder: Responder

    init(endpoint: String = "usb://test", responder: @escaping Responder = { _, _ in [] }) {
        self.endpoint = endpoint
        self.responder = responder
        (events, continuation) = AsyncStream.makeStream()
    }

    var sent: [String] { lock.withLock { sentLines } }

    func open() async throws { continuation.yield(.connected) }

    func send(_ line: String) async throws {
        let count = lock.withLock {
            sentLines.append(line)
            return sentLines.filter { $0 == line }.count
        }
        for event in responder(line, count) { continuation.yield(event) }
    }

    func push(_ events: [TransportEvent]) {
        for event in events { continuation.yield(event) }
    }

    func close() async {
        continuation.yield(.disconnected(reason: nil))
        continuation.finish()
    }
}

/// Pieces of the real captures, for building edited sessions.
enum CaptureParts {
    /// The received events that follow `command` in a capture, up to the next command.
    static func reply(to command: String, in fixture: String) throws -> [TransportEvent] {
        let capture = try Capture(jsonLines: Fixtures.text(fixture))
        guard let start = capture.events.firstIndex(where: { $0.kind == .tx(command) }) else { return [] }
        var out: [TransportEvent] = []
        for event in capture.events[(start + 1)...] {
            switch event.kind {
            case .tx: return out
            case let .rx(text, datagram): out.append(.line(text, datagram: datagram))
            case .connection: return out
            }
        }
        return out
    }

    static let usbStatus = "captures/sds100-fw1.10.00-usb-status.jsonl"
    static let udpStatus = "captures/sds200-fw1.10.07-udp-status.jsonl"
    static let usbPush = "captures/sds100-fw1.10.00-usb-push.jsonl"
    static let udpDepartments = "captures/sds200-fw1.10.07-udp-departments.jsonl"

    /// The first PSI document of the SDS100 push capture.
    static func usbPushDocument() throws -> [TransportEvent] {
        let all = try reply(to: "PSI,500", in: usbPush)
        let lines = all.compactMap { event -> String? in
            if case let .line(text, _) = event { text } else { nil }
        }
        guard let start = lines.firstIndex(of: "PSI,<XML>,"), let end = lines.firstIndex(of: "</ScannerInfo>") else { return [] }
        return lines[start...end].map { .line($0) }
    }

    static func lines(_ events: [TransportEvent]) -> [String] {
        events.compactMap { if case let .line(text, _) = $0 { text } else { nil } }
    }
}

private func collect(_ stream: AsyncStream<UnsolicitedEvent>) async -> [UnsolicitedEvent] {
    var all: [UnsolicitedEvent] = []
    for await event in stream { all.append(event) }
    return all
}

@Suite("ScannerConnection on the recorded captures", .timeLimit(.minutes(1)))
struct ScannerConnectionReplayTests {
    private func connection(_ fixture: String) throws -> ScannerConnection {
        ScannerConnection(transport: ReplayTransport(try Capture(jsonLines: Fixtures.text(fixture))))
    }

    @Test("SDS100 over USB and SDS200 over UDP identify themselves")
    func identify() async throws {
        let usb = try connection("captures/sds100-fw1.10.00-usb-identify.jsonl")
        try await usb.open()
        #expect(try await usb.model() == "SDS100")
        #expect(try await usb.firmwareVersion() == "1.10.00")
        await usb.close()

        let udp = try connection("captures/sds200-fw1.10.07-udp-identify.jsonl")
        try await udp.open()
        #expect(try await udp.model() == "SDS200")
        #expect(try await udp.firmwareVersion() == "1.10.07")
        await udp.close()
    }

    @Test("Volume and squelch reads on both scanners")
    func levels() async throws {
        let usb = try connection("captures/sds100-fw1.10.00-usb-levels.jsonl")
        try await usb.open()
        #expect(try await usb.volume() == 7)
        #expect(try await usb.squelch() == 2)
        await usb.close()

        let udp = try connection("captures/sds200-fw1.10.07-udp-levels.jsonl")
        try await udp.open()
        #expect(try await udp.volume() == 4)
        #expect(try await udp.squelch() == 9)
        await udp.close()
    }

    @Test("GSI over USB parses into a status")
    func usbStatus() async throws {
        let usb = try connection(CaptureParts.usbStatus)
        try await usb.open()
        let status = try await usb.status()
        #expect(status.mode == "Trunk Scan")
        #expect(status.screen == "trunk_scan")
        #expect(status.monitorList?.name == "Full Database")
        #expect(status.monitorList?.index == 4_294_967_295)
        #expect(status.monitorList?.databaseCounter == 0)
        #expect(status.system?.name == "Arkansas Wireless Information Network (AWIN)")
        #expect(status.system?.index == 56844)
        #expect(status.system?.kind == "P25 Trunk")
        #expect(status.system?.avoid == .off)
        #expect(status.system?.isHeld == false)
        #expect(status.department?.name == "Arkansas DOT - Arkansas Highway Police (AHP)")
        #expect(status.channel?.kind == .talkgroup)
        #expect(status.channel?.name == "District 3 - Dispatch")
        #expect(status.channel?.talkgroup == "TGID:3215")
        #expect(status.channel?.serviceType == "Law Dispatch")
        #expect(status.channel?.target == .talkgroup(57930))
        #expect(status.site?.name == "Fayetteville Simulcast")
        #expect(status.siteFrequency == .init(frequency: "857.737500MHz", subAudio: "NAC 184h"))
        #expect(status.unitID == "UID:1")
        #expect(status.property.volume == 7)
        #expect(status.property.squelch == 2)
        #expect(status.property.signal == 3)
        #expect(status.property.rssi == -107)
        #expect(status.property.isAudioOpen == true)
        #expect(status.property.p25Status == "P25")
        #expect(status.elements["DualWatch"]?["PRI"] == "Off")
        await usb.close()
    }

    @Test("GSI over UDP parses into a status")
    func udpStatus() async throws {
        let udp = try connection(CaptureParts.udpStatus)
        try await udp.open()
        let status = try await udp.status()
        #expect(status.system?.index == 55453)
        #expect(status.channel?.name == "Rogers Fire Ch. A - Main")
        #expect(status.channel?.talkgroup == "TGID:2952")
        #expect(status.property.volume == 4)
        #expect(status.property.squelch == 9)
        await udp.close()
    }

    @Test("Status push: PSI,OK answers the command, the documents go to the unsolicited stream", arguments: [
        CaptureParts.usbPush, "captures/sds200-fw1.10.07-udp-push.jsonl",
    ])
    func push(fixture: String) async throws {
        let scanner = try connection(fixture)
        try await scanner.open()
        try await scanner.startStatusPush(intervalMS: 500)
        try await scanner.stopStatusPush()
        await scanner.close()
        let events = await collect(scanner.unsolicited)
        let documents = events.compactMap { if case let .document(reply) = $0 { reply } else { nil } }
        #expect(documents.count == 10)
        #expect(documents.allSatisfy { $0.token == "PSI" && $0.root == "ScannerInfo" })
        for document in documents {
            let status = try ScannerStatus(document)
            #expect(status.system?.name == "Arkansas Wireless Information Network (AWIN)")
        }
        #expect(!events.contains { if case .malformed = $0 { true } else { false } })
        #expect(events.last.map { if case .disconnected = $0 { true } else { false } } == true)
    }

    @Test("GLT,DEPT over UDP: 12 parts come back as one document of 124 departments")
    func departments() async throws {
        let udp = try connection(CaptureParts.udpDepartments)
        try await udp.open()
        guard case let .document(reply) = try await udp.send(.departments(system: 55453)) else {
            Issue.record("expected a document")
            return
        }
        #expect(reply.parts == 12)
        #expect(reply.root == "GLT")
        #expect(reply.lines.filter { $0.contains("<DEPT ") }.count == 124)
        #expect(!reply.lines.contains { $0.contains("<Footer") })
        #expect(reply.lines.first == "<?xml version=\"1.0\" encoding=\"utf-8\"?>")
        #expect(reply.lines.last == "</GLT>")
        #expect(XMLParser(data: Data(reply.text.utf8)).parse())
        await udp.close()
    }

    @Test("GLT,FL over UDP: one part with its Footer removed")
    func favorites() async throws {
        let udp = try connection("captures/sds200-fw1.10.07-udp-favorites.jsonl")
        try await udp.open()
        guard case let .document(reply) = try await udp.send(.favoritesLists) else {
            Issue.record("expected a document")
            return
        }
        #expect(reply.parts == 1)
        #expect(reply.lines.filter { $0.contains("<FL ") }.count == 2)
        #expect(!reply.lines.contains { $0.contains("<Footer") })
        await udp.close()
    }
}

/// Faults injected into edited copies of the real captures (plan M2 task 2).
@Suite("ScannerConnection faults (edited real captures)", .timeLimit(.minutes(1)))
struct ScannerConnectionFaultTests {
    static let quick = ScannerConnection.Options(timeout: .milliseconds(150), resendAttempts: 0,
                                                 partGrace: .milliseconds(50), lateReplyWindow: .seconds(5))
    static var quickUDP: ScannerConnection.Options {
        var options = quick
        options.resendAttempts = 1
        return options
    }

    @Test("A reply that never comes times out, and the next command still goes out")
    func noReply() async throws {
        let transport = ScriptedTransport { line, _ in line == "MDL" ? [.line("MDL,SDS100")] : [] }
        let scanner = ScannerConnection(transport: transport, options: Self.quick)
        try await scanner.open()
        await #expect(throws: ScannerError.timeout(command: "VOL")) { try await scanner.volume() }
        #expect(try await scanner.model() == "SDS100")
        #expect(transport.sent == ["VOL", "MDL"])
        await scanner.close()
    }

    @Test("A PSI document arriving between a command and its reply goes to the unsolicited stream")
    func pushDuringCommand() async throws {
        let push = try CaptureParts.usbPushDocument()
        let gsi = try CaptureParts.reply(to: "GSI", in: CaptureParts.usbStatus)
        let transport = ScriptedTransport { line, _ in
            line == "GSI" ? push + [.line("PSI,OK")] + gsi : (line == "VOL" ? push + [.line("VOL,7")] : [])
        }
        let scanner = ScannerConnection(transport: transport, options: Self.quick)
        try await scanner.open()
        let status = try await scanner.status()
        #expect(status.channel?.talkgroup == "TGID:3215")
        #expect(try await scanner.volume() == 7)
        await scanner.close()
        let events = await collect(scanner.unsolicited)
        #expect(events.filter { if case .document = $0 { true } else { false } }.count == 2)
        #expect(events.contains(.line("PSI,OK")))
    }

    @Test("The transport dropping mid-reply fails the command in flight and the queued one")
    func dropMidCommand() async throws {
        let gsi = try CaptureParts.reply(to: "GSI", in: CaptureParts.usbStatus)
        let transport = ScriptedTransport { line, _ in line == "GSI" ? Array(gsi.prefix(5)) : [] }
        let scanner = ScannerConnection(transport: transport, options: .init(timeout: .seconds(10)))
        try await scanner.open()
        let first = Task { try await scanner.status() }
        try await Task.sleep(for: .milliseconds(50))
        let second = Task { try await scanner.volume() }
        try await Task.sleep(for: .milliseconds(50))
        transport.push([.disconnected(reason: "unplugged")])
        await #expect(throws: ScannerError.disconnected(reason: "unplugged")) { try await first.value }
        await #expect(throws: ScannerError.disconnected(reason: "unplugged")) { try await second.value }
        #expect(transport.sent == ["GSI"])
        await #expect(throws: ScannerError.disconnected(reason: "unplugged")) { try await scanner.model() }
        let events = await collect(scanner.unsolicited)
        #expect(events == [.malformed("a GSI document was cut off after 4 lines"), .disconnected(reason: "unplugged")])
    }

    @Test("A cut-off document is reported, and the complete one after it answers the command")
    func truncated() async throws {
        let gsi = try CaptureParts.reply(to: "GSI", in: CaptureParts.usbStatus)
        let transport = ScriptedTransport { line, _ in line == "GSI" ? Array(gsi.prefix(6)) + gsi : [] }
        let scanner = ScannerConnection(transport: transport, options: Self.quick)
        try await scanner.open()
        #expect(try await scanner.status().system?.index == 56844)
        await scanner.close()
        let events = await collect(scanner.unsolicited)
        #expect(events.first == .malformed("a GSI document was cut off after 5 lines"))
    }

    @Test("A cut-off document and nothing after it: the command times out")
    func truncatedOnly() async throws {
        let gsi = try CaptureParts.reply(to: "GSI", in: CaptureParts.usbStatus)
        let transport = ScriptedTransport { line, _ in line == "GSI" ? Array(gsi.prefix(6)) + [.line("PSI,OK")] : [] }
        let scanner = ScannerConnection(transport: transport, options: Self.quick)
        try await scanner.open()
        await #expect(throws: ScannerError.timeout(command: "GSI")) { try await scanner.status() }
        await scanner.close()
    }

    /// The GLT,DEPT capture's 12 datagrams, without some part numbers.
    static func departmentParts(dropping missing: Set<Int>) throws -> [TransportEvent] {
        try CaptureParts.reply(to: "GLT,DEPT,55453", in: CaptureParts.udpDepartments).filter {
            guard case let .line(_, datagram) = $0, let datagram else { return true }
            return !missing.contains(datagram)
        }
    }

    @Test("UDP: a lost part is asked for again by re-sending the request")
    func lostPartThenResend() async throws {
        let partial = try Self.departmentParts(dropping: [5])
        let full = try Self.departmentParts(dropping: [])
        let transport = ScriptedTransport(endpoint: "udp://test:50536") { _, count in count == 1 ? partial : full }
        let scanner = ScannerConnection(transport: transport, options: Self.quickUDP)
        try await scanner.open()
        guard case let .document(reply) = try await scanner.send(.departments(system: 55453)) else {
            Issue.record("expected a document")
            return
        }
        #expect(reply.lines.filter { $0.contains("<DEPT ") }.count == 124)
        #expect(transport.sent == ["GLT,DEPT,55453", "GLT,DEPT,55453"])
        await scanner.close()
    }

    @Test("UDP: a part lost twice gives up and says which parts came")
    func lostPartTwice() async throws {
        let partial = try Self.departmentParts(dropping: [5])
        let transport = ScriptedTransport(endpoint: "udp://test:50536") { _, _ in partial }
        let scanner = ScannerConnection(transport: transport, options: Self.quickUDP)
        try await scanner.open()
        await #expect(throws: ScannerError.incompleteReply(command: "GLT,DEPT,55453",
                                                         receivedParts: [1, 2, 3, 4, 6, 7, 8, 9, 10, 11, 12])) {
            try await scanner.send(.departments(system: 55453))
        }
        await scanner.close()
    }

    @Test("UDP: parts arriving out of order are put back in order")
    func reordered() async throws {
        var parts = try Self.departmentParts(dropping: [])
        let fourth = parts.filter { if case let .line(_, d) = $0 { d == 4 } else { false } }
        parts.removeAll { if case let .line(_, d) = $0 { d == 4 } else { false } }
        parts.append(contentsOf: fourth)
        let transport = ScriptedTransport(endpoint: "udp://test:50536") { [parts] _, _ in parts }
        let scanner = ScannerConnection(transport: transport, options: Self.quickUDP)
        try await scanner.open()
        guard case let .document(reply) = try await scanner.send(.departments(system: 55453)) else {
            Issue.record("expected a document")
            return
        }
        let full = try Self.departmentParts(dropping: [])
        let expectedOrder = CaptureParts.lines(full).filter { $0.contains("<DEPT ") }
        #expect(reply.lines.filter { $0.contains("<DEPT ") } == expectedOrder)
        #expect(transport.sent.count == 1)
        await scanner.close()
    }

    @Test("A reply arriving after its timeout is set aside, not taken by the next command")
    func lateReply() async throws {
        let transport = ScriptedTransport { line, count in
            guard line == "VOL" else { return [] }
            return count == 1 ? [] : [.line("VOL,7"), .line("VOL,8")]
        }
        let scanner = ScannerConnection(transport: transport, options: Self.quick)
        try await scanner.open()
        await #expect(throws: ScannerError.timeout(command: "VOL")) { try await scanner.volume() }
        #expect(try await scanner.volume() == 8)
        await scanner.close()
        let events = await collect(scanner.unsolicited)
        #expect(events.contains(.lateReply(token: "VOL")))
    }

    @Test("UDP: a key press that times out is never sent twice")
    func keyNotRepeated() async throws {
        let transport = ScriptedTransport(endpoint: "udp://test:50536")
        let scanner = ScannerConnection(transport: transport, options: Self.quickUDP)
        try await scanner.open()
        await #expect(throws: ScannerError.timeout(command: "KEY,E,P")) { try await scanner.press(.enter) }
        #expect(transport.sent == ["KEY,E,P"])
        await scanner.close()
    }

    @Test("UDP: a lost read reply is asked for once more")
    func readRepeated() async throws {
        let transport = ScriptedTransport(endpoint: "udp://test:50536") { line, count in
            line == "VOL" && count == 2 ? [.line("VOL,4", datagram: 1)] : []
        }
        let scanner = ScannerConnection(transport: transport, options: Self.quickUDP)
        try await scanner.open()
        #expect(try await scanner.volume() == 4)
        #expect(transport.sent == ["VOL", "VOL"])
        await scanner.close()
    }

    @Test("NG and ERR replies are refusals")
    func refusals() async throws {
        let transport = ScriptedTransport { line, _ in
            switch line {
            case "VOL,5": [.line("VOL,NG")]
            case "KEY,E,P": [.line("ERR")]
            default: []
            }
        }
        let scanner = ScannerConnection(transport: transport, options: Self.quick)
        try await scanner.open()
        await #expect(throws: ScannerError.rejected(command: "VOL,5", reply: "VOL,NG")) { try await scanner.setVolume(5) }
        await #expect(throws: ScannerError.rejected(command: "KEY,E,P", reply: "ERR")) { try await scanner.press(.enter) }
        await scanner.close()
    }

    @Test("Commands go out one at a time, in call order")
    func oneAtATime() async throws {
        let transport = ScriptedTransport { line, _ in
            switch line {
            case "MDL": [.line("MDL,SDS100")]
            case "VOL": [.line("VOL,7")]
            case "SQL": [.line("SQL,2")]
            default: []
            }
        }
        let scanner = ScannerConnection(transport: transport, options: Self.quick)
        try await scanner.open()
        async let model = scanner.model()
        async let volume = scanner.volume()
        async let squelch = scanner.squelch()
        let results = try await (model, volume, squelch)
        #expect(results.0 == "SDS100" && results.1 == 7 && results.2 == 2)
        #expect(Set(transport.sent) == ["MDL", "VOL", "SQL"])
        #expect(transport.sent.count == 3)
        await scanner.close()
    }

    @Test("A cancelled command that has not gone out never reaches the wire")
    func cancelQueued() async throws {
        let transport = ScriptedTransport { line, _ in line == "MDL" ? [.line("MDL,SDS100")] : [] }
        let scanner = ScannerConnection(transport: transport, options: .init(timeout: .milliseconds(300)))
        try await scanner.open()
        let blocking = Task { try? await scanner.volume() }  // never answered: holds the wire 300 ms
        try await Task.sleep(for: .milliseconds(30))
        let queued = Task { try await scanner.squelch() }
        try await Task.sleep(for: .milliseconds(30))
        queued.cancel()
        await #expect(throws: CancellationError.self) { try await queued.value }
        _ = await blocking.value
        #expect(try await scanner.model() == "SDS100")
        #expect(transport.sent == ["VOL", "MDL"])
        await scanner.close()
    }
}

@Suite("Command allowlist")
struct ScannerCommandTests {
    @Test("Wire forms")
    func wire() throws {
        #expect(try ScannerCommand.model.encoded() == "MDL")
        #expect(try ScannerCommand.statusPush(intervalMS: 500).encoded() == "PSI,500")
        #expect(try ScannerCommand.statusPush(intervalMS: 0).encoded() == "PSI,0")
        #expect(try ScannerCommand.key(.enter).encoded() == "KEY,E,P")
        #expect(try ScannerCommand.key(.knobPush).encoded() == "KEY,^,P")
        #expect(try ScannerCommand.hold(.system(56844)).encoded() == "HLD,SYS,56844,")
        #expect(try ScannerCommand.hold(.department(57916, system: 56844)).encoded() == "HLD,DEPT,57916,56844")
        #expect(try ScannerCommand.avoid(.talkgroup(57930), .permanent).encoded() == "AVD,TGID,57930,,1")
        #expect(try ScannerCommand.avoid(.channel(12), .stop).encoded() == "AVD,CFREQ,12,,3")
        #expect(try ScannerCommand.next(.site(57063), count: 2).encoded() == "NXT,SITE,57063,,2")
        #expect(try ScannerCommand.previous(.system(1), count: 1).encoded() == "PRV,SYS,1,,1")
        #expect(try ScannerCommand.setVolume(29).encoded() == "VOL,29")
        #expect(try ScannerCommand.setSquelch(0).encoded() == "SQL,0")
        #expect(try ScannerCommand.departments(system: 55453).encoded() == "GLT,DEPT,55453")
    }

    @Test("Out-of-range arguments cannot be encoded")
    func ranges() {
        #expect(throws: ScannerCommandError.outOfRange("volume", 30)) { try ScannerCommand.setVolume(30).encoded() }
        #expect(throws: ScannerCommandError.outOfRange("squelch", -1)) { try ScannerCommand.setSquelch(-1).encoded() }
        #expect(throws: ScannerCommandError.outOfRange("PSI interval", 50)) { try ScannerCommand.statusPush(intervalMS: 50).encoded() }
        #expect(throws: ScannerCommandError.outOfRange("step count", 9)) { try ScannerCommand.next(.system(1), count: 9).encoded() }
    }

    @Test("Only reads and level sets may be repeated")
    func repeatable() {
        #expect(ScannerCommand.status.isRepeatable)
        #expect(ScannerCommand.setVolume(3).isRepeatable)
        #expect(!ScannerCommand.key(.enter).isRepeatable)
        #expect(!ScannerCommand.hold(.system(1)).isRepeatable)
        #expect(!ScannerCommand.avoid(.system(1), .permanent).isRepeatable)
        #expect(!ScannerCommand.next(.system(1), count: 1).isRepeatable)
    }
}

@Suite("Document framer")
struct DocumentFramerTests {
    @Test("A self-closing root ends the document")
    func selfClosing() {
        var framer = DocumentFramer()
        #expect(framer.feed("GLT,<XML>,", datagram: nil).isEmpty)
        #expect(framer.feed("<?xml version=\"1.0\"?>", datagram: nil).isEmpty)
        #expect(framer.feed("<GLT />", datagram: nil) == [.document(.init(token: "GLT", root: "GLT",
            lines: ["<?xml version=\"1.0\"?>", "<GLT />"]))])
        #expect(!framer.isInsideDocument)
    }

    @Test("A new datagram ends a document that was not finished")
    func newDatagram() {
        var framer = DocumentFramer()
        _ = framer.feed("GSI,<XML>,", datagram: 1)
        _ = framer.feed("<ScannerInfo>", datagram: 1)
        #expect(framer.feed("  <System />", datagram: 2) == [.truncated(token: "GSI", lineCount: 1), .line("  <System />")])
    }

    @Test("Lines that are not documents pass through")
    func plainLines() {
        var framer = DocumentFramer()
        #expect(framer.feed("MDL,SDS100", datagram: nil) == [.line("MDL,SDS100")])
        #expect(framer.feed("<XML>,", datagram: nil) == [.line("<XML>,")])
    }
}

@Suite("USB port model")
struct USBPortModelTests {
    @Test("The model comes from the USB product name: both scanners use product ID 0x001A",
          arguments: [("SDS100 Serial Port", "SDS100"), ("SDS200 Serial Port", "SDS200"),
                      ("SDS150 Serial Port", "SDS150"), ("Serial Port", nil), ("BillBoard Device", nil)] as [(String, String?)])
    func model(name: String, expected: String?) {
        let port = SerialTransport.Port(path: "/dev/cu.usbmodem5101", vendorID: SerialTransport.unidenVendorID,
                                        productID: 0x001A, productName: name)
        #expect(port.knownModel == expected)
    }

    @Test("Not a Uniden port: no model, whatever the name says")
    func other() {
        let port = SerialTransport.Port(path: "/dev/cu.usbserial", vendorID: 0x0403, productID: 0x6001,
                                        productName: "SDS200 Serial Port")
        #expect(port.knownModel == nil)
    }
}
