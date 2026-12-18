import Darwin
import Foundation
@testable import SDSCore

/// A fake SDS200 on a loopback UDP socket. Follows a capture: waits for each `tx` line and answers
/// with the `rx` lines after it, packed into datagrams by their `datagram` numbers (lines without a
/// number go one per datagram). `unterminatedLastLine` drops the CR from the end of each datagram.
final class FakeUDPScanner: @unchecked Sendable {
    let port: UInt16
    private let socket: Int32
    private let lock = NSLock()
    private var stopped = false
    private var _received: [String] = []

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        guard bound == 0 else { Darwin.close(fd); throw POSIXError(.EADDRINUSE) }
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        port = UInt16(bigEndian: address.sin_port)
        socket = fd
    }

    deinit { stop() }

    var received: [String] { lock.withLock { _received } }

    func play(_ capture: Capture, unterminatedLastLine: Bool = false) {
        let script = capture.events
        Thread { [self] in
            var index = 0
            var buffer = [UInt8](repeating: 0, count: 2048)
            while lock.withLock({ !stopped }) {
                var poller = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
                guard poll(&poller, 1, 50) > 0 else { continue }
                var peer = sockaddr_storage()
                var peerLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let count = withUnsafeMutablePointer(to: &peer) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(socket, &buffer, buffer.count, 0, $0, &peerLength)
                    }
                }
                guard count > 0 else { continue }
                var framer = LineFramer()
                for case let .line(line) in framer.append(buffer[0..<count]) {
                    lock.withLock { _received.append(line) }
                    // Connection events (e.g. the capture's opening "connected") are not scanner output.
                    while index < script.count, case .connection = script[index].kind { index += 1 }
                    guard index < script.count, case let .tx(expected) = script[index].kind, expected == line
                    else { continue }
                    index += 1
                    var datagrams: [(Int?, [String])] = []
                    while index < script.count {
                        if case .tx = script[index].kind { break }
                        if case let .rx(text, number) = script[index].kind {
                            if let number, let last = datagrams.last, last.0 == number {
                                datagrams[datagrams.count - 1].1.append(text)
                            } else {
                                datagrams.append((number, [text]))
                            }
                        }
                        index += 1
                    }
                    for (_, lines) in datagrams {
                        var payload = lines.map { $0 + "\r" }.joined()
                        if unterminatedLastLine { payload.removeLast() }
                        let bytes = Array(payload.utf8)
                        _ = withUnsafePointer(to: &peer) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                sendto(socket, bytes, bytes.count, 0, $0, peerLength)
                            }
                        }
                    }
                }
            }
        }.start()
    }

    func stop() {
        let wasStopped = lock.withLock { () -> Bool in defer { stopped = true }; return stopped }
        guard !wasStopped else { return }
        usleep(60_000)
        Darwin.close(socket)
    }
}
