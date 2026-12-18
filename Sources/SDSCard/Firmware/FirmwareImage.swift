import Foundation

/// A firmware branch on Uniden's server. Each region has its own; images never cross between them.
///
/// The card does not say which branch a scanner belongs to, so the user confirms it once per scanner
/// (design Amendment 2). What is known of each: `docs/research/database-update.md`, "Firmware families".
public struct FirmwareFamily: Hashable, Sendable, CustomStringConvertible {
    public enum Region: String, Sendable {
        case us = "US"
        case europe = "Europe (Avera)"
        case australia = "Australia"
    }

    /// The name used in the server's file names, e.g. `SDS-100`.
    public let name: String
    /// The model `scanner.inf` and `MDL` report, e.g. `SDS100`.
    public let model: String
    public let region: Region

    public var description: String { "\(name) (\(model), \(region.rawValue))" }

    /// Every family MacSDS can stage, US first within each model.
    public static let all: [FirmwareFamily] = [
        FirmwareFamily(name: "SDS-100", model: "SDS100", region: .us),
        FirmwareFamily(name: "SDS100E", model: "SDS100", region: .europe),
        FirmwareFamily(name: "USDS100", model: "SDS100", region: .australia),
        FirmwareFamily(name: "SDS200", model: "SDS200", region: .us),
        FirmwareFamily(name: "SDS200E", model: "SDS200", region: .europe),
    ]

    /// The families a scanner of `model` may belong to; the first is the one to propose.
    public static func candidates(forModel model: String) -> [FirmwareFamily] {
        all.filter { $0.model == model }
    }

    public static func named(_ name: String) -> FirmwareFamily? {
        all.first { $0.name == name }
    }
}

/// A firmware version, `1.26.01`: three numbers, compared as numbers.
public struct FirmwareVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    /// From `scanner.inf` / `VER` form: `1.10.00`.
    public init?(_ dotted: String) {
        self.init(parts: dotted.split(separator: ".", omittingEmptySubsequences: false).map(String.init))
    }

    init?(parts strings: [String]) {
        guard strings.count == 3, strings.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }),
              case let numbers = strings.compactMap({ Int($0) }), numbers.count == 3
        else { return nil }
        parts = numbers
    }

    public var description: String {
        "\(parts[0]).\(String(format: "%02d", parts[1])).\(String(format: "%02d", parts[2]))"
    }

    public static func < (lhs: FirmwareVersion, rhs: FirmwareVersion) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }
}

/// A firmware image file as named on the server: `<FAMILY>_V1_26_01.bin` (MAIN) or
/// `<FAMILY>-SUB_V1_03_15.firm` (SUB).
public struct FirmwareImage: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case main
        case sub
    }

    public let fileName: String
    public let family: FirmwareFamily
    public let kind: Kind
    public let version: FirmwareVersion

    /// Nil for anything that is not an image of a known family, or whose kind and extension disagree.
    public init?(fileName: String) {
        guard let match = fileName.wholeMatch(of: Self.pattern) else { return nil }
        let (_, familyName, subMarker, major, minor, patch, fileExtension) = match.output
        let kind: Kind = subMarker == nil ? .main : .sub
        guard (kind == .main && fileExtension == "bin") || (kind == .sub && fileExtension == "firm"),
              let family = FirmwareFamily.named(String(familyName)),
              let version = FirmwareVersion(parts: [String(major), String(minor), String(patch)])
        else { return nil }
        self.fileName = fileName
        self.family = family
        self.kind = kind
        self.version = version
    }

    /// The newest image of `kind` for `family` among `names` (e.g. a server listing).
    public static func newest(_ kind: Kind, for family: FirmwareFamily, among names: [String]) -> FirmwareImage? {
        names.compactMap(FirmwareImage.init(fileName:))
            .filter { $0.family == family && $0.kind == kind }
            .max { $0.version < $1.version }
    }

    nonisolated(unsafe) private static let pattern = /(.+?)(-SUB)?_V([0-9]+)_([0-9]+)_([0-9]+)\.(bin|firm)/
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
