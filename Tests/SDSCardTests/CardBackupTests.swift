import Foundation
import Testing
@testable import SDSCard

@Suite("Card backup and restore", .enabled(if: LocalCards.available))
struct CardBackupTests {
    let files = FileManager.default
    let when = Date(timeIntervalSince1970: 1_797_400_000)

    /// A scratch card (small files of the test SDS100 card plus one state file) and an empty backups folder.
    /// The recording is hand-made: it only has to exist, to prove recordings are left out.
    func scratch() throws -> (card: URL, backups: URL) {
        let real = try #require(LocalCards.card("sds100"))
        let card = try LocalCards.scratchCopy(of: real)
        try files.copyItem(at: real.appendingPathComponent("BCDx36HP/HPDB/s_000004.hpd"),
                           to: card.appendingPathComponent("BCDx36HP/HPDB/s_000004.hpd"))
        let recording = card.appendingPathComponent("BCDx36HP/audio/user_rec/4D786CA/2018-11-24_13-37-24.wav")
        try files.createDirectory(at: recording.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("RIFF".utf8).write(to: recording)
        try Data([0]).write(to: card.appendingPathComponent("BCDx36HP/.DS_Store"))
        let backups = files.temporaryDirectory.appendingPathComponent("MacSDS-backups-\(UUID().uuidString)")
        return (card, backups)
    }

    func cleanup(_ urls: URL...) { for url in urls { try? files.removeItem(at: url) } }

    @Test("A backup holds every card file except recordings and macOS metadata, with hashes")
    func backup() throws {
        let (card, backups) = try scratch()
        defer { cleanup(card, backups) }
        let backup = try CardBackup.create(from: ScannerCard(at: card), into: backups, now: when)

        #expect(backup.folder.deletingLastPathComponent().lastPathComponent.hasPrefix("SDS100-"))
        #expect(backup.folder.lastPathComponent == "2026-12-16T05-46-40Z")
        #expect(backup.hashes.keys.sorted() == [
            "BCDx36HP/HPDB/hpdb.cfg", "BCDx36HP/HPDB/s_000004.hpd", "BCDx36HP/favorites_lists/f_list.cfg",
            "BCDx36HP/profile.cfg", "BCDx36HP/scanner.inf",
        ])
        #expect(backup.info.model == "SDS100")
        #expect(backup.info.databaseDateModified == "03/06/2022 17:00:01")
        #expect(backup.info.fileCount == 5)
        let leftovers = try files.contentsOfDirectory(atPath: backup.folder.deletingLastPathComponent().path)
        #expect(leftovers == [backup.folder.lastPathComponent])  // no .partial left behind
        try backup.verify()

        // The manifest is in shasum's format: check one line against shasum itself.
        let manifest = try String(contentsOf: backup.folder.appendingPathComponent("manifest.sha256"), encoding: .utf8)
        let shasum = Process()
        shasum.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        shasum.arguments = ["-a", "256", "-c", "--quiet", "manifest.sha256"]
        shasum.currentDirectoryURL = backup.folder
        try shasum.run()
        shasum.waitUntilExit()
        #expect(shasum.terminationStatus == 0)
        #expect(manifest.split(separator: "\n").count == 5)
    }

    @Test("Backing up a whole real card (read-only) gives 76 files that verify")
    func wholeCard() throws {
        let backups = files.temporaryDirectory.appendingPathComponent("MacSDS-backups-\(UUID().uuidString)")
        defer { cleanup(backups) }
        let backup = try CardBackup.create(from: ScannerCard(at: #require(LocalCards.card("sds200"))), into: backups)
        #expect(backup.info.fileCount == 76)
        #expect(backup.info.byteCount > 40_000_000)
        try backup.verify()
    }

    @Test("A second backup in the same second is refused; a partial backup cannot be opened")
    func existsAndPartial() throws {
        let (card, backups) = try scratch()
        defer { cleanup(card, backups) }
        let backup = try CardBackup.create(from: ScannerCard(at: card), into: backups, now: when)
        #expect(throws: BackupError.exists(backup.folder.path)) {
            try CardBackup.create(from: ScannerCard(at: card), into: backups, now: when)
        }
        let partial = backup.folder.deletingLastPathComponent().appendingPathComponent("x.partial")
        #expect(throws: BackupError.incomplete(partial.path)) { try CardBackup(at: partial) }
    }

    @Test("A damaged or padded backup fails verification")
    func damaged() throws {
        let (card, backups) = try scratch()
        defer { cleanup(card, backups) }
        let backup = try CardBackup.create(from: ScannerCard(at: card), into: backups, now: when)
        let profile = backup.filesRoot.appendingPathComponent("BCDx36HP/profile.cfg")
        let original = try Data(contentsOf: profile)
        try (original + Data("X".utf8)).write(to: profile)
        #expect(throws: BackupError.damaged("BCDx36HP/profile.cfg")) { try backup.verify() }
        try original.write(to: profile)
        try backup.verify()
        try Data().write(to: backup.filesRoot.appendingPathComponent("BCDx36HP/extra.cfg"))
        #expect(throws: BackupError.damaged("BCDx36HP/extra.cfg")) { try backup.verify() }
    }

    @Test("Restore rewrites changed files, deletes added ones, restores deleted ones, leaves recordings")
    func restore() throws {
        let (card, backups) = try scratch()
        defer { cleanup(card, backups) }
        let backup = try CardBackup.create(from: ScannerCard(at: card), into: backups, now: when)
        let folder = card.appendingPathComponent("BCDx36HP")

        // What a bad update might leave: a changed file, a new state file, a removed state file.
        try Data("TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\n".utf8)
            .write(to: folder.appendingPathComponent("favorites_lists/f_list.cfg"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("HPDB/s_000999.hpd"))
        try files.removeItem(at: folder.appendingPathComponent("HPDB/s_000004.hpd"))
        let recording = folder.appendingPathComponent("audio/user_rec/4D786CA/2018-11-24_13-37-24.wav")

        let plan = try backup.plan(restoringTo: card)
        #expect(plan.delete == ["BCDx36HP/HPDB/s_000999.hpd"])
        #expect(plan.write.contains("BCDx36HP/HPDB/s_000004.hpd"))
        #expect(plan.unchanged >= 3)

        let done = try backup.restore(to: card)
        #expect(done == plan)
        let again = try backup.plan(restoringTo: card)
        #expect(again.write.isEmpty && again.delete.isEmpty && again.unchanged == 5)
        #expect(files.fileExists(atPath: recording.path))
        #expect(!files.fileExists(atPath: folder.appendingPathComponent("HPDB/s_000999.hpd").path))
    }

    @Test("Restore refuses a card from another scanner")
    func otherScanner() throws {
        let (card, backups) = try scratch()
        defer { cleanup(card, backups) }
        let backup = try CardBackup.create(from: ScannerCard(at: card), into: backups, now: when)
        let inf = card.appendingPathComponent("BCDx36HP/scanner.inf")
        let text = try String(contentsOf: inf, encoding: .ascii)
        let esn = try ScannerCard(at: card).info.esn
        try Data(text.replacingOccurrences(of: esn, with: "00000-000000000-000").utf8).write(to: inf)
        #expect(throws: BackupError.otherScanner("SDS100")) { try backup.restore(to: card) }
    }
}

/// Restore onto a real FAT32 volume, as a scanner card is. Found on the clone, 2026-12-16: a restore
/// left `._profile.cfg`, because files were copied with their extended attributes.
@Suite("Card restore on FAT32", .serialized, .enabled(if: LocalCards.available && FATImage.available))
struct CardRestoreFATTests {
    let files = FileManager.default

    @Test("Restore leaves no AppleDouble file, and deletes the ones a Mac left before")
    func noAppleDouble() throws {
        let fat = try FATImage()
        let card = fat.mount
        let source = try LocalCards.scratchCopy(of: #require(LocalCards.card("sds100")))
        defer { try? files.removeItem(at: source) }
        try files.copyItem(at: source.appendingPathComponent("BCDx36HP"), to: card.appendingPathComponent("BCDx36HP"))
        // As a scanner-written card: no AppleDouble files (the copy above made some).
        let folder = card.appendingPathComponent("BCDx36HP")
        for path in try CardListing.subpaths(of: folder) where (path as NSString).lastPathComponent.hasPrefix("._") {
            try files.removeItem(at: folder.appendingPathComponent(path))
        }
        for path in try CardListing.subpaths(of: folder) {
            try CardIO.stripExtendedAttributes(folder.appendingPathComponent(path))
        }
        let backups = files.temporaryDirectory.appendingPathComponent("MacSDS-backups-\(UUID().uuidString)")
        defer { try? files.removeItem(at: backups) }
        let backup = try CardBackup.create(from: ScannerCard(at: card), into: backups)

        // Changes to undo, and debris a Mac left (written last, so nothing strips it).
        try Data("changed".utf8).write(to: folder.appendingPathComponent("profile.cfg"))
        try Data("TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\nF-List\tx\ty.hpd\r\n".utf8)
            .write(to: folder.appendingPathComponent("favorites_lists/f_list.cfg"))
        try Data([0]).write(to: folder.appendingPathComponent("._scanner.inf"))

        // The writes above may have made `._` files of their own (macOS tags new files on FAT).
        let plan = try backup.plan(restoringTo: card)
        #expect(plan.delete.contains("BCDx36HP/._scanner.inf"))
        #expect(plan.delete.allSatisfy { ($0 as NSString).lastPathComponent.hasPrefix("._") })
        #expect(Set(plan.write) == ["BCDx36HP/profile.cfg", "BCDx36HP/favorites_lists/f_list.cfg"])
        try backup.restore(to: card)
        let left = try CardListing.subpaths(of: folder).filter { ($0 as NSString).lastPathComponent.hasPrefix(".") }
        #expect(left.isEmpty, "left on the card: \(left)")
        let again = try backup.plan(restoringTo: card)
        #expect(again.write.isEmpty && again.delete.isEmpty)
        withExtendedLifetime(fat) {}
    }
}
