/// One XML reply from the scanner, as lines: the XML declaration, the root's opening tag, the element
/// lines, and the root's closing tag. A reply that came in several UDP parts is put back together
/// (Footer removed, parts in `No` order), so callers never see the parts.
public struct XMLReply: Sendable, Equatable {
    /// The leading token, e.g. `GSI`, `PSI`, `GLT`.
    public var token: String
    /// The root element's name, e.g. `ScannerInfo`, `GLT`.
    public var root: String
    public var lines: [String]
    /// How many UDP parts it came in (1 when there was no Footer).
    public var parts: Int

    public init(token: String, root: String, lines: [String], parts: Int = 1) {
        self.token = token
        self.root = root
        self.lines = lines
        self.parts = parts
    }

    /// The document as one string, for an XML parser.
    public var text: String { lines.joined(separator: "\n") }
}

/// Groups received lines into plain lines and XML documents.
///
/// An XML reply starts with a `CMD,<XML>,` line; every following line belongs to it while it starts
/// with `<` or a space (the scanner indents elements with two spaces). It ends at the root's closing
/// tag (or a self-closing root). Over UDP a document never spans two datagrams (each part of a large
/// reply is its own complete document, seen on the test SDS200), so a new datagram also ends it. A
/// document cut short by any other line, or by a new datagram, is reported as truncated.
struct DocumentFramer {
    struct Document: Equatable {
        var token: String
        var root: String
        var lines: [String]
    }

    enum Output: Equatable {
        case line(String)
        case document(Document)
        case truncated(token: String, lineCount: Int)
    }

    private var token: String?
    private var root: String?
    private var lines: [String] = []
    private var datagram: Int?

    var isInsideDocument: Bool { token != nil }

    mutating func feed(_ line: String, datagram: Int?) -> [Output] {
        var out: [Output] = []
        if let token {
            let continues = (line.first == "<" || line.first == " ") && (datagram == nil || datagram == self.datagram)
            if continues {
                lines.append(line)
                if root == nil, let name = Self.elementName(line), !line.hasPrefix("<?") {
                    root = name
                    if line.hasSuffix("/>") { out.append(finish()) }
                } else if let root, line.trimmingCharacters(in: .whitespaces) == "</\(root)>" {
                    out.append(finish())
                }
                return out
            }
            out.append(.truncated(token: token, lineCount: lines.count))
            reset()
        }
        if let start = Self.documentToken(line) {
            token = start
            self.datagram = datagram
        } else {
            out.append(.line(line))
        }
        return out
    }

    /// Ends the current document as truncated, e.g. when the transport closes.
    mutating func flush() -> Output? {
        guard let token else { return nil }
        defer { reset() }
        return .truncated(token: token, lineCount: lines.count)
    }

    private mutating func finish() -> Output {
        defer { reset() }
        return .document(Document(token: token!, root: root!, lines: lines))
    }

    private mutating func reset() {
        token = nil
        root = nil
        lines = []
        datagram = nil
    }

    /// `GSI,<XML>,` -> `GSI`.
    static func documentToken(_ line: String) -> String? {
        guard line.hasSuffix(",<XML>,") else { return nil }
        let token = line.dropLast(7)
        guard !token.isEmpty, token.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return nil }
        return String(token)
    }

    /// `  <System Name="..." />` -> `System`; nil for a closing tag.
    static func elementName(_ line: String) -> String? {
        let trimmed = line.drop(while: { $0 == " " })
        guard trimmed.first == "<", trimmed.dropFirst().first != "/" else { return nil }
        let name = trimmed.dropFirst().prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "?" })
        return name.isEmpty ? nil : String(name)
    }
}

/// The parts of one UDP reply: each part is a complete document whose root holds a
/// `<Footer No="n" EOT="0|1"/>` before its closing tag (Uniden's network spec; seen on the test SDS200).
struct FragmentSet {
    struct Footer: Equatable {
        var number: Int
        var isLast: Bool
    }

    private var parts: [Int: DocumentFramer.Document] = [:]
    private var last: Int?

    var isEmpty: Bool { parts.isEmpty }
    var received: [Int] { parts.keys.sorted() }

    /// The Footer of a document, or nil when it has none (a GSI or PSI document never does).
    static func footer(of document: DocumentFramer.Document) -> Footer? {
        guard let line = document.lines.last(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("<Footer ") }),
              let number = attribute("No", in: line).flatMap(Int.init), number >= 1,
              let eot = attribute("EOT", in: line)
        else { return nil }
        return Footer(number: number, isLast: eot == "1")
    }

    /// Adds one part. Duplicates are ignored.
    mutating func add(_ document: DocumentFramer.Document, footer: Footer) {
        if parts[footer.number] == nil { parts[footer.number] = document }
        if footer.isLast { last = footer.number }
    }

    /// True once the last part has arrived but an earlier one has not.
    var hasGap: Bool {
        guard let last else { return false }
        return parts.count < last
    }

    /// The whole reply, once every part from 1 to the last has arrived.
    func assembled(token: String) -> XMLReply? {
        guard let last, parts.count == last, (1...last).allSatisfy({ parts[$0] != nil }) else { return nil }
        let first = parts[1]!
        var lines = Array(first.lines.prefix(while: { !Self.isRootOpen($0, root: first.root) }))
        lines.append(first.lines.first(where: { Self.isRootOpen($0, root: first.root) }) ?? "<\(first.root)>")
        for number in 1...last {
            let part = parts[number]!
            guard let open = part.lines.firstIndex(where: { Self.isRootOpen($0, root: part.root) }) else { continue }
            let body = part.lines[(open + 1)...].prefix(while: {
                let trimmed = $0.trimmingCharacters(in: .whitespaces)
                return !trimmed.hasPrefix("<Footer ") && trimmed != "</\(part.root)>"
            })
            lines.append(contentsOf: body)
        }
        lines.append("</\(first.root)>")
        return XMLReply(token: token, root: first.root, lines: lines, parts: last)
    }

    private static func isRootOpen(_ line: String, root: String) -> Bool {
        DocumentFramer.elementName(line) == root && !line.hasPrefix("<?")
    }

    static func attribute(_ name: String, in line: String) -> String? {
        guard let range = line.range(of: " \(name)=\"") else { return nil }
        let rest = line[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }
}
