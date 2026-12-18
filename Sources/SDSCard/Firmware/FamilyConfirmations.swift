import Foundation

/// Which firmware family the user confirmed for each scanner (design Amendment 2), kept in a small
/// JSON file (normally `~/Library/Application Support/MacSDS/firmware-families.json`).
///
/// Keyed by model and serial number. The app and the CLI may use the file at the same time, so every
/// read goes to the file, and every write locks it (`flock` on `<file>.lock`), re-reads, merges and
/// replaces it atomically. A stored name this version does not know reads as unconfirmed, so the user
/// is asked again; a file that is not valid JSON is an error.
public struct FamilyConfirmations: Sendable {
    public let file: URL

    /// `~/Library/Application Support/MacSDS/firmware-families.json`.
    public static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacSDS/firmware-families.json")
    }

    private struct Stored: Codable {
        var version = 1
        var scanners: [String: String]
    }

    /// Opens the store, checking the file if there is one.
    public init(file: URL) throws {
        self.file = file
        _ = try read()
    }

    public func family(model: String, esn: String) throws -> FirmwareFamily? {
        guard let name = try read()[Self.key(model, esn)], let family = FirmwareFamily.named(name),
              family.model == model else { return nil }
        return family
    }

    /// Records the user's confirmation.
    public mutating func confirm(_ family: FirmwareFamily, model: String, esn: String) throws {
        guard !ScannerInfo.isPlaceholder(esn) else { throw CardError.placeholderInfo(["ESN"]) }
        guard family.model == model else { throw FirmwareError.familyNotForModel(family: family.name, model: model) }
        let files = FileManager.default
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lockPath = file.path + ".lock"
        let lock = open(lockPath, O_RDWR | O_CREAT, 0o600)
        guard lock >= 0 else { throw FirmwareError.unreadableConfirmations(lockPath, String(cString: strerror(errno))) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else {
            throw FirmwareError.unreadableConfirmations(lockPath, String(cString: strerror(errno)))
        }
        defer { flock(lock, LOCK_UN) }
        var scanners = try read()
        scanners[Self.key(model, esn)] = family.name
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Stored(scanners: scanners)).write(to: file, options: .atomic)
    }

    private func read() throws -> [String: String] {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        } catch {
            throw FirmwareError.unreadableConfirmations(file.path, "\(error)")
        }
        do {
            let stored = try JSONDecoder().decode(Stored.self, from: data)
            guard stored.version == 1 else {
                throw FirmwareError.unreadableConfirmations(file.path, "version \(stored.version)")
            }
            return stored.scanners
        } catch let error as FirmwareError {
            throw error
        } catch {
            throw FirmwareError.unreadableConfirmations(file.path, "\(error)")
        }
    }

    private static func key(_ model: String, _ esn: String) -> String { "\(model) \(esn)" }
}
