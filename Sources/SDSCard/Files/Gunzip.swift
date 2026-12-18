import Foundation
import zlib

/// Unpacks a gzip file (RFC 1952) a piece at a time, with the system zlib. zlib checks every
/// member's CRC-32 and length, so a damaged or cut-off download is refused, never half-read.
/// Several members in a row (concatenated gzip files) are read as one stream; anything else after
/// the last member is refused.
enum Gunzip {
    static func read(_ url: URL, pieceSize: Int = 1 << 20, _ body: (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
        let data: Data
        do { data = try Data(contentsOf: url, options: .alwaysMapped) } catch { throw GzipError.unreadable(url, error.localizedDescription) }
        try read(data, pieceSize: pieceSize, body)
    }

    static func read(_ data: Data, pieceSize: Int = 1 << 20, _ body: (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
        guard data.count <= Int(UInt32.max) else { throw GzipError.tooLarge }
        var stream = z_stream()
        guard inflateInit2_(&stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw GzipError.zlib("inflateInit2 failed")
        }
        defer { inflateEnd(&stream) }
        var output = [UInt8](repeating: 0, count: pieceSize)

        try data.withUnsafeBytes { raw in
            let input = raw.bindMemory(to: UInt8.self)
            guard let base = input.baseAddress, input.count >= 2, base[0] == 0x1F, base[1] == 0x8B else {
                throw GzipError.notGzip
            }
            var offset = 0
            while offset < input.count {
                guard input.count - offset >= 2, base[offset] == 0x1F, base[offset + 1] == 0x8B else {
                    throw GzipError.trailingData(offset: offset)
                }
                stream.next_in = UnsafeMutablePointer(mutating: base + offset)
                stream.avail_in = UInt32(input.count - offset)
                member: while true {
                    let status = output.withUnsafeMutableBufferPointer { out in
                        stream.next_out = out.baseAddress
                        stream.avail_out = UInt32(out.count)
                        return inflate(&stream, Z_NO_FLUSH)
                    }
                    let produced = pieceSize - Int(stream.avail_out)
                    if produced > 0 {
                        try output.withUnsafeBufferPointer { try body(UnsafeBufferPointer(rebasing: $0[0..<produced])) }
                    }
                    switch status {
                    case Z_OK: continue
                    case Z_STREAM_END: break member
                    case Z_BUF_ERROR where stream.avail_in == 0: throw GzipError.truncated
                    default: throw GzipError.zlib(stream.msg.map { String(cString: $0) } ?? "error \(status)")
                    }
                }
                offset = input.count - Int(stream.avail_in)
                guard inflateReset(&stream) == Z_OK else { throw GzipError.zlib("inflateReset failed") }
            }
        }
    }
}

public enum GzipError: Error, Equatable, CustomStringConvertible {
    case unreadable(URL, String)
    case notGzip
    case truncated
    case trailingData(offset: Int)
    case tooLarge
    /// zlib's own message, e.g. "incorrect data check" for a CRC mismatch.
    case zlib(String)

    public var description: String {
        switch self {
        case let .unreadable(url, why): "Cannot read \(url.path): \(why)"
        case .notGzip: "The file is not gzip-compressed."
        case .truncated: "The gzip file ends too soon (incomplete download?)."
        case let .trailingData(offset): "Unexpected bytes after the compressed data, at byte \(offset)."
        case .tooLarge: "The file is too large."
        case let .zlib(message): "The compressed data is damaged: \(message)."
        }
    }
}
