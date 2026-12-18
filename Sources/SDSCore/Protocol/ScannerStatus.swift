import Foundation

/// What a `GSI` reply or a `PSI` push says about the scanner (spec p.16-25).
///
/// Only what the app shows is typed; every element's attributes are also kept in `elements`, so
/// nothing the scanner sends is lost. Attribute values have the spec's TAB-for-comma replacement
/// undone.
public struct ScannerStatus: Sendable, Equatable {
    /// `ScannerInfo Mode`, e.g. `Trunk Scan`, `Scan Hold`, `Menu tree`.
    public var mode: String
    /// `ScannerInfo V_Screen`, e.g. `trunk_scan`, `conventional_scan`, `menu_selection`.
    public var screen: String
    public var monitorList: MonitorList?
    public var system: Entry?
    public var department: Entry?
    public var site: Entry?
    /// The conventional channel (`ConvFrequency`) or talkgroup (`TGID`) being heard or held.
    public var channel: Channel?
    /// `SiteFrequency` on a trunked system.
    public var siteFrequency: Frequency?
    /// `UnitID`: the radio talking, when the system sends it.
    public var unitID: String?
    public var property: Property
    /// Every element's attributes, by element name (the first of each name).
    public var elements: [String: [String: String]]

    public struct MonitorList: Sendable, Equatable {
        public var name: String
        public var index: UInt32?
        public var listType: String?
        /// Changes when the scanner's database changes; every `Index` is then invalid (spec p.25).
        public var databaseCounter: Int?
    }

    /// A system, department or site.
    public struct Entry: Sendable, Equatable {
        public var name: String
        public var index: UInt32?
        public var avoid: AvoidState
        public var isHeld: Bool
        /// `SystemType` for a system, e.g. `P25 Trunk`, `Conventional`.
        public var kind: String?
    }

    public struct Channel: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case conventional, talkgroup }
        public var kind: Kind
        public var name: String
        public var index: UInt32?
        public var avoid: AvoidState
        public var isHeld: Bool
        /// `SvcType`, e.g. `Fire Dispatch`.
        public var serviceType: String?
        /// The talkgroup ID as sent (`TGID:2952`), for a talkgroup.
        public var talkgroup: String?
        /// The frequency (`Freq`, spaces trimmed), for a conventional channel.
        public var frequency: String?
        public var modulation: String?

        /// The `HLD`/`AVD`/`NXT` target for this channel, when it has an index.
        public var target: ScannerTarget? {
            index.map { kind == .talkgroup ? .talkgroup($0) : .channel($0) }
        }
    }

    public struct Frequency: Sendable, Equatable {
        /// As sent, spaces trimmed: `857.737500MHz`.
        public var frequency: String
        /// `SAS`, e.g. `NAC 184h`.
        public var subAudio: String?
    }

    public struct Property: Sendable, Equatable {
        public var volume: Int?
        public var squelch: Int?
        /// 0-4 bars.
        public var signal: Int?
        /// dBm, e.g. -107.
        public var rssi: Int?
        /// True when the scanner has audio open (`Mute="Unmute"`).
        public var isAudioOpen: Bool?
        public var p25Status: String?
        public var isRecording: Bool?
        public var isKeyLocked: Bool?
        public var isAttenuated: Bool?
        /// Battery voltage (SDS100), e.g. 3.1.
        public var battery: Double?
    }

    public enum AvoidState: String, Sendable, Equatable {
        case off = "Off"
        case temporary = "T-Avoid"
        case permanent = "Avoid"
        case unknown
    }
}

public enum ScannerStatusError: Error, Equatable, CustomStringConvertible {
    case notXML(String)
    case wrongRoot(String)

    public var description: String {
        switch self {
        case let .notXML(why): "The status document is not valid XML: \(why)"
        case let .wrongRoot(root): "Expected a ScannerInfo document, got \(root)."
        }
    }
}

extension ScannerStatus {
    public init(_ reply: XMLReply) throws(ScannerStatusError) {
        let collector = AttributeCollector()
        let parser = XMLParser(data: Data(reply.text.utf8))
        parser.delegate = collector
        guard parser.parse() else {
            throw .notXML(parser.parserError.map { "\($0.localizedDescription)" } ?? "unknown error")
        }
        guard collector.root == "ScannerInfo", let info = collector.elements["ScannerInfo"] else {
            throw .wrongRoot(collector.root ?? reply.root)
        }
        let elements = collector.elements
        func number<T: LosslessStringConvertible>(_ value: String?) -> T? {
            value.flatMap { T($0.trimmingCharacters(in: .whitespaces)) }
        }
        func flag(_ value: String?, on: String = "On") -> Bool? { value.map { $0 == on } }
        func entry(_ name: String) -> Entry? {
            guard let a = elements[name] else { return nil }
            return Entry(name: a["Name"] ?? "", index: number(a["Index"]),
                         avoid: AvoidState(rawValue: a["Avoid"] ?? "Off") ?? .unknown,
                         isHeld: a["Hold"] == "On", kind: a["SystemType"])
        }

        mode = info["Mode"] ?? ""
        screen = info["V_Screen"] ?? ""
        monitorList = elements["MonitorList"].map {
            MonitorList(name: $0["Name"] ?? "", index: number($0["Index"]), listType: $0["ListType"],
                        databaseCounter: number($0["DB_Counter"]))
        }
        system = entry("System")
        department = entry("Department")
        site = entry("Site")
        if let a = elements["TGID"] {
            channel = Channel(kind: .talkgroup, name: a["Name"] ?? "", index: number(a["Index"]),
                              avoid: AvoidState(rawValue: a["Avoid"] ?? "Off") ?? .unknown, isHeld: a["Hold"] == "On",
                              serviceType: a["SvcType"], talkgroup: a["TGID"], frequency: nil, modulation: nil)
        } else if let a = elements["ConvFrequency"] {
            channel = Channel(kind: .conventional, name: a["Name"] ?? "", index: number(a["Index"]),
                              avoid: AvoidState(rawValue: a["Avoid"] ?? "Off") ?? .unknown, isHeld: a["Hold"] == "On",
                              serviceType: a["SvcType"], talkgroup: a["TGID"],
                              frequency: a["Freq"]?.trimmingCharacters(in: .whitespaces), modulation: a["Mod"])
        } else {
            channel = nil
        }
        siteFrequency = elements["SiteFrequency"].flatMap { a in
            a["Freq"].map { Frequency(frequency: $0.trimmingCharacters(in: .whitespaces), subAudio: a["SAS"]) }
        }
        unitID = elements["UnitID"]?["U_Id"]
        let p = elements["Property"] ?? [:]
        property = Property(
            volume: number(p["VOL"]), squelch: number(p["SQL"]), signal: number(p["Sig"]), rssi: number(p["Rssi"]),
            isAudioOpen: p["Mute"].map { $0 == "Unmute" }, p25Status: p["P25Status"],
            isRecording: flag(p["Rec"]), isKeyLocked: flag(p["KeyLock"]), isAttenuated: flag(p["Att"]),
            battery: number(p["Battery"]))
        self.elements = elements
    }
}

/// Collects each element's attributes (the first element of each name wins).
private final class AttributeCollector: NSObject, XMLParserDelegate {
    var root: String?
    var elements: [String: [String: String]] = [:]

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        if root == nil { root = name }
        if elements[name] == nil {
            elements[name] = attributes.mapValues { $0.replacingOccurrences(of: "\t", with: ",") }
        }
    }
}

// MARK: - Typed calls

extension ScannerConnection {
    /// `MDL` -> e.g. `SDS100`.
    public func model() async throws -> String {
        try await value(of: .model)
    }

    /// `VER` -> e.g. `1.26.01` (the scanner sends `Version 1.26.01`).
    public func firmwareVersion() async throws -> String {
        let text = try await value(of: .firmwareVersion)
        return text.hasPrefix("Version ") ? String(text.dropFirst(8)) : text
    }

    /// `GSI`: the scanner's state now.
    public func status() async throws -> ScannerStatus {
        guard case let .document(reply) = try await send(.status) else {
            throw ScannerError.unexpectedReply(command: "GSI", reply: "a line")
        }
        return try ScannerStatus(reply)
    }

    /// `PSI,<ms>`: status documents then arrive on `unsolicited` at about this interval.
    public func startStatusPush(intervalMS: Int = 500) async throws {
        try await acknowledge(.statusPush(intervalMS: intervalMS))
    }

    public func stopStatusPush() async throws {
        try await acknowledge(.statusPush(intervalMS: 0))
    }

    public func volume() async throws -> Int { try await level(.volume) }
    public func squelch() async throws -> Int { try await level(.squelch) }
    public func setVolume(_ level: Int) async throws { try await acknowledge(.setVolume(level)) }
    public func setSquelch(_ level: Int) async throws { try await acknowledge(.setSquelch(level)) }
    public func press(_ key: ScannerKey) async throws { try await acknowledge(.key(key)) }
    public func hold(_ target: ScannerTarget) async throws { try await acknowledge(.hold(target)) }
    public func avoid(_ target: ScannerTarget, _ action: AvoidAction) async throws {
        try await acknowledge(.avoid(target, action))
    }
    public func next(_ target: ScannerTarget, count: Int = 1) async throws {
        try await acknowledge(.next(target, count: count))
    }
    public func previous(_ target: ScannerTarget, count: Int = 1) async throws {
        try await acknowledge(.previous(target, count: count))
    }

    /// Sends a set or action command and requires `CMD,OK`.
    public func acknowledge(_ command: ScannerCommand) async throws {
        let text = try await value(of: command)
        guard text == "OK" else {
            throw ScannerError.unexpectedReply(command: (try? command.encoded()) ?? command.token,
                                               reply: "\(command.token),\(text)")
        }
    }

    /// The text after `CMD,` in a one-line reply.
    private func value(of command: ScannerCommand) async throws -> String {
        let reply = try await send(command)
        guard case let .line(text) = reply, text.hasPrefix(command.token + ",") else {
            throw ScannerError.unexpectedReply(command: (try? command.encoded()) ?? command.token,
                                               reply: "\(reply)")
        }
        return String(text.dropFirst(command.token.count + 1))
    }

    private func level(_ command: ScannerCommand) async throws -> Int {
        let text = try await value(of: command)
        guard let level = Int(text) else {
            throw ScannerError.unexpectedReply(command: command.token, reply: "\(command.token),\(text)")
        }
        return level
    }
}
