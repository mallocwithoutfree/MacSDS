/// One reply from an FTP server (RFC 959 section 4.2): a three-digit code and one or more lines.
public struct FTPReply: Sendable, Equatable {
    public let code: Int
    /// Every line as received, without CRLF. A multi-line reply has `"ddd-..."` first, `"ddd ..."` last.
    public let lines: [String]

    /// The last line's text after the code, e.g. `"90464"` for `213 90464`.
    public var text: String { String(lines.last!.dropFirst(4)) }

    /// 1yz: preliminary; the command's final reply comes later.
    public var isPreliminary: Bool { (100..<200).contains(code) }
    /// 2yz: the command succeeded.
    public var isSuccess: Bool { (200..<300).contains(code) }
}

/// Groups control-connection lines into replies.
///
/// A line `ddd-text` opens a multi-line reply that ends at the first line starting `ddd ` with the
/// same code; lines between are taken as they are, whatever they start with (RFC 959).
struct FTPReplyParser {
    private var pending: [String] = []
    private var pendingCode: Int?

    /// True when no multi-line reply is half read.
    var isIdle: Bool { pendingCode == nil }

    /// Takes one line; returns a reply once it is complete.
    mutating func feed(_ line: String) throws -> FTPReply? {
        if let code = pendingCode {
            pending.append(line)
            guard Self.code(of: line, separator: " ") == code else { return nil }
            defer { pending = []; pendingCode = nil }
            return FTPReply(code: code, lines: pending)
        }
        if let code = Self.code(of: line, separator: " ") {
            return FTPReply(code: code, lines: [line])
        }
        if let code = Self.code(of: line, separator: "-") {
            pendingCode = code
            pending = [line]
            return nil
        }
        throw FTPError.malformedReply(line)
    }

    /// The code of a line shaped `ddd<separator>...` (or exactly `ddd` for a space separator).
    private static func code(of line: String, separator: Character) -> Int? {
        let characters = Array(line.prefix(4))
        guard characters.count >= 3, characters[0...2].allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        if characters.count == 3 {
            guard separator == " " else { return nil }
        } else {
            guard characters[3] == separator else { return nil }
        }
        return Int(String(characters[0...2]))
    }
}
