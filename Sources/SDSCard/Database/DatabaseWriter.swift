import CryptoKit
import Foundation

/// Puts a split master database (`HPDBSplitter` output) onto a scanner card, replacing
/// `BCDx36HP/HPDB` as a whole so the card always holds either the old database or the new one.
///
/// Every refusal comes before the card is touched. Then:
/// 1. build the new folder as `HPDB.macsds-staging`: every new file written durably (F_FULLFSYNC),
///    extended attributes stripped (no AppleDouble `._` files on FAT), plus the card's avoid lists
///    (`s_*.avd`) copied over unchanged;
/// 2. read every staged file back: size, SHA-256 and record count must match the split, each
///    avoid list must match its original; the folder (listed with readdir) must hold exactly them;
/// 3. rename it `HPDB.macsds-ready` (verified, complete);
/// 4. swap: `HPDB` -> `HPDB.macsds-old`, `HPDB.macsds-ready` -> `HPDB`;
/// 5. delete `app_data.cfg` (File Specification V1.08: "PC application must delete this file, when it
///    writes program data to scanner") and `HPDB.macsds-old`.
///
/// `recover` runs first, and on its own: after a crash or a pulled card it finishes a swap whose new
/// folder was verified, or puts the old folder back, depending on which folders are left.
///
/// Never touched: `favorites_lists/`, `profile.cfg`, `discvery.cfg`, `scanner.inf`, `firmware/`,
/// recordings and logs. Only `HPDB`, the three working folders and `app_data.cfg`.
public enum DatabaseWriter {
    public static let stagingName = "HPDB.macsds-staging"
    public static let readyName = "HPDB.macsds-ready"
    public static let oldName = "HPDB.macsds-old"

    /// Room kept free on top of the new files: FAT allocates whole clusters (up to 64 KB each).
    static let slackPerFile: Int64 = 64 * 1024
    static let slack: Int64 = 1 << 20

    public struct Plan: Sendable, Equatable {
        /// One line per change, relative to `BCDx36HP/`.
        public var changes: [String]
        /// Avoid lists carried into the new folder unchanged.
        public var keptAvoidLists: [String]
        public var bytesNeeded: Int64
        public var bytesAvailable: Int64
        /// What `recover` would do first, if a previous install was interrupted.
        public var recovery: Recovery?
    }

    public enum Recovery: Sendable, Equatable {
        /// An unfinished staging folder (or an unused ready one) is deleted; the card's HPDB was not touched.
        case discardStaging
        /// The swap was interrupted after the new folder was verified: it is completed.
        case completeSwap
        /// The swap finished; deleting `app_data.cfg` and the old folder is completed.
        case finishCleanup
        /// Only the old folder is left: it is put back.
        case restoreOld
    }

    /// Steps `install` reports to `checkpoint`; tests use it to stop at each one, as a crash would.
    public enum Step: Sendable, Equatable, CaseIterable {
        case stagingStarted, stagingWritten, ready, oldMovedAside, swapped, appDataDeleted
    }

    // MARK: Check

    /// Every refusal `install` makes, and what it would change. Writes nothing.
    public static func check(split folder: URL, result: HPDBSplitter.Result, card scannerFolder: URL) throws -> Plan {
        let recovery = try recoveryNeeded(scannerFolder)
        // After recovery the live database is HPDB (or the old one put back); plan against that.
        let liveName: String = switch recovery {
        case .restoreOld: oldName
        case .completeSwap: readyName
        default: "HPDB"
        }
        let live = scannerFolder.appendingPathComponent(liveName, isDirectory: true)
        let present = try classify(live)
        try checkSplit(folder, result: result)

        let new = Set(result.files.map(\.name))
        let old = Set(present.database)
        var changes: [String] = []
        let oldDate = try? CardTextFile(contentsOf: live.appendingPathComponent(HPDBSplitter.configName))
            .first("DateModified")?[parameter: 0]
        changes.append("replace HPDB/hpdb.cfg (database \(oldDate ?? "?") -> \(result.dateModified))")
        let replaced = new.intersection(old).subtracting([HPDBSplitter.configName]).count
        let added = new.subtracting(old).sorted(), removed = old.subtracting(new).sorted()
        changes.append("replace \(replaced) state files")
        changes += added.map { "add     HPDB/\($0)" }
        changes += removed.map { "remove  HPDB/\($0)" }
        if !present.avoidLists.isEmpty { changes.append("keep    \(present.avoidLists.count) avoid lists (HPDB/s_*.avd), unchanged") }
        changes += present.debris.map { "remove  HPDB/\($0) (macOS metadata)" }
        if try CardListing.names(in: scannerFolder).contains("app_data.cfg") {
            changes.append("delete  app_data.cfg (the scanner rebuilds it; File Specification)")
        }

        var needed = slack
        for file in result.files { needed += Int64(file.bytes) + slackPerFile }
        for name in present.avoidLists {
            needed += try size(live.appendingPathComponent(name)) + slackPerFile
        }
        let available = try availableBytes(scannerFolder)
        guard available >= needed else { throw DatabaseWriteError.notEnoughSpace(needed: needed, available: available) }
        return Plan(changes: changes, keptAvoidLists: present.avoidLists, bytesNeeded: needed,
                    bytesAvailable: available, recovery: recovery)
    }

    // MARK: Install

    /// Installs the split database in `folder` on the card whose scanner folder (`BCDx36HP`) is
    /// `scannerFolder`. Call `check` first and show its plan; make a backup before this.
    @discardableResult
    public static func install(split folder: URL, result: HPDBSplitter.Result, card scannerFolder: URL,
                               checkpoint: (Step) throws -> Void = { _ in }) throws -> Plan {
        let plan = try check(split: folder, result: result, card: scannerFolder)
        if plan.recovery != nil { _ = try recover(scannerFolder) }

        let hpdb = scannerFolder.appendingPathComponent("HPDB", isDirectory: true)
        let staging = scannerFolder.appendingPathComponent(stagingName, isDirectory: true)
        let ready = scannerFolder.appendingPathComponent(readyName, isDirectory: true)
        let old = scannerFolder.appendingPathComponent(oldName, isDirectory: true)
        let files = FileManager.default

        // 1-2. Stage and verify. Nothing outside the staging folder changes; on a failure it is removed.
        do {
            try files.createDirectory(at: staging, withIntermediateDirectories: false)
            // macOS tags new folders on FAT too; the AppleDouble `._` companion would follow the
            // folder through both renames and end up as `._HPDB` next to the database.
            try CardIO.stripExtendedAttributes(staging)
            try checkpoint(.stagingStarted)
            for file in result.files {
                let bytes = try Data(contentsOf: folder.appendingPathComponent(file.name))
                guard bytes.count == file.bytes, sha256(bytes) == file.sha256 else {
                    throw DatabaseWriteError.splitChanged(file.name)
                }
                try writeStaged(bytes, as: file.name, in: staging)
            }
            for name in plan.keptAvoidLists {
                try writeStaged(Data(contentsOf: hpdb.appendingPathComponent(name)), as: name, in: staging)
            }
            try CardIO.syncFolder(staging)
            try checkpoint(.stagingWritten)
            try verifyStaged(staging, result: result, avoidListsFrom: hpdb, names: plan.keptAvoidLists)
            try rename(staging, to: ready)
            try CardIO.syncFolder(scannerFolder)
        } catch let crash as SimulatedInterruption {
            throw crash
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
        try checkpoint(.ready)

        // 3-4. Swap. From here an interruption is finished by `recover`, never undone by hand.
        try rename(hpdb, to: old)
        try checkpoint(.oldMovedAside)
        try rename(ready, to: hpdb)
        try CardIO.syncFolder(scannerFolder)
        try checkpoint(.swapped)
        try finishCleanup(scannerFolder, checkpoint: checkpoint)

        try verifyInstalled(scannerFolder, result: result, avoidLists: plan.keptAvoidLists)
        return plan
    }

    // MARK: Recovery

    /// What `recover` would do, from the working folders present. Nil when there is nothing to do.
    public static func recoveryNeeded(_ scannerFolder: URL) throws -> Recovery? {
        let names = Set(try CardListing.names(in: scannerFolder))
        let hpdb = names.contains("HPDB"), ready = names.contains(readyName)
        let staging = names.contains(stagingName), old = names.contains(oldName)
        switch (hpdb, ready, old) {
        case (true, false, false): return staging ? .discardStaging : nil
        case (true, true, false): return .discardStaging
        case (false, true, true): return .completeSwap
        case (true, false, true): return .finishCleanup
        case (false, false, true): return .restoreOld
        default:
            throw DatabaseWriteError.inconsistent(names.filter { $0.hasPrefix("HPDB") }.sorted())
        }
    }

    /// Brings an interrupted install to a consistent end. Returns what it did, or nil.
    @discardableResult
    public static func recover(_ scannerFolder: URL) throws -> Recovery? {
        guard let action = try recoveryNeeded(scannerFolder) else { return nil }
        let folder = { (name: String) in scannerFolder.appendingPathComponent(name, isDirectory: true) }
        let files = FileManager.default
        if files.fileExists(atPath: folder(stagingName).path) { try files.removeItem(at: folder(stagingName)) }
        switch action {
        case .discardStaging:
            if files.fileExists(atPath: folder(readyName).path) { try files.removeItem(at: folder(readyName)) }
        case .completeSwap:
            // `ready` only ever exists once its contents were verified.
            try rename(folder(readyName), to: folder("HPDB"))
            try finishCleanup(scannerFolder, checkpoint: { _ in })
        case .finishCleanup:
            try finishCleanup(scannerFolder, checkpoint: { _ in })
        case .restoreOld:
            try rename(folder(oldName), to: folder("HPDB"))
        }
        try CardIO.syncFolder(scannerFolder)
        return action
    }

    // MARK: Parts

    struct Present {
        var database: [String] = []     // hpdb.cfg, s_NNNNNN.hpd
        var avoidLists: [String] = []   // s_NNNNNN.avd
        var debris: [String] = []       // ._*, .DS_Store
    }

    /// The live HPDB folder's contents, listed with readdir; anything unknown is refused.
    static func classify(_ hpdb: URL) throws -> Present {
        var present = Present()
        for name in try CardListing.names(in: hpdb) {
            if name == HPDBSplitter.configName || isStateFile(name, ext: "hpd") {
                present.database.append(name)
            } else if isStateFile(name, ext: "avd") {
                present.avoidLists.append(name)
            } else if name.hasPrefix("._") || name == ".DS_Store" {
                present.debris.append(name)
            } else {
                throw DatabaseWriteError.unexpectedFile("HPDB/" + name)
            }
        }
        guard present.database.contains(HPDBSplitter.configName) else {
            throw DatabaseWriteError.unexpectedFile("HPDB without hpdb.cfg")
        }
        return present
    }

    static func isStateFile(_ name: String, ext: String) -> Bool {
        guard name.count == 12, name.hasPrefix("s_"), name.hasSuffix("." + ext) else { return false }
        return name.dropFirst(2).prefix(6).allSatisfy(\.isASCII) && name.dropFirst(2).prefix(6).allSatisfy(\.isNumber)
    }

    /// The split folder must hold exactly the result's files, at their sizes.
    static func checkSplit(_ folder: URL, result: HPDBSplitter.Result) throws {
        guard result.files.first?.name == HPDBSplitter.configName else { throw DatabaseWriteError.splitChanged(HPDBSplitter.configName) }
        guard try CardListing.names(in: folder) == result.files.map(\.name).sorted() else {
            throw DatabaseWriteError.splitChanged(folder.lastPathComponent)
        }
        for file in result.files where try size(folder.appendingPathComponent(file.name)) != Int64(file.bytes) {
            throw DatabaseWriteError.splitChanged(file.name)
        }
    }

    static func writeStaged(_ bytes: Data, as name: String, in staging: URL) throws {
        let url = staging.appendingPathComponent(name)
        try CardIO.writeDurably(bytes, to: url)
        try CardIO.stripExtendedAttributes(url)
    }

    /// Reads every staged file back: the split's size, hash and record count; avoid lists equal to the card's.
    static func verifyStaged(_ staging: URL, result: HPDBSplitter.Result, avoidListsFrom hpdb: URL, names: [String]) throws {
        let expected = (result.files.map(\.name) + names).sorted()
        let listed = try CardListing.names(in: staging)
        guard listed == expected else { throw DatabaseWriteError.stagingMismatch("files \(listed.count), expected \(expected.count)") }
        for file in result.files {
            let data = try Data(contentsOf: staging.appendingPathComponent(file.name))
            guard data.count == file.bytes, sha256(data) == file.sha256 else {
                throw DatabaseWriteError.stagingMismatch(file.name)
            }
            guard try CardTextFile(data: data).records.count == file.records else {
                throw DatabaseWriteError.stagingMismatch("\(file.name): record count")
            }
        }
        for name in names {
            guard try CardBackup.sha256(of: staging.appendingPathComponent(name))
                == CardBackup.sha256(of: hpdb.appendingPathComponent(name)) else {
                throw DatabaseWriteError.stagingMismatch(name)
            }
        }
    }

    /// After the swap: HPDB holds exactly the new files and the kept avoid lists, with the new date.
    static func verifyInstalled(_ scannerFolder: URL, result: HPDBSplitter.Result, avoidLists: [String]) throws {
        let hpdb = scannerFolder.appendingPathComponent("HPDB", isDirectory: true)
        guard try CardListing.names(in: hpdb) == (result.files.map(\.name) + avoidLists).sorted() else {
            throw DatabaseWriteError.installedButWrong("HPDB does not hold exactly the new files and the avoid lists")
        }
        let left = try CardListing.names(in: scannerFolder).filter { $0.hasPrefix("._HPDB") || $0.hasPrefix("HPDB.") }
        guard left.isEmpty else { throw DatabaseWriteError.installedButWrong("left on the card: \(left.joined(separator: ", "))") }
        let date = try CardTextFile(contentsOf: hpdb.appendingPathComponent(HPDBSplitter.configName)).first("DateModified")?[parameter: 0]
        guard date == result.dateModified else { throw DatabaseWriteError.installedButWrong("hpdb.cfg has DateModified \(date ?? "none")") }
    }

    static func finishCleanup(_ scannerFolder: URL, checkpoint: (Step) throws -> Void) throws {
        // app_data.cfg per the spec; AppleDouble companions of the database folders, should macOS
        // have tagged one since (they are metadata only, never the scanner's).
        for name in ["app_data.cfg", "._app_data.cfg", "._HPDB", "._" + oldName, "._" + readyName, "._" + stagingName] {
            let url = scannerFolder.appendingPathComponent(name)
            if unlink(url.path) != 0 && errno != ENOENT { throw CardIO.posixError() }
        }
        try checkpoint(.appDataDeleted)
        let old = scannerFolder.appendingPathComponent(oldName, isDirectory: true)
        if FileManager.default.fileExists(atPath: old.path) { try FileManager.default.removeItem(at: old) }
        try CardIO.syncFolder(scannerFolder)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func rename(_ from: URL, to: URL) throws {
        guard Foundation.rename(from.path, to.path) == 0 else { throw CardIO.posixError() }
    }

    static func size(_ url: URL) throws -> Int64 {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func availableBytes(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return Int64(values.volumeAvailableCapacity ?? 0)
    }
}

/// Thrown by a test's checkpoint to stop `install` where a crash would: no clean-up runs.
public struct SimulatedInterruption: Error, Equatable {
    public let step: DatabaseWriter.Step
    public init(_ step: DatabaseWriter.Step) { self.step = step }
}

public enum DatabaseWriteError: Error, Equatable, CustomStringConvertible {
    case unexpectedFile(String)
    case splitChanged(String)
    case notEnoughSpace(needed: Int64, available: Int64)
    case stagingMismatch(String)
    case inconsistent([String])
    case installedButWrong(String)

    public var description: String {
        switch self {
        case let .unexpectedFile(name): "Unexpected on the card: \(name). MacSDS does not replace a database folder it does not understand."
        case let .splitChanged(name): "The split database changed since it was made (\(name)). Split the master again."
        case let .notEnoughSpace(needed, available):
            "Not enough free space on the card: \(needed / 1_000_000) MB needed, \(available / 1_000_000) MB free."
        case let .stagingMismatch(what): "The copy on the card does not match (\(what)). The card's database was not changed."
        case let .inconsistent(names):
            "The card has database folders in a state MacSDS did not create (\(names.joined(separator: ", "))). Restore from a backup."
        case let .installedButWrong(what):
            "The new database was put in place, but the final check failed: \(what). Restore from the backup made before the update."
        }
    }
}
