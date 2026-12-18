import Foundation

/// A recorded scanner session: what was sent, what came back, and when.
///
/// The file format is JSON Lines and is compatible with sdsctl's captures (schema `sds200.capture`,
/// version 1), so captures made with either tool can be replayed by both. Line 1 is a header object;
/// every later line is one event. MacSDS adds one optional key, `datagram`, on received lines from
/// UDP, so replays keep the scanner's packet boundaries. sdsctl ignores unknown keys when reading.
public struct Capture: Sendable, Equatable {
    public static let schema = "sds200.capture"
    public static let version = 1

    public var header: Header
    public var events: [Event]

    public init(header: Header, events: [Event] = []) {
        self.header = header
        self.events = events
    }

    public struct Header: Sendable, Equatable {
        /// Where the session was recorded, e.g. `usb://SDS100` or `udp://192.0.2.25:50536`.
        public var endpoint: String
        /// ISO 8601 time the capture started. sdsctl writes it; older captures omit it.
        public var createdAt: String?

        public init(endpoint: String, createdAt: String? = nil) {
            self.endpoint = endpoint
            self.createdAt = createdAt
        }
    }

    public struct Event: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// A command line sent to the scanner, without its CR.
            case tx(String)
            /// A line received from the scanner, without its CR. `datagram` numbers the UDP packet it
            /// arrived in (MacSDS extension); nil for USB and for sdsctl captures.
            case rx(String, datagram: Int? = nil)
            /// The transport opened (true) or closed (false).
            case connection(Bool)
        }

        public var kind: Kind
        /// Milliseconds since the previous event. Written rounded to 3 decimal places, as sdsctl does.
        public var delayMS: Double

        public init(_ kind: Kind, delayMS: Double = 0) {
            self.kind = kind
            self.delayMS = delayMS
        }
    }
}

public enum CaptureFormatError: Error, Equatable, CustomStringConvertible {
    case empty
    case notAnObject(line: Int)
    case unsupportedSchema(String?)
    case unsupportedVersion(String)
    case missingEndpoint
    case invalidEvent(line: Int, reason: String)

    public var description: String {
        switch self {
        case .empty: "Capture is empty."
        case let .notAnObject(line): "Capture line \(line) is not a JSON object."
        case let .unsupportedSchema(schema): "Unsupported capture schema \(schema ?? "(none)")."
        case let .unsupportedVersion(version): "Unsupported capture version \(version)."
        case .missingEndpoint: "Capture header has no endpoint."
        case let .invalidEvent(line, reason): "Capture line \(line): \(reason)"
        }
    }
}

// MARK: - Reading

extension Capture {
    /// Parses a capture from its JSON Lines text. Blank lines are ignored. Unknown keys are ignored.
    public init(jsonLines text: String) throws {
        var lines = text.split(whereSeparator: \.isNewline).map(String.init)
        lines.removeAll { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first = lines.first else { throw CaptureFormatError.empty }

        let header = try Self.object(first, line: 1)
        guard header["schema"] as? String == Self.schema else {
            throw CaptureFormatError.unsupportedSchema(header["schema"] as? String)
        }
        guard let version = header["version"] as? NSNumber, !Self.isBool(version),
              version.intValue == Self.version, version.doubleValue == Double(Self.version)
        else { throw CaptureFormatError.unsupportedVersion(String(describing: header["version"] ?? "nil")) }
        guard let endpoint = header["endpoint"] as? String else { throw CaptureFormatError.missingEndpoint }

        self.header = Header(endpoint: endpoint, createdAt: header["created_at"] as? String)
        self.events = try lines.dropFirst().enumerated().map { offset, raw in
            try Self.event(Self.object(raw, line: offset + 2), line: offset + 2)
        }
    }

    public init(contentsOf url: URL) throws {
        try self.init(jsonLines: String(contentsOf: url, encoding: .utf8))
    }

    private static func object(_ raw: String, line: Int) throws -> [String: Any] {
        guard let value = try? JSONSerialization.jsonObject(with: Data(raw.utf8)),
              let object = value as? [String: Any]
        else { throw CaptureFormatError.notAnObject(line: line) }
        return object
    }

    private static func event(_ object: [String: Any], line: Int) throws -> Event {
        func fail(_ reason: String) -> CaptureFormatError { .invalidEvent(line: line, reason: reason) }

        var delay = 0.0
        if let value = object["delay_ms"] {
            guard let number = value as? NSNumber, !isBool(number) else { throw fail("delay_ms is not a number") }
            delay = number.doubleValue
            guard delay >= 0, delay.isFinite else { throw fail("delay_ms is negative or not finite") }
        }
        let data = object["data"]
        let connected = object["connected"]

        switch object["direction"] as? String {
        case "tx", "rx":
            guard let text = data as? String else { throw fail("tx/rx event needs string data") }
            guard connected == nil else { throw fail("tx/rx event cannot set connected") }
            if object["direction"] as? String == "tx" { return Event(.tx(text), delayMS: delay) }
            var datagram: Int?
            if let value = object["datagram"] {
                guard let number = value as? NSNumber, !isBool(number),
                      number.doubleValue == Double(number.intValue), number.intValue >= 0
                else { throw fail("datagram is not a non-negative integer") }
                datagram = number.intValue
            }
            return Event(.rx(text, datagram: datagram), delayMS: delay)
        case "connection":
            guard let number = connected as? NSNumber, isBool(number) else {
                throw fail("connection event needs boolean connected")
            }
            guard data == nil else { throw fail("connection event cannot have data") }
            return Event(.connection(number.boolValue), delayMS: delay)
        default:
            throw fail("direction must be tx, rx or connection")
        }
    }

    /// JSONSerialization returns booleans as NSNumber; tell them apart from 0 and 1.
    private static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}

// MARK: - Writing

extension Capture {
    /// The capture as JSON Lines, byte-compatible with sdsctl's writer (Python
    /// `json.dumps(obj, sort_keys=True)`): sorted keys, `", "` and `": "` separators, everything
    /// outside printable ASCII escaped. Ends with a newline.
    public func jsonLines() -> String {
        var out = Self.encode(headerFields) + "\n"
        for event in events { out += Self.encode(Self.fields(of: event)) + "\n" }
        return out
    }

    public func write(to url: URL) throws {
        try Data(jsonLines().utf8).write(to: url, options: .atomic)
    }

    /// One event as a single JSON line, without the newline (for appending while recording).
    public static func jsonLine(for event: Event) -> String { encode(fields(of: event)) }

    /// The header as a single JSON line, without the newline.
    public static func jsonLine(for header: Header) -> String {
        encode(Capture(header: header).headerFields)
    }

    private var headerFields: [(String, JSONScalar)] {
        var fields: [(String, JSONScalar)] = [
            ("endpoint", .string(header.endpoint)),
            ("schema", .string(Self.schema)),
            ("version", .int(Self.version)),
        ]
        if let createdAt = header.createdAt { fields.append(("created_at", .string(createdAt))) }
        return fields
    }

    private static func fields(of event: Event) -> [(String, JSONScalar)] {
        var fields: [(String, JSONScalar)] = [("delay_ms", .double(roundedDelay(event.delayMS)))]
        switch event.kind {
        case let .tx(text):
            fields += [("direction", .string("tx")), ("data", .string(text))]
        case let .rx(text, datagram):
            fields += [("direction", .string("rx")), ("data", .string(text))]
            if let datagram { fields.append(("datagram", .int(datagram))) }
        case let .connection(isConnected):
            fields += [("direction", .string("connection")), ("connected", .bool(isConnected))]
        }
        return fields
    }

    /// sdsctl writes `round(delay_ms, 3)`.
    static func roundedDelay(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }

    enum JSONScalar {
        case string(String), int(Int), double(Double), bool(Bool)
    }

    private static func encode(_ fields: [(String, JSONScalar)]) -> String {
        let body = fields.sorted { $0.0 < $1.0 }.map { key, value in
            "\(quote(key)): \(render(value))"
        }
        return "{" + body.joined(separator: ", ") + "}"
    }

    private static func render(_ value: JSONScalar) -> String {
        switch value {
        case let .string(text): quote(text)
        case let .int(number): String(number)
        case let .bool(flag): flag ? "true" : "false"
        case let .double(number):
            // Swift and Python both print the shortest round-tripping form ("6.0", "106.123", "1e-05").
            number.description
        }
    }

    /// Python's `json.dumps` string escaping with `ensure_ascii=True`.
    static func quote(_ text: String) -> String {
        var out = "\""
        for unit in text.utf16 {
            switch unit {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x20...0x7E: out.unicodeScalars.append(Unicode.Scalar(UInt8(unit)))
            default: out += "\\u" + String(format: "%04x", unit)
            }
        }
        return out + "\""
    }
}
