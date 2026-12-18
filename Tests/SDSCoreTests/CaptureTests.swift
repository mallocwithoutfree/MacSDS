import Foundation
import Testing
@testable import SDSCore

@Suite("Capture file format")
struct CaptureTests {
    @Test("Reading then writing a fixture reproduces it byte for byte", arguments: Fixtures.captures)
    func roundTrip(path: String) throws {
        let original = try Fixtures.text(path)
        let capture = try Capture(jsonLines: original)
        #expect(capture.jsonLines() == original)
    }

    @Test("The test SDS100 identify capture decodes to the expected events")
    func decodesSDS100Identify() throws {
        let capture = try Capture(jsonLines: Fixtures.text("captures/sds100-fw1.10.00-usb-identify.jsonl"))
        #expect(capture.header.endpoint == "usb://SDS100")
        #expect(capture.header.createdAt != nil)
        #expect(capture.events.map(\.kind) == [
            .connection(true), .tx("MDL"), .rx("MDL,SDS100"), .tx("VER"), .rx("VER,Version 1.10.00"),
            .connection(false),
        ])
        #expect(capture.events[2].delayMS < 100)  // the scanner answered in about a millisecond
    }

    // Expected strings are Python's output: json.dumps({...}, sort_keys=True).
    @Test("Strings are escaped exactly as Python's json.dumps does", arguments: [
        ("plain", #""plain""#),
        ("quote\"back\\slash", #""quote\"back\\slash""#),
        ("tab\tnl\ncr\r", #""tab\tnl\ncr\r""#),
        ("ctl\u{01}\u{1F}\u{7F}", #""ctl\u0001\u001f\u007f""#),
        ("bs\u{08}ff\u{0C}", #""bs\bff\f""#),
        ("é ü", #""\u00e9 \u00fc""#),
        ("emoji 😀", #""emoji \ud83d\ude00""#),
        ("slash/ok", #""slash/ok""#),
        ("<XML>,&amp;", #""<XML>,&amp;""#),
    ])
    func escaping(input: String, expected: String) {
        #expect(Capture.quote(input) == expected)
    }

    @Test("A full event line matches Python's output")
    func eventLine() {
        let line = Capture.jsonLine(for: .init(.rx("quote\"x", datagram: nil), delayMS: 6.0004))
        #expect(line == #"{"data": "quote\"x", "delay_ms": 6.0, "direction": "rx"}"#)
    }

    @Test("Delays are rounded to 3 decimals like Python's round(x, 3)", arguments: [
        (0.0, 0.0), (6.0, 6.0), (106.123456, 106.123), (0.0005, 0.001), (1234567.891, 1234567.891),
        (0.00001, 0.0),
    ])
    func rounding(input: Double, expected: Double) {
        #expect(Capture.roundedDelay(input) == expected)
    }

    @Test("The MacSDS datagram extension survives a round trip")
    func datagramExtension() throws {
        let capture = Capture(
            header: .init(endpoint: "udp://192.0.2.1:50536", createdAt: "2026-12-15T00:00:00+00:00"),
            events: [.init(.tx("GSI")), .init(.rx("GSI,<XML>,", datagram: 1), delayMS: 12.5)])
        let text = capture.jsonLines()
        #expect(text.contains(#"{"data": "GSI,<XML>,", "datagram": 1, "delay_ms": 12.5, "direction": "rx"}"#))
        #expect(text.hasPrefix(#"{"created_at": "2026-12-15T00:00:00+00:00", "endpoint": "udp://192.0.2.1:50536", "#))
        #expect(try Capture(jsonLines: text) == capture)
    }

    @Test("Invalid captures are rejected with a specific error", arguments: [
        ("", CaptureFormatError.empty),
        ("[1]", .notAnObject(line: 1)),
        (#"{"endpoint": "x", "schema": "other", "version": 1}"#, .unsupportedSchema("other")),
        (#"{"endpoint": "x", "schema": "sds200.capture"}"#, .unsupportedVersion("nil")),
        (#"{"schema": "sds200.capture", "version": 1}"#, .missingEndpoint),
    ])
    func rejectsBadHeaders(text: String, expected: CaptureFormatError) {
        #expect(throws: expected) { try Capture(jsonLines: text) }
    }

    @Test("Invalid events are rejected", arguments: [
        #"{"direction": "tx", "delay_ms": 0.0}"#,
        #"{"direction": "rx", "data": "x", "connected": true}"#,
        #"{"direction": "connection", "data": "x", "connected": true}"#,
        #"{"direction": "connection", "connected": 1}"#,
        #"{"direction": "tx", "data": "x", "delay_ms": -1}"#,
        #"{"direction": "rx", "data": "x", "datagram": 1.5}"#,
        #"{"direction": "sideways", "data": "x"}"#,
        #"not json"#,
    ])
    func rejectsBadEvents(line: String) {
        let text = #"{"endpoint": "usb://X", "schema": "sds200.capture", "version": 1}"# + "\n" + line
        #expect(throws: CaptureFormatError.self) { try Capture(jsonLines: text) }
    }
}
