import Foundation

/// Card writes as the CLI and app do them: every refusal first, then a verified backup, then the write.
public enum CardUpdate {
    /// Stages one firmware image on `card` (see `stageFirmware(_:card:...)`).
    public static func stageFirmware(
        _ download: URL, as image: FirmwareImage, expectedSize: Int64, card: ScannerCard,
        pins: [String: PinnedImage] = PinnedFirmware.images, trustUnpinned: Bool = false,
        confirmations: FamilyConfirmations, backups: URL, allowDowngrade: Bool = false
    ) throws -> (backup: CardBackup, staged: URL) {
        let result = try stageFirmware([StagingItem(download, as: image, expectedSize: expectedSize)], card: card,
                                       pins: pins, trustUnpinned: trustUnpinned, confirmations: confirmations,
                                       backups: backups, allowDowngrade: allowDowngrade)
        return (result.backup, result.staged[0])
    }

    /// Stages a MAIN, a SUB, or one of each on `card` after backing the card up into `backups`. A
    /// refused update makes no backup and writes nothing.
    public static func stageFirmware(
        _ items: [StagingItem], card: ScannerCard,
        pins: [String: PinnedImage] = PinnedFirmware.images, trustUnpinned: Bool = false,
        confirmations: FamilyConfirmations, backups: URL, allowDowngrade: Bool = false
    ) throws -> (backup: CardBackup, staged: [URL]) {
        let target = try FirmwareTarget(card: card, confirmations: confirmations)
        _ = try FirmwareStager.check(items, to: target, pins: pins, trustUnpinned: trustUnpinned, allowDowngrade: allowDowngrade)
        let backup = try CardBackup.create(from: card, into: backups)
        try backup.verify()
        let staged = try FirmwareStager.stage(items, to: target, pins: pins, trustUnpinned: trustUnpinned,
                                              allowDowngrade: allowDowngrade)
        return (backup, staged)
    }

    /// Installs a split master database on `card` after backing the card up into `backups`. A refused
    /// install makes no backup and writes nothing. An interrupted earlier install is recovered first
    /// (after the backup, which then holds the card as it was found).
    public static func applyDatabase(
        split folder: URL, result: HPDBSplitter.Result, card: ScannerCard, backups: URL
    ) throws -> (backup: CardBackup, plan: DatabaseWriter.Plan) {
        try card.requireRealInfo()
        _ = try DatabaseWriter.check(split: folder, result: result, card: card.folder)
        let backup = try CardBackup.create(from: card, into: backups)
        try backup.verify()
        let plan = try DatabaseWriter.install(split: folder, result: result, card: card.folder)
        return (backup, plan)
    }
}
