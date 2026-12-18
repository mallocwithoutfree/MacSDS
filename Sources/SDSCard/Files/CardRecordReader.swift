import Foundation

/// Turns the bytes of a Uniden text file into records, a piece at a time, so a file never has to
/// be in memory whole (the master database is 55 MB unpacked). Feed it pieces in order, then call
/// `finish()`. The rules are `CardTextFile`'s (which uses this reader): CRLF after every line, the
/// last included; no empty line; printable ASCII and TAB only. The first fault found, in byte
/// order, is the error thrown, so the same bad file gives the same error however it is cut.
public struct CardRecordReader {
    private var pending: [UInt8] = []
    private var sawBytes = false
    /// The number of the next line to complete (1 before any).
    public private(set) var line = 1

    public init() {}

    public mutating func feed(_ chunk: UnsafeBufferPointer<UInt8>, _ emit: (CardTextFile.Record) throws -> Void) throws {
        guard let base = chunk.baseAddress, chunk.count > 0 else { return }
        sawBytes = true
        var start = 0
        let count = chunk.count
        while start < count, let found = memchr(base + start, 0x0A, count - start) {
            let end = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            let record: CardTextFile.Record
            if pending.isEmpty {
                record = try Self.parseLine(UnsafeBufferPointer(start: base + start, count: end - start), line: line)
            } else {
                pending.append(contentsOf: UnsafeBufferPointer(start: base + start, count: end - start))
                record = try pending.withUnsafeBufferPointer { try Self.parseLine($0, line: line) }
                pending.removeAll(keepingCapacity: true)
            }
            line += 1
            try emit(record)
            start = end + 1
        }
        if start < count {
            pending.append(contentsOf: UnsafeBufferPointer(start: base + start, count: count - start))
        }
    }

    /// Call after the last piece: refuses an empty file and a last line without CRLF.
    public func finish() throws {
        if !sawBytes { throw CardFileError.empty }
        guard pending.isEmpty else {
            try pending.withUnsafeBufferPointer { bytes in
                for byte in bytes { try Self.check(byte, line: line) }
            }
            throw CardFileError.noFinalLineBreak
        }
    }

    /// One line without its LF: fields up to the CR that must end it.
    static func parseLine(_ bytes: UnsafeBufferPointer<UInt8>, line: Int) throws -> CardTextFile.Record {
        let count = bytes.count
        guard count > 0, bytes[count - 1] == 0x0D else {
            for byte in bytes { try check(byte, line: line) }
            throw CardFileError.bareLF(line: line)
        }
        if count == 1 { throw CardFileError.emptyLine(line: line) }
        var fields: [String] = []
        var fieldStart = 0
        var index = 0
        let end = count - 1
        while index < end {
            let byte = bytes[index]
            if byte == 0x09 {
                fields.append(string(bytes, fieldStart, index))
                fieldStart = index + 1
            } else if byte < 0x20 || byte > 0x7E {
                throw byte == 0x0D ? CardFileError.bareCR(line: line) : CardFileError.notASCII(line: line, byte: byte)
            }
            index += 1
        }
        fields.append(string(bytes, fieldStart, end))
        return CardTextFile.Record(fields)
    }

    /// A byte inside a line that has no proper end: report it if it is itself a fault.
    private static func check(_ byte: UInt8, line: Int) throws {
        switch byte {
        case 0x09, 0x20...0x7E: return
        case 0x0D: throw CardFileError.bareCR(line: line)
        default: throw CardFileError.notASCII(line: line, byte: byte)
        }
    }

    private static func string(_ bytes: UnsafeBufferPointer<UInt8>, _ from: Int, _ to: Int) -> String {
        String(decoding: UnsafeBufferPointer(rebasing: bytes[from..<to]), as: UTF8.self)
    }
}
