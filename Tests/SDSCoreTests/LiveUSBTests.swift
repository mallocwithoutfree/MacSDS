import Foundation
import Testing
@testable import SDSCore

/// Runs only with MACSDS_LIVE_USB=<serial port>, with a scanner attached. Read-only commands, plus
/// VOL set to its current value (approved): the app's connect sequence, then pushes counted.
@Suite("Live USB", .enabled(if: ProcessInfo.processInfo.environment["MACSDS_LIVE_USB"] != nil))
struct LiveUSBTests {
    @Test("Status pushes arrive after the app's connect sequence", .timeLimit(.minutes(1)))
    func pushes() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["MACSDS_LIVE_USB"])
        let connection = ScannerConnection(transport: SerialTransport(path: path))
        try await connection.open()
        let counter = Task {
            var kinds: [String] = []
            for await event in connection.unsolicited {
                switch event {
                case let .document(reply): kinds.append("document \(reply.token) \(reply.root) \(reply.lines.count)")
                case let .line(line): kinds.append("line \(line.prefix(40))")
                case let .lateReply(token): kinds.append("late \(token)")
                case let .malformed(why): kinds.append("malformed \(why.prefix(120))")
                case let .disconnected(reason): kinds.append("disconnected \(reason ?? "")")
                }
                print("EVENT", kinds.last!)
            }
            return kinds
        }
        _ = try await connection.model()
        _ = try await connection.status()
        try await connection.startStatusPush(intervalMS: 500)
        try await Task.sleep(for: .seconds(2))
        let volume = try await connection.volume()
        _ = try await connection.squelch()
        try await connection.setVolume(volume)
        try await Task.sleep(for: .seconds(2))
        try await connection.stopStatusPush()
        await connection.close()
        let kinds = await counter.value
        #expect(kinds.contains { $0.hasPrefix("document PSI") })
    }

    /// MACSDS_LIVE_KNOB=1: 40 s of pushes while someone turns the volume knob. Prints one line a
    /// second; after 3 s without a push it sends PSI,500 again and reports whether pushes resume.
    @Test("Pushes while the knob is turned", .enabled(if: ProcessInfo.processInfo.environment["MACSDS_LIVE_KNOB"] != nil),
          .timeLimit(.minutes(6)))
    func knob() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["MACSDS_LIVE_USB"])
        let connection = ScannerConnection(transport: SerialTransport(path: path))
        try await connection.open()
        let clock = ContinuousClock()
        let start = clock.now
        actor Log { var last: ContinuousClock.Instant?; var count = 0; var other: [String] = []
            func push(_ at: ContinuousClock.Instant) { last = at; count += 1 }
            func note(_ s: String) { other.append(s) }
            func take() -> (ContinuousClock.Instant?, Int, [String]) { defer { other = [] }; return (last, count, other) } }
        let log = Log()
        let listener = Task {
            for await event in connection.unsolicited {
                switch event {
                case let .document(reply) where reply.token == "PSI":
                    await log.push(clock.now)
                    if let status = try? ScannerStatus(reply) {
                        await log.note("VOL=\(status.property.volume.map(String.init) ?? "?") mode=\(status.mode ?? "?")")
                    } else {
                        await log.note("unparsed PSI")
                    }
                case let .document(reply): await log.note("document \(reply.token)")
                case let .line(line): await log.note("line \(line.prefix(60))")
                case let .lateReply(token): await log.note("late \(token)")
                case let .malformed(why): await log.note("malformed \(why.prefix(160))")
                case let .disconnected(reason): await log.note("disconnected \(reason ?? "")")
                }
            }
        }
        try await connection.startStatusPush(intervalMS: 500)
        var restarts = 0
        let seconds = Int(ProcessInfo.processInfo.environment["MACSDS_LIVE_SECONDS"] ?? "") ?? 40
        var bytesLine = 0
        for second in 1...seconds {
            try await Task.sleep(for: .seconds(1))
            let (last, count, notes) = await log.take()
            let quiet = last.map { clock.now - $0 } ?? (clock.now - start)
            let latest = notes.last(where: { $0.hasPrefix("VOL") }) ?? ""
            let odd = notes.filter { !$0.hasPrefix("VOL") }
            if second % 10 == 0 || quiet > .seconds(2) || !odd.isEmpty || count != bytesLine + 2 {
                print(String(format: "T%03d", second), "pushes \(count)", latest, odd.isEmpty ? "" : "ODD \(odd)",
                      quiet > .seconds(2) ? "QUIET \(quiet)" : "")
            }
            bytesLine = count
            if let renew = Int(ProcessInfo.processInfo.environment["MACSDS_LIVE_RENEW"] ?? ""), second % renew == 0 {
                try await connection.startStatusPush(intervalMS: 500)
                print("RENEW PSI,500 at T\(second)")
            }
            if quiet > .seconds(3), restarts < 3 {
                restarts += 1
                do {
                    try await connection.startStatusPush(intervalMS: 500)
                    print("RESTART PSI,500 -> OK")
                } catch {
                    print("RESTART PSI,500 -> \(error)")
                }
            }
        }
        try? await connection.stopStatusPush()
        await connection.close()
        listener.cancel()
    }
}
