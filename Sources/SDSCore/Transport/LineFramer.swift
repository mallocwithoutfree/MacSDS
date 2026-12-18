/// Splits a byte stream from the scanner into lines.
///
/// The scanner ends every line with CR (`\r`) and no LF (verified on the test SDS100, 2026-12-15).
/// A line feed is not a terminator: it is dropped and counted, so captures reveal it if a model or
/// firmware ever sends one. Lines longer than `maximumLineLength` bytes are discarded up to the next
/// CR and reported, so a missing terminator cannot grow memory without bound.
public struct LineFramer: Sendable {
    public enum Output: Sendable, Equatable {
        /// One line, without its CR. Invalid UTF-8 is replaced with U+FFFD.
        case line(String)
        /// A line exceeded the limit; this many bytes were dropped, including the terminating CR.
        case overflow(discardedBytes: Int)
    }

    public let maximumLineLength: Int
    public private(set) var strayLineFeeds = 0

    private var buffer: [UInt8] = []
    private var discarding = 0  // > 0 while skipping an over-long line

    public init(maximumLineLength: Int = 1 << 20) {
        precondition(maximumLineLength > 0)
        self.maximumLineLength = maximumLineLength
    }

    /// Feeds received bytes; returns every line they complete, in order.
    public mutating func append(_ bytes: some Sequence<UInt8>) -> [Output] {
        var out: [Output] = []
        for byte in bytes {
            switch byte {
            case 0x0D:
                if discarding > 0 {
                    out.append(.overflow(discardedBytes: discarding + 1))
                    discarding = 0
                } else {
                    out.append(.line(String(decoding: buffer, as: UTF8.self)))
                }
                buffer.removeAll(keepingCapacity: true)
            case 0x0A:
                strayLineFeeds += 1
            default:
                if discarding > 0 {
                    discarding += 1
                } else if buffer.count == maximumLineLength {
                    discarding = buffer.count + 1
                    buffer.removeAll(keepingCapacity: false)
                } else {
                    buffer.append(byte)
                }
            }
        }
        return out
    }

    /// Bytes received since the last CR (a partial line), for diagnostics when a transport closes.
    public var pendingByteCount: Int { discarding > 0 ? discarding : buffer.count }
}
