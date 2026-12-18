import CryptoKit
import Foundation
import Testing
@testable import SDSCard

/// A small card: an old database (2021, states 1 and 5), an avoid list, macOS debris, app_data.cfg,
/// and files the writer must never touch. Plus a split of `SplitSample` (states 0, 1, 19).
struct SmallCard {
    let root: URL
    var scanner: URL { root.appendingPathComponent("BCDx36HP", isDirectory: true) }
    var hpdb: URL { scanner.appendingPathComponent("HPDB", isDirectory: true) }
    let split: URL
    let result: HPDBSplitter.Result

    static let avoidList = Data("TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\nAvoid\tTrunkId=5\r\n".utf8)
    static let untouched = ["favorites_lists/f_list.cfg": "TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\n",
                            "profile.cfg": "TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\nProfile\tx\r\n",
                            "discvery.cfg": "TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\n",
                            "scanner.inf": "TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\nScanner\tSDS200\t1\t1.10.07\t1\t\t1\t1\t1\t1.02.01\r\n"]

    /// On `volume` (a FAT32 image's mount) or a new temporary folder.
    init(on volume: URL? = nil) throws {
        let files = FileManager.default
        root = try volume ?? scratchFolder()
        try files.createDirectory(at: root.appendingPathComponent("BCDx36HP/HPDB"), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appendingPathComponent("BCDx36HP/favorites_lists"), withIntermediateDirectories: true)
        let old = "TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\n"
        try Data((old + "DateModified\t03/14/2021 17:00:02\r\nStateInfo\tStateId=1\tCountryId=1\tAlabama\tAL\r\n").utf8)
            .write(to: root.appendingPathComponent("BCDx36HP/HPDB/hpdb.cfg"))
        try Data((old + "Conventional\tCountyId=1\tStateId=1\tOld\tOff\t\tConventional\t\t\t\t\t\t\t\t\r\n").utf8)
            .write(to: root.appendingPathComponent("BCDx36HP/HPDB/s_000001.hpd"))
        try Data(old.utf8).write(to: root.appendingPathComponent("BCDx36HP/HPDB/s_000005.hpd"))
        try Self.avoidList.write(to: root.appendingPathComponent("BCDx36HP/HPDB/s_000001.avd"))
        try Data("resume state".utf8).write(to: root.appendingPathComponent("BCDx36HP/app_data.cfg"))
        for (path, text) in Self.untouched { try Data(text.utf8).write(to: root.appendingPathComponent("BCDx36HP/" + path)) }
        // As the scanner leaves a card: no extended attributes, so no AppleDouble files on FAT.
        for path in try CardListing.subpaths(of: root.appendingPathComponent("BCDx36HP")) where !path.contains("._") {
            try CardIO.stripExtendedAttributes(root.appendingPathComponent("BCDx36HP/" + path))
        }
        try CardIO.stripExtendedAttributes(root.appendingPathComponent("BCDx36HP"))
        // macOS debris to be cleaned up (written last: stripping s_000001.hpd removes its companion).
        try Data("x".utf8).write(to: root.appendingPathComponent("BCDx36HP/HPDB/._s_000001.hpd"))
        split = try scratchFolder()
        result = try SplitSample.split(into: split)
    }

    func remove() {
        try? FileManager.default.removeItem(at: split)
        if !root.path.hasPrefix("/Volumes") { try? FileManager.default.removeItem(at: root) }
    }

    func hashes(_ paths: [String]) throws -> [String: String] {
        var out: [String: String] = [:]
        for path in paths { out[path] = try CardBackup.sha256(of: scanner.appendingPathComponent(path)) }
        return out
    }

    /// The card holds exactly the new database, the avoid list, nothing else of ours.
    func expectNewDatabase() throws {
        #expect(try CardListing.names(in: hpdb) == ["hpdb.cfg", "s_000000.hpd", "s_000001.avd", "s_000001.hpd", "s_000019.hpd"])
        for file in result.files {
            #expect(try Data(contentsOf: hpdb.appendingPathComponent(file.name)) == Data(contentsOf: split.appendingPathComponent(file.name)))
        }
        #expect(try Data(contentsOf: hpdb.appendingPathComponent("s_000001.avd")) == Self.avoidList)
        let names = try CardListing.names(in: scanner)
        #expect(!names.contains("app_data.cfg"))
        #expect(names.filter { $0.hasPrefix("HPDB") } == ["HPDB"])
    }

    func expectOldDatabase() throws {
        #expect(try CardListing.names(in: hpdb) == ["._s_000001.hpd", "hpdb.cfg", "s_000001.avd", "s_000001.hpd", "s_000005.hpd"])
        #expect(try String(contentsOf: hpdb.appendingPathComponent("hpdb.cfg"), encoding: .ascii).contains("03/14/2021"))
        #expect(try CardListing.names(in: scanner).filter { $0.hasPrefix("HPDB") } == ["HPDB"])
    }
}

@Suite("Database writer")
struct DatabaseWriterTests {
    @Test("Plan: what changes, the avoid list kept, metadata and app_data.cfg removed; nothing written")
    func plan() throws {
        let card = try SmallCard()
        defer { card.remove() }
        let plan = try DatabaseWriter.check(split: card.split, result: card.result, card: card.scanner)
        #expect(plan.changes == [
            "replace HPDB/hpdb.cfg (database 03/14/2021 17:00:02 -> 10/05/2025 17:00:01)",
            "replace 1 state files",
            "add     HPDB/s_000000.hpd", "add     HPDB/s_000019.hpd",
            "remove  HPDB/s_000005.hpd",
            "keep    1 avoid lists (HPDB/s_*.avd), unchanged",
            "remove  HPDB/._s_000001.hpd (macOS metadata)",
            "delete  app_data.cfg (the scanner rebuilds it; File Specification)",
        ])
        #expect(plan.keptAvoidLists == ["s_000001.avd"])
        #expect(plan.recovery == nil)
        try card.expectOldDatabase()
    }

    @Test("Install: the new database, the avoid list unchanged, every other file untouched")
    func install() throws {
        let card = try SmallCard()
        defer { card.remove() }
        let before = try card.hashes(Array(SmallCard.untouched.keys))
        try DatabaseWriter.install(split: card.split, result: card.result, card: card.scanner)
        try card.expectNewDatabase()
        #expect(try card.hashes(Array(SmallCard.untouched.keys)) == before)
        #expect(try DatabaseWriter.recoveryNeeded(card.scanner) == nil)
    }

    @Test("Anything unknown in HPDB is refused before the card is touched")
    func unknownFile() throws {
        let card = try SmallCard()
        defer { card.remove() }
        try Data().write(to: card.hpdb.appendingPathComponent("notes.txt"))
        #expect(throws: DatabaseWriteError.unexpectedFile("HPDB/notes.txt")) {
            try DatabaseWriter.install(split: card.split, result: card.result, card: card.scanner)
        }
        #expect(try CardListing.names(in: card.scanner).filter { $0.hasPrefix("HPDB") } == ["HPDB"])
    }

    @Test("A split folder that changed since the split is refused, and the staging folder removed")
    func splitChanged() throws {
        let card = try SmallCard()
        defer { card.remove() }
        // Same size, other bytes: passes the size check in `check`, caught by the hash while staging.
        let url = card.split.appendingPathComponent("s_000019.hpd")
        var bytes = try Data(contentsOf: url)
        bytes[bytes.count - 3] ^= 0x01
        try bytes.write(to: url)
        #expect(throws: DatabaseWriteError.splitChanged("s_000019.hpd")) {
            try DatabaseWriter.install(split: card.split, result: card.result, card: card.scanner)
        }
        try card.expectOldDatabase()
        // An extra file: refused in `check`.
        try Data().write(to: card.split.appendingPathComponent("extra.hpd"))
        #expect(throws: DatabaseWriteError.splitChanged(card.split.lastPathComponent)) {
            try DatabaseWriter.check(split: card.split, result: card.result, card: card.scanner)
        }
    }

    @Test("Interrupted at any step: the card holds the whole old or the whole new database, and a rerun completes",
          arguments: DatabaseWriter.Step.allCases)
    func interrupted(at step: DatabaseWriter.Step) throws {
        let card = try SmallCard()
        defer { card.remove() }
        #expect(throws: SimulatedInterruption(step)) {
            try DatabaseWriter.install(split: card.split, result: card.result, card: card.scanner) {
                if $0 == step { throw SimulatedInterruption(step) }
            }
        }
        let expected: DatabaseWriter.Recovery = switch step {
        case .stagingStarted, .stagingWritten, .ready: .discardStaging
        case .oldMovedAside: .completeSwap
        case .swapped, .appDataDeleted: .finishCleanup
        }
        #expect(try DatabaseWriter.recoveryNeeded(card.scanner) == expected)
        #expect(try DatabaseWriter.recover(card.scanner) == expected)
        #expect(try DatabaseWriter.recoveryNeeded(card.scanner) == nil)
        if expected == .discardStaging {
            try card.expectOldDatabase()
        } else {
            try card.expectNewDatabase()
        }
        // A rerun (which also recovers by itself) always ends with the new database.
        try DatabaseWriter.install(split: card.split, result: card.result, card: card.scanner)
        try card.expectNewDatabase()
    }

    @Test("A rerun right after an interruption recovers first, without a separate recover call")
    func rerunRecovers() throws {
        let card = try SmallCard()
        defer { card.remove() }
        #expect(throws: SimulatedInterruption(.oldMovedAside)) {
            try DatabaseWriter.install(split: card.split, result: card.result, card: card.scanner) {
                if $0 == .oldMovedAside { throw SimulatedInterruption(.oldMovedAside) }
            }
        }
        let plan = try DatabaseWriter.check(split: card.split, result: card.result, card: card.scanner)
        #expect(plan.recovery == .completeSwap)
        try DatabaseWriter.install(split: card.split, result: card.result, card: card.scanner)
        try card.expectNewDatabase()
    }

    @Test("Only the old folder left: it is put back")
    func restoreOld() throws {
        let card = try SmallCard()
        defer { card.remove() }
        try DatabaseWriter.rename(card.hpdb, to: card.scanner.appendingPathComponent(DatabaseWriter.oldName))
        #expect(try DatabaseWriter.recover(card.scanner) == .restoreOld)
        try card.expectOldDatabase()
    }

    @Test("Working folders MacSDS would never leave together are refused")
    func inconsistent() throws {
        let card = try SmallCard()
        defer { card.remove() }
        for name in [DatabaseWriter.readyName, DatabaseWriter.oldName] {
            try FileManager.default.createDirectory(at: card.scanner.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        #expect(throws: DatabaseWriteError.inconsistent(["HPDB", DatabaseWriter.oldName, DatabaseWriter.readyName])) {
            try DatabaseWriter.recover(card.scanner)
        }
    }
}

/// The same on a real FAT32 volume, where macOS adds AppleDouble files and FileManager hides them.
@Suite("Database writer on FAT32", .serialized, .enabled(if: FATImage.available))
struct DatabaseWriterFATTests {
    @Test("Install leaves no AppleDouble file and no working folder anywhere in BCDx36HP")
    func clean() throws {
        let fat = try FATImage()
        let card = try SmallCard(on: fat.mount)
        defer { card.remove() }
        try DatabaseWriter.install(split: card.split, result: card.result, card: card.scanner)
        try card.expectNewDatabase()
        let all = try CardListing.subpaths(of: card.scanner)
        #expect(all.filter { ($0 as NSString).lastPathComponent.hasPrefix("._") }.isEmpty, "\(all)")
    }

    @Test("Interrupted mid-swap on FAT32, then recovered", arguments: [DatabaseWriter.Step.oldMovedAside, .ready])
    func interrupted(at step: DatabaseWriter.Step) throws {
        let fat = try FATImage()
        let card = try SmallCard(on: fat.mount)
        defer { card.remove() }
        #expect(throws: SimulatedInterruption(step)) {
            try DatabaseWriter.install(split: card.split, result: card.result, card: card.scanner) {
                if $0 == step { throw SimulatedInterruption(step) }
            }
        }
        try DatabaseWriter.recover(card.scanner)
        if step == .ready { try card.expectOldDatabase() } else { try card.expectNewDatabase() }
    }

    @Test("Not enough free space is refused before anything is written")
    func noSpace() throws {
        let fat = try FATImage()
        let card = try SmallCard(on: fat.mount)
        defer { card.remove() }
        let free = try DatabaseWriter.availableBytes(card.scanner)
        // Leave less than the split needs: ~1 MB of slack is required on top of the files.
        try Data(count: Int(free) - 512 * 1024).write(to: fat.mount.appendingPathComponent("filler.bin"))
        #expect {
            try DatabaseWriter.install(split: card.split, result: card.result, card: card.scanner)
        } throws: { error in
            if case .notEnoughSpace = error as? DatabaseWriteError { true } else { false }
        }
        try card.expectOldDatabase()
    }
}

/// A full card copy and the newest real master: the update as it will run in Home session 2.
@Suite("Database update on a card copy", .serialized, .enabled(if: LocalCards.available && LocalMaster.available),
       .timeLimit(.minutes(5)))
struct DatabaseUpdateCardTests {
    @Test("Backup, then install: new date, same favorites, profile and firmware; restore brings the old database back",
          arguments: LocalCards.all)
    func update(card source: URL) throws {
        let files = FileManager.default
        let root = try scratchFolder()
        defer { try? files.removeItem(at: root) }
        // The card without recordings and logs (the backup skips them too).
        let copy = root.appendingPathComponent("card", isDirectory: true)
        try files.createDirectory(at: copy, withIntermediateDirectories: true)
        try files.copyItem(at: source.appendingPathComponent("BCDx36HP"), to: copy.appendingPathComponent("BCDx36HP"))
        for name in CardBackup.excludedFolders { try? files.removeItem(at: copy.appendingPathComponent("BCDx36HP/" + name)) }
        let card = try ScannerCard(at: copy)
        let outside = try CardListing.subpaths(of: card.folder).filter {
            !$0.hasPrefix("HPDB") && $0 != "app_data.cfg" && !$0.hasPrefix(".")
        }
        var before: [String: String] = [:]
        for path in outside where !isDirectory(card.folder.appendingPathComponent(path)) {
            before[path] = try CardBackup.sha256(of: card.folder.appendingPathComponent(path))
        }

        let master = LocalMaster.files.last!
        let split = root.appendingPathComponent("split", isDirectory: true)
        try files.createDirectory(at: split, withIntermediateDirectories: true)
        let result = try HPDBSplitter.split(master: master, into: split)
        let (backup, _) = try CardUpdate.applyDatabase(split: split, result: result, card: card,
                                                       backups: root.appendingPathComponent("backups"))

        let updated = try ScannerCard(at: copy)
        #expect(updated.databaseDateModified == result.dateModified)
        for (path, hash) in before {
            #expect(try CardBackup.sha256(of: updated.folder.appendingPathComponent(path)) == hash, "\(path) changed")
        }
        #expect(try DatabaseWriter.recoveryNeeded(updated.folder) == nil)

        // The backup taken first puts the old database back.
        try backup.restore(to: copy)
        #expect(try ScannerCard(at: copy).databaseDateModified == card.databaseDateModified)
    }

    func isDirectory(_ url: URL) -> Bool {
        var flag: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &flag) && flag.boolValue
    }
}
