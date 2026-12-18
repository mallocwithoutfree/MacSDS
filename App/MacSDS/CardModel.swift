import AppKit
import Observation
import SDSCard

/// Everything the card screen shows and does for one card. No view does I/O: card reads, the server,
/// splitting and writing all run off the main actor, and the view observes this model.
@MainActor @Observable
final class CardModel {
    let root: URL
    let isVolume: Bool

    private(set) var card: ScannerCard?
    private(set) var loadError: String?
    private(set) var recovery: DatabaseWriter.Recovery?
    private(set) var favorites: FavoritesCatalog?
    private(set) var favoritesError: String?
    private(set) var backups: [CardBackup] = []
    private(set) var family: FirmwareFamily?
    private(set) var server: ServerState = .notChecked

    /// What is running now ("Downloading the master database…"); nil when idle.
    private(set) var busy: String?
    /// A write waiting for the user's go, shown as a sheet.
    var pending: PendingWrite?
    /// A finished write, shown as a sheet that offers to eject.
    var finished: Finished?
    var errorMessage: String?
    private(set) var log: [LogLine] = []

    enum ServerState {
        case notChecked
        case checking
        case failed(String)
        case checked(Listing)
    }

    struct Listing {
        var master: MasterFile?
        /// What a default firmware update would stage (empty: the card has the newest of both).
        var firmwareUpdates: [FirmwareImage]
        var newestMain: FirmwareImage?
        var newestSub: FirmwareImage?
    }

    struct LogLine: Identifiable {
        let id = UUID()
        let time: Date
        let text: String
    }

    struct Finished: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
    }

    enum PendingWrite: Identifiable {
        case database(DatabasePrep)
        case firmware(FirmwarePrep)
        case restore(CardBackup, CardBackup.RestorePlan)

        var id: String {
            switch self {
            case .database: "database"
            case .firmware: "firmware"
            case let .restore(backup, _): "restore-\(backup.folder.path)"
            }
        }
    }

    struct DatabasePrep {
        let master: String
        let split: URL
        let result: HPDBSplitter.Result
        let plan: DatabaseWriter.Plan
    }

    struct FirmwarePrep {
        let items: [StagingItem]
        let steps: [String]
        let plan: FirmwareStager.Plan
    }

    init(root: URL, isVolume: Bool) {
        self.root = root
        self.isVolume = isVolume
        reload()
    }

    var scannerFolder: URL {
        root.lastPathComponent == ScannerCard.folderName ? root : root.appendingPathComponent(ScannerCard.folderName, isDirectory: true)
    }

    /// The scanner rewrote scanner.inf with placeholders (seen on the test SDS100, 2026-12-16); a normal
    /// boot puts the real values back.
    var hasPlaceholderInfo: Bool {
        guard let info = card?.info else { return false }
        return info.hasPlaceholders
    }

    // MARK: Reading

    func reload() {
        do {
            recovery = try DatabaseWriter.recoveryNeeded(scannerFolder)
        } catch {
            recovery = nil
        }
        do {
            let card = try ScannerCard(at: root)
            self.card = card
            loadError = nil
            do {
                favorites = try FavoritesCatalog.read(card: card)
                favoritesError = nil
            } catch {
                favorites = nil
                favoritesError = Self.describe(error)
            }
            backups = CardBackup.list(model: card.info.model, esn: card.info.esn)
            family = try? FamilyConfirmations(file: FamilyConfirmations.defaultFile)
                .family(model: card.info.model, esn: card.info.esn)
            if case let .checked(listing) = server {
                server = .checked(recomputed(listing))
            }
        } catch {
            card = nil
            loadError = recovery == nil ? Self.describe(error)
                : "An earlier database update on this card was interrupted. Recover it first."
        }
    }

    /// Reads Uniden's server listing: newest master and firmware.
    func checkServer() async {
        server = .checking
        do {
            let names = try await UpdateServer.withSession { try await $0.names() }
            server = .checked(recomputed(Listing(master: MasterFile.newest(among: names), firmwareUpdates: [],
                                                 newestMain: nil, newestSub: nil), names: names))
            serverNames = names
        } catch {
            server = .failed(Self.describe(error))
        }
    }

    @ObservationIgnored private var serverNames: [String] = []

    private func recomputed(_ listing: Listing, names: [String]? = nil) -> Listing {
        let names = names ?? serverNames
        var listing = listing
        guard let card, let family else {
            listing.firmwareUpdates = []
            listing.newestMain = nil
            listing.newestSub = nil
            return listing
        }
        listing.newestMain = FirmwareImage.newest(.main, for: family, among: names)
        listing.newestSub = FirmwareImage.newest(.sub, for: family, among: names)
        if let target = try? FirmwareTarget(card: card, confirmations: FamilyConfirmations(file: FamilyConfirmations.defaultFile)) {
            listing.firmwareUpdates = FirmwareImage.updates(for: family, target: target, among: names)
        } else {
            listing.firmwareUpdates = []
        }
        return listing
    }

    var databaseUpdateAvailable: Bool {
        guard case let .checked(listing) = server, let master = listing.master, let card else { return false }
        return (try? master.isNewer(thanCardDate: card.databaseDateModified)) ?? false
    }

    // MARK: Family

    func confirm(_ family: FirmwareFamily) {
        guard let card else { return }
        do {
            var confirmations = try FamilyConfirmations(file: FamilyConfirmations.defaultFile)
            try confirmations.confirm(family, model: card.info.model, esn: card.info.esn)
            note("Confirmed: this \(card.info.model) is \(family.name) (\(family.region.rawValue)).")
            reload()
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    // MARK: Database update

    func prepareDatabaseUpdate() async {
        guard let card, busy == nil else { return }
        do {
            busy = "Checking Uniden's server…"
            let (url, summary) = try await UpdateServer.withSession { server in
                let names = try await server.names()
                guard let newest = MasterFile.newest(among: names) else { throw Message("There is no master database on Uniden's server.") }
                self.busy = "Downloading \(newest.fileName)…"
                return try await server.fetchMaster(newest, into: UpdateServer.defaultDownloads)
            }
            busy = "Preparing the card's database (\(summary.recordCount.formatted()) records)…"
            let prep = try await Task.detached(priority: .userInitiated) {
                let split = FileManager.default.temporaryDirectory.appendingPathComponent("MacSDS-split-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: split, withIntermediateDirectories: true)
                do {
                    let result = try HPDBSplitter.split(master: url, into: split)
                    if let new = result.date, let old = card.databaseDate, new <= old {
                        throw Message("The card already has database \(card.databaseDateModified); the newest master is \(result.dateModified).")
                    }
                    let plan = try DatabaseWriter.check(split: split, result: result, card: card.folder)
                    return DatabasePrep(master: url.lastPathComponent, split: split, result: result, plan: plan)
                } catch {
                    try? FileManager.default.removeItem(at: split)
                    throw error
                }
            }.value
            busy = nil
            pending = .database(prep)
        } catch {
            busy = nil
            errorMessage = Self.describe(error)
        }
    }

    func applyDatabase(_ prep: DatabasePrep) async {
        guard let card else { return }
        pending = nil
        busy = "Backing up the card, then writing the new database…"
        do {
            let backup = try await Task.detached(priority: .userInitiated) {
                defer { try? FileManager.default.removeItem(at: prep.split) }
                return try CardUpdate.applyDatabase(split: prep.split, result: prep.result, card: card,
                                                    backups: CardBackup.defaultLocation).backup
            }.value
            busy = nil
            note("Backed up and verified: \(backup.folder.lastPathComponent).")
            note("Database \(prep.result.dateModified) installed and checked.")
            reload()
            finished = Finished(title: "Database \(Self.day(prep.result.dateModified)) installed",
                                detail: "The card was backed up first. The scanner's first boot takes about a minute while it loads the new database.")
        } catch {
            busy = nil
            errorMessage = Self.describe(error)
            reload()
        }
    }

    func cancel(_ pending: PendingWrite) {
        if case let .database(prep) = pending {
            try? FileManager.default.removeItem(at: prep.split)
        }
        self.pending = nil
    }

    // MARK: Firmware

    func prepareFirmware() async {
        guard let card, let family, busy == nil else { return }
        do {
            let confirmations = try FamilyConfirmations(file: FamilyConfirmations.defaultFile)
            let target = try FirmwareTarget(card: card, confirmations: confirmations)
            busy = "Checking Uniden's server…"
            let items = try await UpdateServer.withSession { server in
                let names = try await server.names()
                var items: [StagingItem] = []
                for image in FirmwareImage.updates(for: family, target: target, among: names) {
                    self.busy = "Downloading \(image.fileName)…"
                    let fetched = try await server.fetch(image.fileName, into: UpdateServer.defaultDownloads,
                                                         pin: PinnedFirmware.images[image.fileName])
                    items.append(StagingItem(fetched.url, as: image, expectedSize: fetched.size))
                }
                return items
            }
            busy = nil
            guard !items.isEmpty else {
                note("MAIN \(card.info.firmwareVersion) and SUB \(card.info.subCPUVersion) are the newest on Uniden's server.")
                return
            }
            let plan = try FirmwareStager.check(items, to: target, trustUnpinned: false, allowDowngrade: false)
            let steps = items.map { item in
                item.image.kind == .main ? "MAIN \(card.info.firmwareVersion) → \(item.image.version)"
                                         : "SUB \(card.info.subCPUVersion) → \(item.image.version)"
            }
            pending = .firmware(FirmwarePrep(items: items, steps: steps, plan: plan))
        } catch {
            busy = nil
            errorMessage = Self.describe(error)
        }
    }

    func stageFirmware(_ prep: FirmwarePrep) async {
        guard let card else { return }
        pending = nil
        busy = "Backing up the card, then staging the firmware…"
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let confirmations = try FamilyConfirmations(file: FamilyConfirmations.defaultFile)
                return try CardUpdate.stageFirmware(prep.items, card: card, trustUnpinned: false,
                                                    confirmations: confirmations, backups: CardBackup.defaultLocation,
                                                    allowDowngrade: false)
            }.value
            busy = nil
            note("Backed up and verified: \(result.backup.folder.lastPathComponent).")
            for url in result.staged { note("Staged \(url.lastPathComponent).") }
            reload()
            finished = Finished(title: "Firmware staged",
                                detail: "Put the card in the scanner and power it on. It installs \(prep.steps.joined(separator: " and ")), restarts and deletes the files. Do not power it off while it installs.")
        } catch {
            busy = nil
            errorMessage = Self.describe(error)
            reload()
        }
    }

    // MARK: Backups

    func backUpNow() async {
        guard let card, busy == nil else { return }
        busy = "Backing up the card…"
        do {
            let backup = try await Task.detached(priority: .userInitiated) {
                let backup = try CardBackup.create(from: card, into: CardBackup.defaultLocation)
                try backup.verify()
                return backup
            }.value
            busy = nil
            note("Backed up and verified: \(backup.folder.lastPathComponent) (\(backup.info.fileCount) files).")
            reload()
        } catch {
            busy = nil
            errorMessage = Self.describe(error)
        }
    }

    func prepareRestore(_ backup: CardBackup) async {
        guard busy == nil else { return }
        busy = "Checking the backup…"
        let root = self.root
        do {
            let plan = try await Task.detached(priority: .userInitiated) {
                try backup.verify()
                return try backup.plan(restoringTo: root)
            }.value
            busy = nil
            if plan.write.isEmpty && plan.delete.isEmpty {
                note("The card already matches the backup from \(Self.created(backup)).")
            } else {
                pending = .restore(backup, plan)
            }
        } catch {
            busy = nil
            errorMessage = Self.describe(error)
        }
    }

    func restore(_ backup: CardBackup) async {
        pending = nil
        busy = "Restoring the backup from \(Self.created(backup))…"
        let root = self.root
        do {
            let plan = try await Task.detached(priority: .userInitiated) { try backup.restore(to: root) }.value
            busy = nil
            note("Restored \(Self.created(backup)): \(plan.write.count) written, \(plan.delete.count) deleted.")
            reload()
            finished = Finished(title: "Backup restored", detail: "The card matches the backup from \(Self.created(backup)).")
        } catch {
            busy = nil
            errorMessage = Self.describe(error)
            reload()
        }
    }

    func recover() async {
        busy = "Recovering the interrupted update…"
        let folder = scannerFolder
        do {
            let done = try await Task.detached(priority: .userInitiated) { try DatabaseWriter.recover(folder) }.value
            busy = nil
            if let done { note("Recovered: \(Self.describe(done))") }
            reload()
        } catch {
            busy = nil
            errorMessage = Self.describe(error)
        }
    }

    // MARK: Eject

    func eject() {
        guard isVolume else { return }
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: root)
        } catch {
            errorMessage = "The card did not eject (\(error.localizedDescription)). Eject it in Finder before removing it."
        }
    }

    func revealBackups() {
        let folder = backups.first?.folder.deletingLastPathComponent() ?? CardBackup.defaultLocation
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    // MARK: Helpers

    private func note(_ text: String) {
        log.insert(LogLine(time: Date(), text: text), at: 0)
    }

    struct Message: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func describe(_ error: Error) -> String {
        // Apple's errors carry a localized description; SDSCard's describe themselves.
        let domain = (error as NSError).domain
        if [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSURLErrorDomain, NSOSStatusErrorDomain].contains(domain) {
            return error.localizedDescription
        }
        return String(describing: error)
    }

    static func describe(_ recovery: DatabaseWriter.Recovery) -> String {
        switch recovery {
        case .discardStaging: "its unfinished copy is deleted; the card's database was not changed."
        case .completeSwap: "the new database was complete and checked; the swap is finished."
        case .finishCleanup: "the new database is in place; the clean-up is finished."
        case .restoreOld: "only the old database folder was left; it is put back."
        }
    }

    /// "12/13/2026 08:00:00" -> "12/13/2026".
    static func day(_ dateModified: String) -> String {
        String(dateModified.split(separator: " ").first ?? Substring(dateModified))
    }

    static func created(_ backup: CardBackup) -> String {
        // Stamped like the backup's folder name: 2026-12-17T03-32-05Z (UTC).
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        if let date = formatter.date(from: backup.info.created) ?? ISO8601DateFormatter().date(from: backup.info.created) {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        return backup.info.created
    }
}
