import CryptoKit
import Foundation

/// A backup of a scanner card's `BCDx36HP` folder, minus recordings and logs, with SHA-256 hashes.
///
/// Layout: `<backups>/<model>-<ESN>/<timestamp>/` holding `manifest.sha256` (one `<hash>  <path>` line
/// per file, the format `shasum -a 256 -c` checks), `backup.json` (what the card was), and `files/`,
/// a copy of the card's files under their card paths (`files/BCDx36HP/...`).
///
/// A backup is written to `<timestamp>.partial` and renamed only after every copied file has been
/// hashed again and matched, so a backup folder without `.partial` is complete.
public struct CardBackup: Sendable {
    /// Folders under `BCDx36HP/` that are recordings or logs, not settings or data. Not backed up,
    /// and left alone by restore.
    public static let excludedFolders: Set<String> = ["audio", "alert", "activity_log", "discovery"]

    public let folder: URL
    public let info: Info
    /// Card path (`BCDx36HP/...`) -> SHA-256 hex.
    public let hashes: [String: String]

    public struct Info: Codable, Sendable, Equatable {
        public var model: String
        public var esn: String
        public var firmwareVersion: String
        public var databaseDateModified: String
        public var created: String
        public var fileCount: Int
        public var byteCount: Int64
    }

    var filesRoot: URL { folder.appendingPathComponent("files", isDirectory: true) }

    // MARK: Creating

    /// Backs up `card` into `backups` (normally `~/Library/Application Support/MacSDS/Backups`).
    public static func create(from card: ScannerCard, into backups: URL, now: Date = Date()) throws -> CardBackup {
        try card.requireRealInfo()  // the backup folder is named after the ESN
        let files = FileManager.default
        let stamp = Self.timestamp(now)
        let scannerFolder = backups.appendingPathComponent("\(card.info.model)-\(card.info.esn)", isDirectory: true)
        let final = scannerFolder.appendingPathComponent(stamp, isDirectory: true)
        let partial = scannerFolder.appendingPathComponent(stamp + ".partial", isDirectory: true)
        guard !files.fileExists(atPath: final.path) else { throw BackupError.exists(final.path) }
        if files.fileExists(atPath: partial.path) { try files.removeItem(at: partial) }
        try files.createDirectory(at: partial, withIntermediateDirectories: true)

        let paths = try Self.cardFiles(under: card.root)
        var hashes: [String: String] = [:]
        var bytes: Int64 = 0
        for path in paths {
            let source = card.root.appendingPathComponent(path)
            let target = partial.appendingPathComponent("files").appendingPathComponent(path)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let before = try Self.sha256(of: source)
            try files.copyItem(at: source, to: target)
            let copied = try Self.sha256(of: target)
            let after = try Self.sha256(of: source)
            // The card changed under us (the scanner writes profile.cfg/app_data.cfg while running),
            // or the copy is bad. Either way this backup cannot be trusted.
            guard before == copied, before == after else { throw BackupError.changedWhileCopying(path) }
            hashes[path] = copied
            bytes += Int64(try Self.size(of: target))
        }

        let info = Info(model: card.info.model, esn: card.info.esn, firmwareVersion: card.info.firmwareVersion,
                        databaseDateModified: card.databaseDateModified, created: stamp,
                        fileCount: paths.count, byteCount: bytes)
        try Self.manifestText(hashes).write(to: partial.appendingPathComponent("manifest.sha256"), atomically: true, encoding: .utf8)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(info).write(to: partial.appendingPathComponent("backup.json"))
        try files.moveItem(at: partial, to: final)
        return try CardBackup(at: final)
    }

    // MARK: Opening

    /// Opens a complete backup and reads its manifest. Does not check the files; see `verify()`.
    public init(at folder: URL) throws {
        guard !folder.lastPathComponent.hasSuffix(".partial") else { throw BackupError.incomplete(folder.path) }
        let manifest = folder.appendingPathComponent("manifest.sha256")
        let infoURL = folder.appendingPathComponent("backup.json")
        guard FileManager.default.fileExists(atPath: manifest.path),
              FileManager.default.fileExists(atPath: infoURL.path) else { throw BackupError.incomplete(folder.path) }
        self.folder = folder
        self.info = try JSONDecoder().decode(Info.self, from: Data(contentsOf: infoURL))
        self.hashes = try Self.parseManifest(String(contentsOf: manifest, encoding: .utf8))
        guard hashes.count == info.fileCount else { throw BackupError.incomplete(folder.path) }
    }

    /// The complete backups of one scanner (model and ESN) in `backups`, newest first. Folders that do
    /// not open as complete backups are skipped.
    public static func list(model: String, esn: String, in backups: URL = defaultLocation) -> [CardBackup] {
        let folder = backups.appendingPathComponent("\(model)-\(esn)", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted(by: >).compactMap { try? CardBackup(at: folder.appendingPathComponent($0, isDirectory: true)) }
    }

    /// Checks every file in the backup against its hash, and that there are no extra files.
    public func verify() throws {
        for (path, hash) in hashes {
            let url = filesRoot.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { throw BackupError.damaged(path) }
            guard try Self.sha256(of: url) == hash else { throw BackupError.damaged(path) }
        }
        let present = try Self.allFiles(under: filesRoot)
        if let extra = present.first(where: { hashes[$0] == nil }) { throw BackupError.damaged(extra) }
    }

    // MARK: Restoring

    /// What a restore onto the card at `root` would do. Paths are card paths (`BCDx36HP/...`).
    public struct RestorePlan: Sendable, Equatable {
        /// Files that differ from the backup or are missing; they will be written.
        public var write: [String]
        /// Files on the card, outside the excluded folders, that the backup does not have; they will
        /// be deleted so the card matches the backup (e.g. state files added by a database update).
        public var delete: [String]
        /// Files already identical to the backup.
        public var unchanged: Int
    }

    public func plan(restoringTo root: URL) throws -> RestorePlan {
        let onCard = Set(try Self.cardFiles(under: root))
        var write: [String] = [], unchanged = 0
        for path in hashes.keys.sorted() {
            if onCard.contains(path), try Self.sha256(of: root.appendingPathComponent(path)) == hashes[path] {
                unchanged += 1
            } else {
                write.append(path)
            }
        }
        // AppleDouble `._` files are never the scanner's: a Mac made them. FileManager hides them on
        // FAT, so they are found with readdir and deleted too (outside the excluded folders).
        let delete = onCard.subtracting(hashes.keys).union(try Self.appleDoubleFiles(under: root)).sorted()
        return RestorePlan(write: write, delete: delete, unchanged: unchanged)
    }

    /// Makes the card at `root` match the backup: verifies the backup, writes what differs, deletes
    /// what the backup lacks (excluded folders untouched), then hashes the whole card again.
    /// The card must be the scanner this backup came from (same model and ESN).
    @discardableResult
    public func restore(to root: URL) throws -> RestorePlan {
        let card = try ScannerCard(at: root)
        try card.requireRealInfo()
        guard card.info.model == info.model, card.info.esn == info.esn else {
            throw BackupError.otherScanner(card.info.model)
        }
        try verify()
        let plan = try plan(restoringTo: card.root)
        let files = FileManager.default
        var createdFolders: [URL] = []
        for path in plan.write {
            let target = card.root.appendingPathComponent(path)
            var missing: [URL] = []
            var parent = target.deletingLastPathComponent()
            while !files.fileExists(atPath: parent.path) {
                missing.insert(parent, at: 0)
                parent = parent.deletingLastPathComponent()
            }
            for folder in missing {
                try files.createDirectory(at: folder, withIntermediateDirectories: false)
                createdFolders.append(folder)
            }
            // Raw bytes, not copyItem (which copies extended attributes, such as the backup's
            // com.apple.provenance tag). On FAT, extended attributes live in AppleDouble `._` files,
            // and macOS may tag new files itself; they are stripped before and after the rename
            // (a rename takes the `._` file along). Found on a real card, 2026-12-16: `._profile.cfg`.
            let temporary = target.deletingLastPathComponent().appendingPathComponent(".macsds-restore-\(UUID().uuidString)")
            do {
                try CardIO.writeDurably(Data(contentsOf: filesRoot.appendingPathComponent(path)), to: temporary)
                guard try Self.sha256(of: temporary) == hashes[path] else { throw BackupError.writeFailed(path) }
                try CardIO.stripExtendedAttributes(temporary)
                guard rename(temporary.path, target.path) == 0 else { throw CardIO.posixError() }
                try CardIO.stripExtendedAttributes(target)
            } catch {
                try? files.removeItem(at: temporary)
                unlink(temporary.deletingLastPathComponent().appendingPathComponent("._" + temporary.lastPathComponent).path)
                throw error
            }
        }
        for folder in createdFolders.reversed() { try CardIO.stripExtendedAttributes(folder) }
        for path in plan.delete {
            // A `._` file may already be gone: rewriting its file above deletes its companion.
            do { try files.removeItem(at: card.root.appendingPathComponent(path)) }
            catch CocoaError.fileNoSuchFile {}
        }
        for folder in Set(plan.write.map { card.root.appendingPathComponent($0).deletingLastPathComponent() }) {
            try CardIO.syncFolder(folder)
        }

        let after = try self.plan(restoringTo: card.root)
        guard after.write.isEmpty, after.delete.isEmpty else {
            throw BackupError.writeFailed((after.write + after.delete).first ?? "?")
        }
        return plan
    }

    // MARK: Helpers

    /// Every file of the card's `BCDx36HP` folder that a backup covers, as card paths.
    static func cardFiles(under root: URL) throws -> [String] {
        let folder = root.appendingPathComponent(ScannerCard.folderName)
        return try allFiles(under: folder).map { ScannerCard.folderName + "/" + $0 }
            .filter { path in
                let parts = path.split(separator: "/")
                return !(parts.count > 2 && excludedFolders.contains(String(parts[1])))
            }
    }

    /// AppleDouble `._` files in the card's `BCDx36HP` folder, outside the excluded folders, as card paths.
    /// Listed with readdir: FileManager hides them on FAT volumes.
    static func appleDoubleFiles(under root: URL) throws -> [String] {
        let folder = root.appendingPathComponent(ScannerCard.folderName)
        return try CardListing.subpaths(of: folder)
            .filter { path in
                let parts = path.split(separator: "/").map(String.init)
                return parts.last?.hasPrefix("._") == true && !(parts.count > 1 && excludedFolders.contains(parts[0]))
            }
            .map { ScannerCard.folderName + "/" + $0 }
    }

    /// Regular files under `folder`, relative paths, sorted; skips names starting with "." (macOS
    /// metadata such as .DS_Store and AppleDouble files).
    static func allFiles(under folder: URL) throws -> [String] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles]) else {
            throw BackupError.unreadable(folder.path)
        }
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        var paths: [String] = []
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true else { continue }
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard full.hasPrefix(base + "/") else { continue }
            paths.append(String(full.dropFirst(base.count + 1)))
        }
        return paths.sorted()
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func size(of url: URL) throws -> Int {
        try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }

    static func manifestText(_ hashes: [String: String]) -> String {
        hashes.keys.sorted().map { "\(hashes[$0]!)  files/\($0)\n" }.joined()
    }

    static func parseManifest(_ text: String) throws -> [String: String] {
        var hashes: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let match = line.wholeMatch(of: /([0-9a-f]{64})  files\/(.+)/) else {
                throw BackupError.badManifest(String(line))
            }
            hashes[String(match.2)] = String(match.1)
        }
        return hashes
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        return formatter.string(from: date)
    }

    /// The default place for backups: `~/Library/Application Support/MacSDS/Backups`.
    public static var defaultLocation: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacSDS/Backups", isDirectory: true)
    }
}

public enum BackupError: Error, Equatable, CustomStringConvertible {
    case exists(String)
    case incomplete(String)
    case changedWhileCopying(String)
    case damaged(String)
    case badManifest(String)
    case otherScanner(String)
    case writeFailed(String)
    case unreadable(String)

    public var description: String {
        switch self {
        case let .exists(path): "A backup already exists at \(path)."
        case let .incomplete(path): "\(path) is not a complete backup."
        case let .changedWhileCopying(path): "\(path) changed while it was being copied. Is the scanner writing to the card?"
        case let .damaged(path): "The backup's copy of \(path) is missing, extra or does not match its hash."
        case let .badManifest(line): "Unreadable manifest line: \(line)"
        case let .otherScanner(model): "This card belongs to a different scanner (\(model)) than the backup."
        case let .writeFailed(path): "Writing \(path) to the card did not verify."
        case let .unreadable(path): "Could not list \(path)."
        }
    }
}
