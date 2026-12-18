import Foundation
import Testing
@testable import SDSCard

/// On a scratch copy of the test SDS100 card (home Mac only).
@Suite("Firmware update on a card copy: backup first", .enabled(if: LocalCards.available))
struct FirmwareUpdateCardTests {
    let files = FileManager.default
    /// Older than 1.23.20, so it has no SUB requirement: the test cards have SUB 1.02.01.
    let image = FirmwareImage(fileName: "SDS-100_V1_23_15.bin")!

    func scratch(_ image: FirmwareImage? = nil) throws -> (card: ScannerCard, confirmations: FamilyConfirmations, download: URL, root: URL) {
        let image = image ?? self.image
        let card = try ScannerCard(at: LocalCards.scratchCopy(of: #require(LocalCards.card("sds100"))))
        let root = files.temporaryDirectory.appendingPathComponent("MacSDS-fwu-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let confirmations = try FamilyConfirmations(file: root.appendingPathComponent("families.json"))
        let download = root.appendingPathComponent(image.fileName)
        try Data(repeating: 0xA5, count: 4096).write(to: download)
        return (card, confirmations, download, root)
    }

    @Test("Backs the card up, verifies the backup, then stages")
    func backupThenStage() throws {
        var (card, confirmations, download, root) = try scratch()
        defer { try? files.removeItem(at: root); try? files.removeItem(at: card.root) }
        try confirmations.confirm(FirmwareFamily.named("SDS-100")!, model: "SDS100", esn: card.info.esn)
        let result = try CardUpdate.stageFirmware(download, as: image, expectedSize: 4096, card: card, pins: pinned(download),
                                                  confirmations: confirmations, backups: root.appendingPathComponent("backups"))
        try result.backup.verify()
        #expect(!result.backup.hashes.keys.contains { $0.hasSuffix(".bin") })
        #expect(try CardListing.names(in: card.folder.appendingPathComponent("firmware")).contains(image.fileName))
    }

    @Test("A refused update makes no backup and writes nothing")
    func refusedNoBackup() throws {
        let (card, confirmations, download, root) = try scratch()
        defer { try? files.removeItem(at: root); try? files.removeItem(at: card.root) }
        let backups = root.appendingPathComponent("backups")
        #expect(throws: FirmwareError.familyNotConfirmed(model: "SDS100")) {
            try CardUpdate.stageFirmware(download, as: image, expectedSize: 4096, card: card, pins: pinned(download),
                                         confirmations: confirmations, backups: backups)
        }
        #expect(!files.fileExists(atPath: backups.path))
    }

    @Test("The newest pair, MAIN 1.26.01 and SUB 1.03.15, is staged together after a verified backup")
    func pair() throws {
        let newest = FirmwareImage(fileName: "SDS-100_V1_26_01.bin")!
        let sub = FirmwareImage(fileName: "SDS-100-SUB_V1_03_15.firm")!
        var (card, confirmations, download, root) = try scratch(newest)
        defer { try? files.removeItem(at: root); try? files.removeItem(at: card.root) }
        // The scratch copy has no firmware tables; copy them in to show staging leaves them alone.
        let original = try #require(LocalCards.card("sds100")).appendingPathComponent("BCDx36HP/firmware")
        let tables = ["CityTable_V1_00_00.dat", "ZipTable_V1_00_00.dat"]
        for table in tables {
            try files.copyItem(at: original.appendingPathComponent(table),
                               to: card.folder.appendingPathComponent("firmware/" + table))
        }
        let subDownload = root.appendingPathComponent(sub.fileName)
        try subContainerBytes().write(to: subDownload)
        try confirmations.confirm(FirmwareFamily.named("SDS-100")!, model: "SDS100", esn: card.info.esn)
        let pins = pinned(download).merging(pinned(subDownload)) { $1 }
        let result = try CardUpdate.stageFirmware(
            [StagingItem(download, as: newest, expectedSize: 4096), StagingItem(subDownload, as: sub, expectedSize: 4096)],
            card: card, pins: pins, confirmations: confirmations, backups: root.appendingPathComponent("backups"))
        try result.backup.verify()
        let firmware = try CardListing.names(in: card.folder.appendingPathComponent("firmware"))
        #expect(firmware == ["CityTable_V1_00_00.dat", sub.fileName, newest.fileName, "ZipTable_V1_00_00.dat"].sorted())
        // The tables are untouched (Uniden: the scanner does not start without them).
        for table in tables {
            #expect(try Data(contentsOf: card.folder.appendingPathComponent("firmware/" + table))
                == Data(contentsOf: original.appendingPathComponent(table)))
        }
    }

    @Test("The newest MAIN (1.26.01) is refused on the test card: it needs SUB 1.03.15, the card has 1.02.01")
    func subTooOld() throws {
        let newest = FirmwareImage(fileName: "SDS-100_V1_26_01.bin")!
        var (card, confirmations, download, root) = try scratch(newest)
        defer { try? files.removeItem(at: root); try? files.removeItem(at: card.root) }
        try confirmations.confirm(FirmwareFamily.named("SDS-100")!, model: "SDS100", esn: card.info.esn)
        let backups = root.appendingPathComponent("backups")
        #expect(throws: FirmwareError.subTooOld(main: "1.26.01", needs: "1.03.15", installed: "1.02.01")) {
            try CardUpdate.stageFirmware(download, as: newest, expectedSize: 4096, card: card, pins: pinned(download),
                                         confirmations: confirmations, backups: backups)
        }
        #expect(!files.fileExists(atPath: backups.path))
        #expect(!(try CardListing.names(in: card.folder.appendingPathComponent("firmware")).contains { $0.hasSuffix(".bin") }))
    }
}
