import Foundation

/// A mounted SDS100/SDS200 microSD card (or a copy of one), recognised by its layout.
///
/// Opening a card only reads: `scanner.inf` and `HPDB/hpdb.cfg`. Anything that does not look like
/// an SDS100/SDS200 card is refused, including a BCD436HP/BCD536HP card, which uses the same
/// `BCDx36HP` folder and file names.
public struct ScannerCard: Sendable {
    /// The scanners' folder name on the card. Uniden kept the BCDx36HP name for the SDS models.
    public static let folderName = "BCDx36HP"
    public static let supportedModels: Set<String> = ["SDS100", "SDS200"]

    /// What was opened: the card's root (a volume, or a folder holding a copy).
    public let root: URL
    /// `root/BCDx36HP`.
    public let folder: URL
    public let info: ScannerInfo
    /// `HPDB/hpdb.cfg` `DateModified`, as written (`MM/DD/YYYY hh:mm:ss`).
    public let databaseDateModified: String

    /// Files and folders every SDS card has, relative to `folder`. `app_data.cfg` is not among them:
    /// a PC application must delete it when it writes to the card (File Specification).
    static let requiredFiles = ["scanner.inf", "profile.cfg", "HPDB/hpdb.cfg", "favorites_lists/f_list.cfg"]
    static let requiredFolders = ["HPDB", "favorites_lists", "firmware"]

    /// Opens the card at `url`: the card's root, or its `BCDx36HP` folder.
    public init(at url: URL) throws {
        let url = url.standardizedFileURL
        let root = url.lastPathComponent == Self.folderName ? url.deletingLastPathComponent() : url
        let folder = root.appendingPathComponent(Self.folderName, isDirectory: true)
        let files = FileManager.default
        guard Self.isDirectory(folder) else { throw CardError.noScannerFolder(root.path) }
        for name in Self.requiredFolders where !Self.isDirectory(folder.appendingPathComponent(name)) {
            throw CardError.missing(name)
        }
        for name in Self.requiredFiles where !files.fileExists(atPath: folder.appendingPathComponent(name).path) {
            throw CardError.missing(name)
        }

        let inf = try Self.read(folder.appendingPathComponent("scanner.inf"), "scanner.inf")
        let info = try ScannerInfo(inf)
        guard Self.supportedModels.contains(info.model) else { throw CardError.unsupportedModel(info.model) }

        let hpdb = try Self.read(folder.appendingPathComponent("HPDB/hpdb.cfg"), "HPDB/hpdb.cfg")
        try Self.checkHeader(hpdb, "HPDB/hpdb.cfg")
        guard let date = hpdb.first("DateModified")?[parameter: 0], !date.isEmpty else {
            throw CardError.malformed("HPDB/hpdb.cfg", "no DateModified")
        }

        self.root = root
        self.folder = folder
        self.info = info
        self.databaseDateModified = date
    }

    /// `databaseDateModified` as a date, read as UTC (the file does not say which zone).
    public var databaseDate: Date? { Self.parseTimestamp(databaseDateModified) }

    static func parseTimestamp(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "MM/dd/yyyy HH:mm:ss"
        return formatter.date(from: text)
    }

    static func read(_ url: URL, _ name: String) throws -> CardTextFile {
        do { return try CardTextFile(contentsOf: url) }
        catch let error as CardFileError { throw CardError.malformed(name, error.description) }
        catch { throw CardError.unreadable(name, "\(error)") }
    }

    static func checkHeader(_ file: CardTextFile, _ name: String) throws {
        guard file.records.count >= 2, file.records[0].type == "TargetModel", file.records[1].type == "FormatVersion"
        else { throw CardError.malformed(name, "does not start with TargetModel and FormatVersion") }
        guard file.targetModel == Self.folderName else {
            throw CardError.malformed(name, "TargetModel is \(file.targetModel ?? "empty"), expected \(Self.folderName)")
        }
    }

    /// Refuses a card whose scanner.inf holds placeholders. Everything keyed by the scanner's ESN
    /// (backups, family confirmations) and every card write calls this first.
    public func requireRealInfo() throws(CardError) {
        let fields = info.placeholderFields
        guard fields.isEmpty else { throw .placeholderInfo(fields) }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }
}

/// `scanner.inf`: the scanner's identity and versions, written by the scanner itself.
///
/// File Specification: `Scanner Model ESN F_Ver R_Ver Reserve Zip_Ver City_Ver WiFi_Ver SCPU_Ver`.
/// The test SDS100: `SDS100`, `NNNNN-NNNNNNNNN-NNN` (digits and capitals), `1.10.00 ` (note the trailing space), `01`, empty,
/// `1.00.00`, `1.00.00`, `0`, `1.02.01`.
public struct ScannerInfo: Sendable, Equatable {
    public var model: String
    /// Electronic serial number, `NNNNN-NNNNNNNNN-NNN`. Private: keep it out of logs and fixtures.
    public var esn: String
    /// Main firmware version, trimmed (`1.10.00`). Matches `VER`.
    public var firmwareVersion: String
    public var registryVersion: String
    public var zipTableVersion: String
    public var cityTableVersion: String
    public var wifiVersion: String
    /// SUB CPU firmware version (`1.02.01` on both test scanners).
    public var subCPUVersion: String
    /// The `Scanner` record's fields as written, the type included.
    public var fields: [String]

    public init(_ file: CardTextFile) throws {
        try ScannerCard.checkHeader(file, "scanner.inf")
        let scanners = file.records(ofType: "Scanner")
        guard scanners.count == 1 else {
            throw CardError.malformed("scanner.inf", "\(scanners.count) Scanner records, expected 1")
        }
        let record = scanners[0]
        guard record.fields.count >= 10 else {
            throw CardError.malformed("scanner.inf", "Scanner record has \(record.fields.count - 1) fields, expected 9")
        }
        let field = { (i: Int) in record[parameter: i]!.trimmingCharacters(in: .whitespaces) }
        model = field(0)
        esn = field(1)
        firmwareVersion = field(2)
        registryVersion = field(3)
        zipTableVersion = field(5)
        cityTableVersion = field(6)
        wifiVersion = field(7)
        subCPUVersion = field(8)
        fields = record.fields
        guard !model.isEmpty else { throw CardError.malformed("scanner.inf", "empty model") }
    }

    /// Names of the fields the scanner left as placeholders. Seen on the test SDS100, 2026-12-16: after a
    /// stopped USB mass-storage copy the card said ESN `XXXXX-XXXXXXXXX-XXX` and SUB `VX.XX.XX`; one
    /// normal boot wrote the real values back. Empty when every field is real.
    public var placeholderFields: [String] {
        [("ESN", esn), ("firmware version", firmwareVersion), ("SUB version", subCPUVersion)]
            .filter { Self.isPlaceholder($0.1) }.map(\.0)
    }

    public var hasPlaceholders: Bool { !placeholderFields.isEmpty }

    /// A run of `X` with only `-` and `.` between, optionally after a `V`: `XXXXX-XXXXXXXXX-XXX`,
    /// `VX.XX.XX`. A real ESN or version always has digits.
    public static func isPlaceholder(_ value: String) -> Bool {
        value.uppercased().wholeMatch(of: /V?X+([-.]X+)*/) != nil
    }
}

public enum CardError: Error, Equatable, CustomStringConvertible {
    case noScannerFolder(String)
    case missing(String)
    case unsupportedModel(String)
    case malformed(String, String)
    case unreadable(String, String)
    /// scanner.inf holds placeholders (the field names); see `ScannerInfo.placeholderFields`.
    case placeholderInfo([String])

    public var description: String {
        switch self {
        case let .noScannerFolder(path): "No \(ScannerCard.folderName) folder in \(path): not a scanner card."
        case let .missing(name): "The card has no \(name): not a complete SDS card."
        case let .unsupportedModel(model): "The card belongs to a \(model). MacSDS supports the SDS100 and SDS200."
        case let .malformed(name, why): "\(name) is not in the expected format: \(why)."
        case let .unreadable(name, why): "Could not read \(name): \(why)."
        case let .placeholderInfo(fields):
            "The scanner left placeholder values in scanner.inf (\(fields.joined(separator: ", "))). "
                + "Boot the scanner normally once (not in USB mode) so it writes the real values, then try again."
        }
    }
}
