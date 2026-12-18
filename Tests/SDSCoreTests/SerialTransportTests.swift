import Foundation
import Testing
@testable import SDSCore

@Suite("Serial transport over a pseudo-terminal", .serialized, .timeLimit(.minutes(1)))
struct SerialTransportTests {
    static let identify = "captures/sds100-fw1.10.00-usb-identify.jsonl"

    @Test("The test SDS100 identify session works over a real tty")
    func identifySession() async throws {
        let scanner = try FakeSerialScanner()
        scanner.play(try Capture(jsonLines: Fixtures.text(Self.identify)))
        let transport = SerialTransport(path: scanner.slavePath)
        var events = transport.events.makeAsyncIterator()

        try await transport.open()
        #expect(await events.next() == .connected)
        try await transport.send("MDL")
        #expect(await events.next() == .line("MDL,SDS100"))
        try await transport.send("VER")
        #expect(await events.next() == .line("VER,Version 1.10.00"))
        await transport.close()
        #expect(await events.next() == .disconnected(reason: nil))
        #expect(await events.next() == nil)
        #expect(scanner.received == ["MDL", "VER"])
        #expect(scanner.mismatches.isEmpty)
        scanner.stop()
    }

    @Test("A reply that arrives in pieces is delivered as one line")
    func chunkedReply() async throws {
        let scanner = try FakeSerialScanner()
        scanner.play(try Capture(jsonLines: Fixtures.text(Self.identify)), chunked: true)
        let transport = SerialTransport(path: scanner.slavePath)
        var events = transport.events.makeAsyncIterator()
        try await transport.open()
        #expect(await events.next() == .connected)
        try await transport.send("MDL")
        #expect(await events.next() == .line("MDL,SDS100"))
        await transport.close()
        scanner.stop()
    }

    @Test("Unplugging ends the stream with a reason")
    func unplug() async throws {
        let scanner = try FakeSerialScanner()
        let transport = SerialTransport(path: scanner.slavePath)
        var events = transport.events.makeAsyncIterator()
        try await transport.open()
        #expect(await events.next() == .connected)
        scanner.unplug()
        guard case let .disconnected(reason) = await events.next() else {
            Issue.record("expected .disconnected")
            return
        }
        #expect(reason != nil)
        #expect(await events.next() == nil)
        await #expect(throws: TransportError.notOpen) { try await transport.send("MDL") }
    }

    @Test("A second open of the same port is refused while the first holds it")
    func exclusive() async throws {
        let scanner = try FakeSerialScanner()
        let first = SerialTransport(path: scanner.slavePath)
        try await first.open()
        let second = SerialTransport(path: scanner.slavePath)
        await #expect(throws: TransportError.self) { try await second.open() }
        await first.close()
        scanner.stop()
    }

    @Test("Opening a path that does not exist fails cleanly")
    func missingPort() async {
        let transport = SerialTransport(path: "/dev/cu.does-not-exist")
        await #expect(throws: TransportError.self) { try await transport.open() }
    }

    @Test("Port discovery lists callout devices")
    func discovery() {
        let ports = SerialTransport.allPorts()
        #expect(ports.allSatisfy { $0.path.hasPrefix("/dev/cu.") })
        #expect(ports.map(\.path) == ports.map(\.path).sorted())
    }
}
