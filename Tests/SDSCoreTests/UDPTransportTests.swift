import Foundation
import Testing
import Network
@testable import SDSCore

@Suite("UDP transport over loopback", .serialized, .timeLimit(.minutes(1)))
struct UDPTransportTests {
    @Test("sdsctl's SDS200 network probe: MDL over UDP")
    func sdsctlProbe() async throws {
        let scanner = try FakeUDPScanner()
        scanner.play(try Capture(jsonLines: Fixtures.text("third_party/sdsctl/sds200-network-recovery-probe.jsonl")))
        let transport = UDPTransport(host: "127.0.0.1", port: scanner.port)
        var events = transport.events.makeAsyncIterator()
        try await transport.open()
        #expect(await events.next() == .connected)
        try await transport.send("MDL")
        #expect(await events.next() == .line("MDL,SDS200", datagram: 1))
        await transport.close()
        #expect(await events.next() == .disconnected(reason: nil))
        #expect(await events.next() == nil)
        #expect(scanner.received == ["MDL"])
        scanner.stop()
    }

    /// Synthetic (hand-written) to exercise datagram splitting; real SDS200 captures replace it later.
    static let synthetic = Capture(header: .init(endpoint: "udp://synthetic"), events: [
        .init(.tx("GSI")),
        .init(.rx("GSI,<XML>,", datagram: 1)),
        .init(.rx("<ScannerInfo>", datagram: 1)),
        .init(.rx("<Footer No=\"1\" EOT=\"0\"/>", datagram: 1)),
        .init(.rx("</ScannerInfo>", datagram: 2)),
        .init(.rx("<Footer No=\"2\" EOT=\"1\"/>", datagram: 2)),
    ])

    @Test("Several lines in one datagram share its number; the next datagram counts on",
          arguments: [false, true])
    func datagramNumbers(unterminated: Bool) async throws {
        let scanner = try FakeUDPScanner()
        scanner.play(Self.synthetic, unterminatedLastLine: unterminated)
        let transport = UDPTransport(host: "127.0.0.1", port: scanner.port)
        var events = transport.events.makeAsyncIterator()
        try await transport.open()
        #expect(await events.next() == .connected)
        try await transport.send("GSI")
        var lines: [TransportEvent] = []
        for _ in 0..<5 { if let event = await events.next() { lines.append(event) } }
        #expect(lines == [
            .line("GSI,<XML>,", datagram: 1), .line("<ScannerInfo>", datagram: 1),
            .line("<Footer No=\"1\" EOT=\"0\"/>", datagram: 1),
            .line("</ScannerInfo>", datagram: 2), .line("<Footer No=\"2\" EOT=\"1\"/>", datagram: 2),
        ])
        await transport.close()
        scanner.stop()
    }

    @Test("Sending before open fails")
    func notOpen() async {
        let transport = UDPTransport(host: "127.0.0.1", port: 9)
        await #expect(throws: TransportError.notOpen) { try await transport.send("MDL") }
    }
}

@Suite("Network open errors")
struct NetworkOpenErrorTests {
    @Test("No link or no route: a plain message naming the scanner", arguments: [POSIXErrorCode.ENETDOWN, .ENETUNREACH, .EHOSTUNREACH])
    func noPath(code: POSIXErrorCode) {
        let error = UDPTransport.openError(.posix(code), path: nil, host: "192.168.3.1")
        #expect(error == .noNetworkPath(host: "192.168.3.1"))
        #expect(error.description.contains("no network path to 192.168.3.1"))
        #expect(error.description.contains("scanner is on"))
    }

    @Test("Anything else keeps the system's own words")
    func other() {
        #expect(UDPTransport.openError(.posix(.ECONNREFUSED), path: nil, host: "h") == .openFailed("\(NWError.posix(.ECONNREFUSED))"))
    }
}
