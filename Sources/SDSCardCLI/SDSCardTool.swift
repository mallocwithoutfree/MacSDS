import ArgumentParser
import Foundation
import SDSCard

/// Card operations: info, backup, restore, database and firmware updates.
@main
struct SDSCardTool: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sdscard",
        abstract: "Inspect and update an SDS100/SDS200 microSD card.",
        version: SDSCard.version,
        subcommands: [Info.self, Favorites.self, Backup.self, Restore.self, Database.self, Firmware.self]
    )
}

struct Info: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show what is on a scanner card. Reads only.")

    @Argument(help: "The card: a mounted volume (e.g. '/Volumes/NO NAME') or a folder holding a copy.")
    var card: String

    @Flag(help: "Show the scanner's serial number (ESN). Hidden by default: it is private.")
    var showESN = false

    func run() throws {
        let card = try ScannerCard(at: URL(fileURLWithPath: card))
        let info = card.info
        print("Card:      \(card.root.path)")
        print("Model:     \(info.model)")
        print("ESN:       \(showESN ? info.esn : String(repeating: "•", count: 5) + " (--show-esn)")")
        print("Firmware:  \(info.firmwareVersion) (SUB CPU \(info.subCPUVersion))")
        print("Tables:    zip \(info.zipTableVersion), city \(info.cityTableVersion)")
        print("Database:  \(card.databaseDateModified)")
        if info.hasPlaceholders {
            print("Warning:   \(CardError.placeholderInfo(info.placeholderFields))")
        }
        let favorites = try FavoritesCatalog.read(card: card)
        let problems = favorites.lists.filter { $0.problem != nil }.count
        print("Favorites: \(favorites.lists.count) list\(favorites.lists.count == 1 ? "" : "s")"
              + (problems > 0 ? " (\(problems) with problems; see sdscard favorites)" : ""))
    }
}

struct Favorites: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List a card's favorites lists: names, settings and what each holds. Reads only.")

    @Argument(help: "The card: a mounted volume or a folder holding a copy.") var card: String

    func run() throws {
        let card = try ScannerCard(at: URL(fileURLWithPath: card))
        let catalog = try FavoritesCatalog.read(card: card)
        if catalog.lists.isEmpty {
            print("No favorites lists on the \(card.info.model) card.")
        } else {
            print("\(catalog.lists.count) favorites list\(catalog.lists.count == 1 ? "" : "s") on the \(card.info.model) card:")
        }
        for list in catalog.lists {
            print("")
            print("\(list.position). \(list.name.isEmpty ? "(no name)" : list.name)    \(list.fileName)")
            var settings: [String] = []
            if let monitor = list.monitor { settings.append("monitor \(monitor)") }
            if let key = list.quickKey { settings.append("quick key \(key)") }
            if let tag = list.numberTag { settings.append("number tag \(tag)") }
            if let location = list.locationControl { settings.append("location control \(location)") }
            if !settings.isEmpty { print("   " + settings.joined(separator: ", ")) }
            if let contents = list.contents {
                print("   \(count(contents.systems, "system")) (\(contents.conventionalSystems) conventional, \(contents.trunkSystems) trunk), "
                      + "\(count(contents.departments, "department")), \(count(contents.channels, "channel")), \(count(contents.sites, "site"))")
                if !contents.otherRecords.isEmpty {
                    print("   also: " + contents.otherRecords.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", "))
                }
            }
            if let problem = list.problem { print("   Problem: \(problem)") }
        }
        if !catalog.unlistedFiles.isEmpty {
            print("")
            print("Files in favorites_lists that f_list.cfg does not name: "
                  + catalog.unlistedFiles.joined(separator: ", "))
        }
        if !catalog.otherRecords.isEmpty {
            print("")
            print("Other records in f_list.cfg: "
                  + catalog.otherRecords.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", "))
        }
    }

    private func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

struct Backup: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Copy a card's settings and database (not recordings or logs) to a hashed backup. Reads the card only.")

    @Argument(help: "The card: a mounted volume or a folder holding a copy.") var card: String
    @Option(help: "Backups folder. Default: ~/Library/Application Support/MacSDS/Backups.") var to: String?

    func run() throws {
        let card = try ScannerCard(at: URL(fileURLWithPath: card))
        let into = to.map { URL(fileURLWithPath: $0) } ?? CardBackup.defaultLocation
        let backup = try CardBackup.create(from: card, into: into)
        try backup.verify()
        print("Backed up \(backup.info.fileCount) files (\(backup.info.byteCount) bytes) of the \(card.info.model) card.")
        print(backup.folder.path)
    }
}

struct Restore: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Make a card match a backup. Shows what would change; writes only with --yes.")

    @Argument(help: "The backup folder (…/Backups/<model>-<ESN>/<timestamp>).") var backup: String
    @Argument(help: "The card: a mounted volume or a folder holding a copy.") var card: String
    @Flag(help: "Write to the card.") var yes = false

    func run() throws {
        let backup = try CardBackup(at: URL(fileURLWithPath: backup))
        try backup.verify()
        let target = try ScannerCard(at: URL(fileURLWithPath: card))
        guard target.info.model == backup.info.model, target.info.esn == backup.info.esn else {
            throw BackupError.otherScanner(target.info.model)
        }
        let plan = try backup.plan(restoringTo: target.root)
        print("Backup \(backup.info.created): \(plan.unchanged) files already match.")
        for path in plan.write { print("  write   \(path)") }
        for path in plan.delete { print("  delete  \(path)") }
        if plan.write.isEmpty, plan.delete.isEmpty { print("Nothing to do."); return }
        guard yes else { print("Nothing written. Run again with --yes to apply."); return }
        try backup.restore(to: target.root)
        print("Restored and verified.")
    }
}

struct Database: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "db", abstract: "Master database (HPDB) commands.",
        subcommands: [Status.self, Download.self, Inspect.self, Split.self, Apply.self])

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Compare a card's database with the newest master on Uniden's server. Reads only.")

        @Argument(help: "The card: a mounted volume or a folder holding a copy.") var card: String

        func run() async throws {
            let card = try ScannerCard(at: URL(fileURLWithPath: card))
            let names = try await UpdateCLI.withServer { try await $0.names() }
            print("Card database:  \(card.databaseDateModified)")
            guard let newest = MasterFile.newest(among: names) else {
                print("No master database on the server.")
                return
            }
            print("Newest master:  \(newest.dateText) (\(newest.fileName))")
            if try newest.isNewer(thanCardDate: card.databaseDateModified) {
                print("An update is available.")
            } else {
                print("The card is up to date.")
            }
        }
    }

    struct Download: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Download the newest master database and read it whole to check it. Touches no card.")

        @Option(help: "Downloads folder. Default: ~/Library/Application Support/MacSDS/Downloads.") var to: String?

        func run() async throws {
            let folder = to.map { URL(fileURLWithPath: $0) } ?? UpdateServer.defaultDownloads
            let (url, summary) = try await UpdateCLI.withServer { server in
                let names = try await server.names()
                guard let newest = MasterFile.newest(among: names) else { throw ValidationError("No master database on the server.") }
                print("Fetching \(newest.fileName) …")
                return try await server.fetchMaster(newest, into: folder)
            }
            print("Read and checked: \(summary.recordCount) records, dated \(summary.header.dateModified).")
            print(url.path)
        }
    }

    struct Apply: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Update a card's database from a master. Shows what would change; writes only with --yes, after a verified backup. Favorites, avoids, settings and firmware are kept.")

        @Argument(help: "The card: a mounted volume or a folder holding a copy.") var card: String
        @Option(help: "A MasterHpdb_*.gz file you already have. Default: the newest on Uniden's server.") var master: String?
        @Flag(help: "Allow a master that is not newer than the card's database.") var allowOlder = false
        @Option(help: "Backups folder. Default: ~/Library/Application Support/MacSDS/Backups.") var backups: String?
        @Flag(help: "Write to the card.") var yes = false
        @Flag(help: "Do not eject the card's volume afterwards.") var noEject = false

        func run() async throws {
            let root = URL(fileURLWithPath: card)
            let scannerFolder = root.lastPathComponent == ScannerCard.folderName
                ? root : root.appendingPathComponent(ScannerCard.folderName, isDirectory: true)
            // An earlier update that was interrupted is finished or undone first; until then the
            // card may not even open (HPDB can be missing mid-swap).
            if let recovery = try DatabaseWriter.recoveryNeeded(scannerFolder) {
                print("An earlier database update on this card was interrupted: \(Self.describe(recovery)).")
                guard yes else {
                    print("Nothing written. Run again with --yes to recover and update.")
                    return
                }
                try DatabaseWriter.recover(scannerFolder)
                print("Recovered.")
            }
            let card = try ScannerCard(at: root)
            try card.requireRealInfo()
            let masterURL = try await source()

            let split = FileManager.default.temporaryDirectory.appendingPathComponent("MacSDS-split-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: split, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: split) }
            let result = try HPDBSplitter.split(master: masterURL, into: split)
            if let new = result.date, let old = card.databaseDate, new <= old, !allowOlder {
                throw Refusal("The card already has database \(card.databaseDateModified); this master is \(result.dateModified). Use --allow-older to write it anyway.")
            }

            let plan = try DatabaseWriter.check(split: split, result: result, card: card.folder)
            print("\(card.info.model) card, database \(card.databaseDateModified) -> \(result.dateModified). In BCDx36HP/:")
            for change in plan.changes { print("  \(change)") }
            if !result.skipped.isEmpty {
                let states = Set(result.skipped.map(\.stateID)).sorted().map(String.init).joined(separator: ", ")
                print("  (left out: \(result.skipped.count) systems in states without StateInfo: \(states))")
            }
            print("Space: \(plan.bytesNeeded / 1_000_000) MB needed while updating, \(plan.bytesAvailable / 1_000_000) MB free.")
            guard yes else {
                print("Nothing written. Run again with --yes to back up the card and apply.")
                return
            }
            let into = backups.map { URL(fileURLWithPath: $0) } ?? CardBackup.defaultLocation
            let (backup, _) = try CardUpdate.applyDatabase(split: split, result: result, card: card, backups: into)
            print("Backed up and verified: \(backup.folder.path)")
            print("Database \(result.dateModified) installed and checked.")
            let isVolume = (try? card.root.resourceValues(forKeys: [.isVolumeKey]).isVolume) ?? false
            if isVolume && !noEject {
                do {
                    try UpdateCLI.eject(card.root)
                    print("Ejected. Put the card back in the scanner.")
                } catch {
                    print("Installed, but the card did not eject. Eject it in Finder before removing it.")
                }
            } else {
                print("Eject the card before removing it.")
            }
        }

        func source() async throws -> URL {
            if let master { return URL(fileURLWithPath: master) }
            let (url, summary) = try await UpdateCLI.withServer { server in
                let names = try await server.names()
                guard let newest = MasterFile.newest(among: names) else { throw ValidationError("No master database on the server.") }
                print("Fetching \(newest.fileName) …")
                return try await server.fetchMaster(newest, into: UpdateServer.defaultDownloads)
            }
            print("Read and checked: \(summary.recordCount) records, dated \(summary.header.dateModified).")
            return url
        }

        static func describe(_ recovery: DatabaseWriter.Recovery) -> String {
            switch recovery {
            case .discardStaging: "its unfinished copy will be deleted; the card's database was not changed"
            case .completeSwap: "the new database was complete and checked; the swap will be finished"
            case .finishCleanup: "the new database is in place; the clean-up will be finished"
            case .restoreOld: "only the old database folder is left; it will be put back"
            }
        }
    }

    struct Inspect: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Read a MasterHpdb_*.gz file whole, check its layout, and count what is in it. Reads only.")

        @Argument(help: "The master database file (MasterHpdb_<date>.gz).") var file: String

        func run() throws {
            let started = Date()
            let summary = try MasterDatabase.read(URL(fileURLWithPath: file)) { _ in }
            let seconds = Date().timeIntervalSince(started)
            print("Master:    \(file)")
            print("Date:      \(summary.header.dateModified) (TargetModel \(summary.header.targetModel), FormatVersion \(summary.header.formatVersion))")
            print("Records:   \(summary.recordCount)")
            print("Systems:   \(summary.conventionalSystems) conventional, \(summary.trunkSystems) trunk, in \(summary.statesWithSystems.count) states")
            if !summary.statesWithoutInfo.isEmpty {
                print("           states with systems but no StateInfo: \(summary.statesWithoutInfo.sorted().map(String.init).joined(separator: ", "))")
            }
            for (type, count) in summary.countsByType.sorted(by: { $0.key < $1.key }) {
                print("  \(type.padding(toLength: 14, withPad: " ", startingAt: 0)) \(count)")
            }
            print(String(format: "Read and checked in %.1f s.", seconds))
        }
    }

    struct Split: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write a master database as a card's HPDB folder (hpdb.cfg, s_NNNNNN.hpd) into an empty local folder. Never touches a card.")

        @Argument(help: "The master database file (MasterHpdb_<date>.gz).") var file: String
        @Argument(help: "An empty folder for the output; created if missing.") var folder: String

        func run() throws {
            let started = Date()
            let output = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let result = try HPDBSplitter.split(master: URL(fileURLWithPath: file), into: output)
            print("Database:  \(result.dateModified)")
            print("Files:     \(result.files.count) (\(result.files.map(\.records).reduce(0, +)) records, \(result.files.map(\.bytes).reduce(0, +)) bytes) in \(output.path)")
            if !result.skipped.isEmpty {
                let states = Set(result.skipped.map(\.stateID)).sorted().map(String.init).joined(separator: ", ")
                print("Left out:  \(result.skipped.count) systems in states without StateInfo (\(states))")
            }
            print(String(format: "Done in %.1f s.", Date().timeIntervalSince(started)))
        }
    }
}

/// Shared by the update commands: the server session and the card's firmware context.
enum UpdateCLI {
    /// Runs `body` with a logged-in session in the update folder, closing it afterwards.
    static func withServer<T: Sendable>(_ body: (UpdateServer) async throws -> T) async throws -> T {
        let login = try UpdateLogin.resolve()
        let server = try await UpdateServer.open(FTPClient(host: UpdateServer.host, login: login))
        do {
            let result = try await body(server)
            await server.close()
            return result
        } catch {
            await server.close()
            throw error
        }
    }

    static func pinNote(_ name: String) -> String {
        PinnedFirmware.images[name] == nil ? " (not pinned: staging it needs --trust-unpinned)" : ""
    }

    static func confirmedFamily(_ card: ScannerCard) throws -> FirmwareFamily {
        let confirmations = try FamilyConfirmations(file: FamilyConfirmations.defaultFile)
        guard let family = try confirmations.family(model: card.info.model, esn: card.info.esn) else {
            throw FirmwareError.familyNotConfirmed(model: card.info.model)
        }
        return family
    }
}

struct Firmware: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fw", abstract: "Firmware commands: MAIN and SUB images, from Uniden's server or your own files.",
        subcommands: [Family.self, Status.self, Download.self, Stage.self])

    struct Family: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show or confirm which firmware family a scanner belongs to. The card cannot tell; you confirm it once.")

        @Argument(help: "The card: a mounted volume or a folder holding a copy.") var card: String
        @Option(help: "Record this family for the card's scanner (e.g. SDS-100).") var confirm: String?

        func run() throws {
            let card = try ScannerCard(at: URL(fileURLWithPath: card))
            try card.requireRealInfo()
            var confirmations = try FamilyConfirmations(file: FamilyConfirmations.defaultFile)
            if let name = confirm {
                guard let family = FirmwareFamily.named(name) else {
                    throw ValidationError("Unknown family \(name). Known: \(FirmwareFamily.all.map(\.name).joined(separator: ", ")).")
                }
                try confirmations.confirm(family, model: card.info.model, esn: card.info.esn)
                print("Confirmed: this \(card.info.model) is \(family).")
                return
            }
            if let family = try confirmations.family(model: card.info.model, esn: card.info.esn) {
                print("Confirmed: \(family).")
                return
            }
            print("Not confirmed. Families for an \(card.info.model), most likely first:")
            for family in FirmwareFamily.candidates(forModel: card.info.model) {
                print("  \(family)")
            }
            print("Confirm with: sdscard fw family <card> --confirm <name>")
        }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Compare the installed firmware with the newest on Uniden's server for the confirmed family. Reads only.")

        @Argument(help: "The card: a mounted volume or a folder holding a copy.") var card: String

        func run() async throws {
            let card = try ScannerCard(at: URL(fileURLWithPath: card))
            let family = try UpdateCLI.confirmedFamily(card)
            let names = try await UpdateCLI.withServer { try await $0.names() }
            print("Family:     \(family)")
            print("Installed:  MAIN \(card.info.firmwareVersion), SUB \(card.info.subCPUVersion)")
            let sub = FirmwareImage.newest(.sub, for: family, among: names)
            switch try MainUpdate.check(installed: card.info.firmwareVersion, family: family, names: names) {
            case let .available(image):
                print("Server:     MAIN \(image.version)\(UpdateCLI.pinNote(image.fileName))")
                print("A MAIN update is available: \(image.fileName).")
                if let needed = SubRequirement.minimumSub(forMain: image.version),
                   FirmwareVersion(card.info.subCPUVersion).map({ $0 < needed }) ?? true {
                    print("It requires SUB \(needed) or later (installed: \(card.info.subCPUVersion)); fw stage stages both together.")
                }
            case let .upToDate(image):
                print("Server:     MAIN \(image.version)")
                print("MAIN is the newest on Uniden's FTP server. (Sentinel can get a release before the server has it.)")
            case .noneOnServer:
                print("Server:     no MAIN image for \(family.name).")
            }
            if let sub {
                let newer = FirmwareVersion(card.info.subCPUVersion).map { sub.version > $0 } ?? true
                print("            SUB \(sub.version)\(UpdateCLI.pinNote(sub.fileName))\(newer ? ": newer than installed" : ": the newest on the server")")
            } else {
                print("            no SUB image for \(family.name).")
            }
        }
    }

    struct Download: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Download the newest MAIN and SUB images for the card's confirmed family. Touches no card.")

        @Argument(help: "The card: a mounted volume or a folder holding a copy.") var card: String
        @Option(help: "Downloads folder. Default: ~/Library/Application Support/MacSDS/Downloads.") var to: String?

        func run() async throws {
            let card = try ScannerCard(at: URL(fileURLWithPath: card))
            let family = try UpdateCLI.confirmedFamily(card)
            let folder = to.map { URL(fileURLWithPath: $0) } ?? UpdateServer.defaultDownloads
            let fetched = try await UpdateCLI.withServer { server in
                let names = try await server.names()
                let images = [FirmwareImage.Kind.main, .sub].compactMap { FirmwareImage.newest($0, for: family, among: names) }
                guard !images.isEmpty else { throw ValidationError("No firmware for \(family.name) on the server.") }
                var results: [(url: URL, size: Int64)] = []
                for image in images {
                    results.append(try await server.fetch(image.fileName, into: folder, pin: PinnedFirmware.images[image.fileName]))
                }
                return results
            }
            for file in fetched {
                let checked = PinnedFirmware.images[file.url.lastPathComponent] == nil
                    ? "size matches the server; NOT pinned (no known hash)" : "matches its pinned SHA-256"
                print("\(file.url.lastPathComponent): \(file.size) bytes, \(checked).")
                print(file.url.path)
            }
        }
    }

    struct Stage: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Put firmware in the card's firmware folder (a MAIN, a SUB, or both); the scanner installs it on its next power cycle. Shows what would change; writes only with --yes, after a verified backup.",
            discussion: """
                Without --file: the newest MAIN and the newest SUB on the server for the confirmed family, each only if \
                it is newer than the installed one. Uniden pairs them (MAIN 1.23.20 and later needs SUB 1.03.15 or \
                later, and the other way round), so both usually go together.
                """)

        @Argument(help: "The card: a mounted volume or a folder holding a copy.") var card: String
        @Option(name: .customLong("file"),
                help: "An image file you already have (its name must be Uniden's). Repeat for a MAIN and a SUB. Default: from the server.")
        var files: [String] = []
        @Flag(help: "Allow an image that is not newer than the installed one.") var allowDowngrade = false
        @Flag(help: "Allow an image MacSDS has no pinned hash for. Uniden's server offers no way to verify it.")
        var trustUnpinned = false
        @Option(help: "Backups folder. Default: ~/Library/Application Support/MacSDS/Backups.") var backups: String?
        @Flag(help: "Write to the card.") var yes = false
        @Flag(help: "Do not eject the card's volume after staging.") var noEject = false

        func run() async throws {
            let card = try ScannerCard(at: URL(fileURLWithPath: card))
            try card.requireRealInfo()
            let confirmations = try FamilyConfirmations(file: FamilyConfirmations.defaultFile)
            let family = try UpdateCLI.confirmedFamily(card)
            let target = try FirmwareTarget(card: card, confirmations: confirmations)
            let items = try await source(family: family, target: target)
            guard !items.isEmpty else {
                print("MAIN \(card.info.firmwareVersion) and SUB \(card.info.subCPUVersion) are the newest on Uniden's FTP server. Nothing to stage.")
                return
            }
            let plan = try FirmwareStager.check(items, to: target, trustUnpinned: trustUnpinned, allowDowngrade: allowDowngrade)
            for item in items where PinnedFirmware.images[item.image.fileName] == nil {
                print("WARNING: \(item.image.fileName) is not pinned; staging it on your word (--trust-unpinned).")
            }
            let steps = items.map { item in
                item.image.kind == .main ? "MAIN \(card.info.firmwareVersion) -> \(item.image.version)"
                                         : "SUB \(card.info.subCPUVersion) -> \(item.image.version)"
            }
            print("\(steps.joined(separator: ", ")) (\(family.name)). In BCDx36HP/:")
            for change in plan.changes { print("  \(change)") }
            guard yes else {
                print("Nothing written. Run again with --yes to back up the card and apply.")
                return
            }
            let into = backups.map { URL(fileURLWithPath: $0) } ?? CardBackup.defaultLocation
            let result = try CardUpdate.stageFirmware(items, card: card, trustUnpinned: trustUnpinned,
                                                      confirmations: confirmations, backups: into,
                                                      allowDowngrade: allowDowngrade)
            print("Backed up and verified: \(result.backup.folder.path)")
            for url in result.staged { print("Staged: \(url.path)") }
            print("Do not power the scanner off while it installs (Uniden). It deletes the files when done.")
            let isVolume = (try? card.root.resourceValues(forKeys: [.isVolumeKey]).isVolume) ?? false
            if isVolume && !noEject {
                try UpdateCLI.eject(card.root)
                print("Ejected. Put the card back in the scanner and power it on to install.")
            } else {
                print("Eject the card before removing it, then power the scanner on to install.")
            }
        }

        /// The images to stage, each with its expected size. `--file` names are parsed before anything
        /// is sent; a pinned one needs no server (its size is pinned), an unpinned one is sized by it.
        /// Without `--file`: the newest MAIN and SUB on the server, each only if newer than installed.
        func source(family: FirmwareFamily, target: FirmwareTarget) async throws -> [StagingItem] {
            if !files.isEmpty {
                var items: [StagingItem] = []
                for file in files {
                    let url = URL(fileURLWithPath: file)
                    guard let image = FirmwareImage(fileName: url.lastPathComponent) else {
                        throw ValidationError("\(url.lastPathComponent) is not named as a Uniden firmware image.")
                    }
                    if let pin = PinnedFirmware.images[image.fileName] {
                        items.append(StagingItem(url, as: image, expectedSize: pin.size))
                    } else {
                        let size = try await UpdateCLI.withServer { try await $0.size(of: image.fileName) }
                        items.append(StagingItem(url, as: image, expectedSize: size))
                    }
                }
                return items
            }
            return try await UpdateCLI.withServer { server in
                let names = try await server.names()
                var items: [StagingItem] = []
                for image in FirmwareImage.updates(for: family, target: target, among: names) {
                    let fetched = try await server.fetch(image.fileName, into: UpdateServer.defaultDownloads,
                                                         pin: PinnedFirmware.images[image.fileName])
                    items.append(StagingItem(fetched.url, as: image, expectedSize: fetched.size))
                }
                return items
            }
        }
    }
}

extension UpdateCLI {
    /// `diskutil eject`: flushes the card and unmounts it. A failure is an error, never ignored.
    static func eject(_ volume: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["eject", volume.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ValidationError("Staged, but the card did not eject (\(output.trimmingCharacters(in: .whitespacesAndNewlines))). Eject it in Finder before removing it.")
        }
    }
}

/// A refusal at run time: printed as "Error: …" without the usage line (which ValidationError adds).
struct Refusal: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
