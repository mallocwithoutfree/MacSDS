import Foundation
import Testing
@testable import SDSCore

@Suite("Replay and recording transports")
struct ReplayTransportTests {
    static let identify = "captures/sds100-fw1.10.00-usb-identify.jsonl"

    @Test("Replaying the test SDS100 identify session answers MDL and VER")
    func replayIdentify() async throws {
        let replay = ReplayTransport(try Capture(jsonLines: Fixtures.text(Self.identify)))
        var events = replay.events.makeAsyncIterator()
        try await replay.open()
        #expect(await events.next() == .connected)
        try await replay.send("MDL")
        #expect(await events.next() == .line("MDL,SDS100"))
        try await replay.send("VER")
        #expect(await events.next() == .line("VER,Version 1.10.00"))
        // The capture ends with the port closing, which the replay reproduces.
        #expect(await events.next() == .disconnected(reason: "capture recorded a disconnect"))
        #expect(await events.next() == nil)
        #expect(await replay.isExhausted)
        await replay.close()  // harmless after the end
    }

    @Test("A command the capture does not expect fails with what was expected")
    func mismatch() async throws {
        let replay = ReplayTransport(try Capture(jsonLines: Fixtures.text(Self.identify)))
        try await replay.open()
        await #expect(throws: TransportError.replayMismatch(expected: "MDL", actual: "VER")) {
            try await replay.send("VER")
        }
    }

    @Test("A command after the capture ends fails")
    func pastTheEnd() async throws {
        let replay = ReplayTransport(Capture(header: .init(endpoint: "usb://X"), events: [.init(.tx("MDL"))]))
        try await replay.open()
        try await replay.send("MDL")
        await #expect(throws: TransportError.replayMismatch(expected: nil, actual: "MDL")) {
            try await replay.send("MDL")
        }
    }

    @Test("Commands containing a line break are refused", arguments: ["MDL\r", "MDL\nVER", "A\r\nB"])
    func lineBreak(command: String) async throws {
        let replay = ReplayTransport(Capture(header: .init(endpoint: "usb://X")))
        try await replay.open()
        await #expect(throws: TransportError.lineBreakInCommand) { try await replay.send(command) }
    }

    @Test("Sending before open fails")
    func notOpen() async throws {
        let replay = ReplayTransport(Capture(header: .init(endpoint: "usb://X")))
        await #expect(throws: TransportError.notOpen) { try await replay.send("MDL") }
    }

    @Test("Recording a replayed session reproduces its events, with redaction only in the file")
    func recording() async throws {
        let source = try Capture(jsonLines: Fixtures.text(Self.identify))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("macsds-recording-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }

        let recorder = try RecordingTransport(ReplayTransport(source), recordingTo: url, redactions: ["SDS100"])
        var events = recorder.events.makeAsyncIterator()
        try await recorder.open()
        #expect(await events.next() == .connected)
        try await recorder.send("MDL")
        #expect(await events.next() == .line("MDL,SDS100"))  // live data is not redacted
        try await recorder.send("VER")
        #expect(await events.next() == .line("VER,Version 1.10.00"))
        #expect(await events.next() == .disconnected(reason: "capture recorded a disconnect"))
        await recorder.close()

        let recorded = try Capture(contentsOf: url)
        #expect(recorded.header.endpoint == "replay:usb://<redacted:1>")
        #expect(recorded.header.createdAt != nil)
        #expect(recorded.events.map(\.kind) == [
            .connection(true), .tx("MDL"), .rx("MDL,<redacted:1>"), .tx("VER"), .rx("VER,Version 1.10.00"),
            .connection(false),
        ])
        #expect(recorded.events.allSatisfy { $0.delayMS >= 0 })
    }
}
