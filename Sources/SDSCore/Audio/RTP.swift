import Darwin
import Dispatch
import Foundation

/// One RTP packet (RFC 3550). Only what MacSDS needs is kept.
public struct RTPPacket: Sendable, Equatable {
    public var payloadType: UInt8
    public var marker: Bool
    public var sequence: UInt16
    public var timestamp: UInt32
    public var ssrc: UInt32
    public var payload: [UInt8]

    /// Parses a datagram; nil when it is not RTP version 2 or is cut short.
    public init?(_ bytes: [UInt8]) {
        guard bytes.count >= 12, bytes[0] >> 6 == 2 else { return nil }
        let csrcCount = Int(bytes[0] & 0x0F)
        let hasExtension = bytes[0] & 0x10 != 0
        let hasPadding = bytes[0] & 0x20 != 0
        marker = bytes[1] & 0x80 != 0
        payloadType = bytes[1] & 0x7F
        sequence = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        timestamp = bytes[4..<8].reduce(0) { $0 << 8 | UInt32($1) }
        ssrc = bytes[8..<12].reduce(0) { $0 << 8 | UInt32($1) }
        var start = 12 + 4 * csrcCount
        if hasExtension {
            guard bytes.count >= start + 4 else { return nil }
            let words = Int(bytes[start + 2]) << 8 | Int(bytes[start + 3])
            start += 4 + 4 * words
        }
        var end = bytes.count
        if hasPadding, let count = bytes.last { end -= Int(count) }
        guard start <= end else { return nil }
        payload = Array(bytes[start..<end])
    }
}

/// Receives RTP on one local UDP port (the SDS200 sends to a single `client_port`).
///
/// A BSD socket bound to all interfaces on a port the system picks, read by a dispatch source on a
/// private queue. Packets from any address other than `source` (when given) are ignored, as is
/// anything that is not RTP. `onPacket` is called on the receiver's queue.
public final class RTPReceiver: @unchecked Sendable {
    // @unchecked: mutable state is touched only on `queue` (and `open`, before the source starts).
    public struct Counters: Sendable, Equatable {
        public var packets = 0
        public var notRTP = 0
        public var wrongSource = 0
        public var lastPacket: Date?
    }

    public let source: String?
    private let queue = DispatchQueue(label: "MacSDS.RTPReceiver", qos: .userInteractive)
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var counters = Counters()
    private let onPacket: @Sendable (RTPPacket) -> Void

    /// `source` as a network-order IPv4 address, when it is one.
    private let sourceAddress: in_addr_t?

    public init(source: String? = nil, onPacket: @escaping @Sendable (RTPPacket) -> Void) {
        self.source = source
        var parsed = in_addr()
        sourceAddress = source.flatMap { inet_pton(AF_INET, $0, &parsed) == 1 ? parsed.s_addr : nil }
        self.onPacket = onPacket
    }

    deinit { if readSource == nil, fd >= 0 { Darwin.close(fd) } }

    public var statistics: Counters { queue.sync { counters } }

    /// Opens the socket and returns the local port to put in SETUP's `client_port`.
    public func open() throws -> UInt16 {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { throw RTSPError.connectFailed("socket: \(String(cString: strerror(errno)))") }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = INADDR_ANY
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(socket, $0, size) }
        }
        guard bound == 0,
              withUnsafeMutablePointer(to: &address, {
                  $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &size) }
              }) == 0
        else {
            let why = String(cString: strerror(errno))
            Darwin.close(socket)
            throw RTSPError.connectFailed("bind: \(why)")
        }
        var bufferSize: Int32 = 256 * 1024
        setsockopt(socket, SOL_SOCKET, SO_RCVBUF, &bufferSize, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(socket, F_SETFL, fcntl(socket, F_GETFL) | O_NONBLOCK)
        fd = socket
        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { Darwin.close(socket) }
        readSource = source
        source.resume()
        return UInt16(bigEndian: address.sin_port)
    }

    public func close() {
        queue.sync {
            readSource?.cancel()
            readSource = nil
            fd = -1
        }
    }

    private func readAvailable() {
        var buffer = [UInt8](repeating: 0, count: 2048)
        while fd >= 0 {
            var from = sockaddr_in()
            var fromSize = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = buffer.withUnsafeMutableBytes { raw in
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, raw.baseAddress, raw.count, 0, $0, &fromSize)
                    }
                }
            }
            guard count > 0 else { return }
            if let sourceAddress {
                guard from.sin_addr.s_addr == sourceAddress else {
                    counters.wrongSource += 1
                    continue
                }
            }
            guard let packet = RTPPacket(Array(buffer[0..<count])) else {
                counters.notRTP += 1
                continue
            }
            counters.packets += 1
            counters.lastPacket = Date()
            onPacket(packet)
        }
    }
}
