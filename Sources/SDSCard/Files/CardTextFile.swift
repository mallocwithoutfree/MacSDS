import Foundation

/// One of Uniden's text files on the scanner card: `scanner.inf`, `profile.cfg`, `hpdb.cfg`,
/// `s_NNNNNN.hpd`, `f_list.cfg`, `f_NNNNNN.hpd`, and the master database once unpacked.
///
/// Format (Uniden File Specification V1.08, "Basic Rule", and the two test cards): ASCII, one record
/// per line, fields separated by TAB, the first field naming the record type. Every file starts
/// with `TargetModel` and `FormatVersion` records. On both test cards every line, the last one
/// included, ends in CRLF, there are no empty lines, and many lines end in an empty field (a
/// trailing TAB). Fields are kept exactly as read, so writing a file back gives the same bytes.
///
/// The reader is strict: it refuses anything it could not write back identically (a bare CR or
/// LF, a missing final CRLF, an empty line, a byte outside printable ASCII and TAB). A file that
/// fails here is one we do not understand, and must not be rewritten.
public struct CardTextFile: Sendable, Equatable {
    public var records: [Record]

    public init(records: [Record]) {
        self.records = records
    }

    public struct Record: Sendable, Equatable {
        /// All fields, the record type first. Never empty.
        public var fields: [String]

        public init(_ fields: [String]) {
            precondition(!fields.isEmpty, "a record has at least its type")
            self.fields = fields
        }

        public var type: String { fields[0] }

        /// The field after the type at `index` (0 = the first parameter), or nil past the end.
        public subscript(parameter index: Int) -> String? {
            index + 1 < fields.count ? fields[index + 1] : nil
        }
    }

    // MARK: Reading

    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    public init(data: Data) throws {
        var reader = CardRecordReader()
        var records: [Record] = []
        try data.withUnsafeBytes { raw in
            try reader.feed(raw.bindMemory(to: UInt8.self)) { records.append($0) }
        }
        try reader.finish()
        self.records = records
    }

    // MARK: Writing

    /// The file's bytes: fields joined by TAB, each record ended by CRLF.
    public func data() throws -> Data {
        var out = [UInt8]()
        out.reserveCapacity(records.count * 64)
        for (number, record) in records.enumerated() {
            let line = number + 1
            if record.fields == [""] { throw CardFileError.emptyLine(line: line) }
            for (position, field) in record.fields.enumerated() {
                if position > 0 { out.append(0x09) }
                for byte in field.utf8 {
                    guard (0x20...0x7E).contains(byte) else { throw CardFileError.notASCII(line: line, byte: byte) }
                    out.append(byte)
                }
            }
            out.append(0x0D)
            out.append(0x0A)
        }
        return Data(out)
    }

    // MARK: Lookup

    /// The records of one type, in file order.
    public func records(ofType type: String) -> [Record] {
        records.filter { $0.type == type }
    }

    /// The first record of one type.
    public func first(_ type: String) -> Record? {
        records.first { $0.type == type }
    }

    /// `TargetModel` (BCDx36HP on SDS cards).
    public var targetModel: String? { first("TargetModel")?[parameter: 0] }
    /// `FormatVersion` (1.00 on the test cards).
    public var formatVersion: String? { first("FormatVersion")?[parameter: 0] }
}

public enum CardFileError: Error, Equatable, CustomStringConvertible {
    case empty
    case bareCR(line: Int)
    case bareLF(line: Int)
    case emptyLine(line: Int)
    case notASCII(line: Int, byte: UInt8)
    case noFinalLineBreak

    public var description: String {
        switch self {
        case .empty: "The file is empty."
        case let .bareCR(line): "Line \(line) has a CR without LF."
        case let .bareLF(line): "Line \(line) has an LF without CR."
        case let .emptyLine(line): "Line \(line) is empty."
        case let .notASCII(line, byte): "Line \(line) has byte 0x\(String(byte, radix: 16)), not printable ASCII or TAB."
        case .noFinalLineBreak: "The last line does not end with CRLF."
        }
    }
}
