import Darwin
import Foundation
@testable import SDSCore

/// A fake scanner on the master side of a pseudo-terminal. `SerialTransport` opens the slave side by
/// path, so the real open/termios/read/write code runs. The fake follows a capture: it waits for
/// each `tx` line and answers with the `rx` lines that follow it.
final class FakeSerialScanner: @unchecked Sendable {
    let slavePath: String
    private let master: Int32
    private let slave: Int32
    private let lock = NSLock()
    private var _received: [String] = []
    private var _mismatches: [String] = []
    private var thread: Thread?
    private var stopped = false

    init() throws {
        var master: Int32 = -1, slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { throw POSIXError(.ENXIO) }
        self.master = master
        self.slave = slave  // held open so the pty survives until the transport opens it
        slavePath = String(cString: ttyname(slave))
    }

    deinit { stop() }

    var received: [String] { lock.withLock { _received } }
    var mismatches: [String] { lock.withLock { _mismatches } }

    /// Writes raw bytes to the transport, e.g. a reply in pieces.
    func write(_ text: String) {
        _ = text.utf8CString.withUnsafeBufferPointer { Darwin.write(master, $0.baseAddress, $0.count - 1) }
    }

    /// Plays `capture` from the scanner's side on a background thread.
    func play(_ capture: Capture, chunked: Bool = false) {
        let script = capture.events
        let thread = Thread { [self] in
            var framer = LineFramer()
            var index = 0
            func answerUntilNextCommand() {
                while index < script.count {
                    switch script[index].kind {
                    case .tx: return
                    case let .rx(text, _):
                        if chunked, text.count > 2 {
                            write(String(text.prefix(2)))
                            usleep(20_000)
                            write(String(text.dropFirst(2)) + "\r")
                        } else {
                            write(text + "\r")
                        }
                    case .connection: break
                    }
                    index += 1
                }
            }
            answerUntilNextCommand()
            var buffer = [UInt8](repeating: 0, count: 256)
            while lock.withLock({ !stopped }) {
                var poller = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
                guard poll(&poller, 1, 50) > 0 else { continue }
                let count = Darwin.read(master, &buffer, buffer.count)
                guard count > 0 else { return }
                for case let .line(line) in framer.append(buffer[0..<count]) {
                    lock.withLock { _received.append(line) }
                    if index < script.count, case let .tx(expected) = script[index].kind, expected == line {
                        index += 1
                        answerUntilNextCommand()
                    } else {
                        lock.withLock { _mismatches.append(line) }
                    }
                }
            }
        }
        self.thread = thread
        thread.start()
    }

    /// Simulates unplugging: closes both ends.
    func unplug() { stop() }

    func stop() {
        let alreadyStopped = lock.withLock { () -> Bool in
            defer { stopped = true }
            return stopped
        }
        guard !alreadyStopped else { return }
        usleep(60_000)  // let the play thread leave poll()
        Darwin.close(master)
        Darwin.close(slave)
    }
}
