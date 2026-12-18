import Foundation
import Testing
@testable import SDSCore

/// Sanity checks over every capture from the test scanners, so a bad fixture fails loudly.
@Suite("The recorded captures")
struct RecordedCaptureTests {
    @Test("Replaying the capture's own commands consumes it to the end", arguments: Fixtures.jims)
    func replaysToTheEnd(path: String) async throws {
        let capture = try Capture(jsonLines: Fixtures.text(path))
        let replay = ReplayTransport(capture)
        let drain = Task { var count = 0; for await _ in replay.events { count += 1 }; return count }
        try await replay.open()
        for case let .tx(command) in capture.events.map(\.kind) { try await replay.send(command) }
        #expect(await replay.isExhausted)
        await replay.close()
        #expect(await drain.value == capture.events.count - capture.events.filter(\.isTX).count)
    }

    @Test("No real radio unit ID is left: only the placeholders UID:1 to UID:3", arguments: Fixtures.jims)
    func unitIDsMasked(path: String) throws {
        let text = try Fixtures.text(path)
        let ids = Set(text.matches(of: /UID:(\d+)/).map { String($0.1) })
        #expect(ids.isSubset(of: ["1", "2", "3"]))
    }

    @Test("UDP captures number every received line with its datagram", arguments: Fixtures.jims.filter { $0.contains("-udp-") })
    func udpLinesHaveDatagrams(path: String) throws {
        let capture = try Capture(jsonLines: Fixtures.text(path))
        for case let .rx(_, datagram) in capture.events.map(\.kind) { #expect(datagram != nil) }
    }

    @Test("GLT over UDP: every datagram is a whole document with its own Footer; EOT only on the last",
          arguments: ["captures/sds200-fw1.10.07-udp-favorites.jsonl", "captures/sds200-fw1.10.07-udp-departments.jsonl"])
    func gltFooters(path: String) throws {
        let capture = try Capture(jsonLines: Fixtures.text(path))
        var lines: [Int: [String]] = [:]
        for case let .rx(line, datagram?) in capture.events.map(\.kind) { lines[datagram, default: []].append(line) }
        #expect(!lines.isEmpty)
        for (number, datagram) in lines {
            let footer = try #require(datagram.dropLast().last?.firstMatch(of: /<Footer No="(\d+)" EOT="([01])"\/>/))
            #expect(datagram.first == "GLT,<XML>,")
            #expect(datagram.dropFirst().first?.hasPrefix("<?xml") == true)
            #expect(datagram.last == "</GLT>")
            #expect(Int(footer.1) == number)
            #expect((footer.2 == "1") == (number == lines.keys.max()))
        }
    }
}

extension Capture.Event {
    var isTX: Bool { if case .tx = kind { true } else { false } }
}
