import CryptoKit
import Foundation

/// Writes a master database as the card's `HPDB` folder: `hpdb.cfg` and one `s_NNNNNN.hpd` per
/// state. Output goes to a local folder, never straight to a card (writing to the card is the
/// staged writer's job, plan M1b task 6).
///
/// Layout (both test cards):
/// - `hpdb.cfg`: the master's `TargetModel`, `FormatVersion`, `DateModified`, then every
///   `StateInfo`, `CountyInfo`, `LM` and `LM_Frequency` record, in master order.
/// - `s_NNNNNN.hpd`, NNNNNN = the StateId, zero-padded to six digits: `TargetModel`,
///   `FormatVersion`, then every system of that state with its records, in master order.
///   One file per `StateInfo`; a state with a `StateInfo` but no system is refused (never seen).
/// - Systems of a state without `StateInfo` are left out (owner's decision, 2026-12-16; 57, 181, 184 in the
///   2025 master) and reported in the result.
/// - Every record goes through `CardRecordNormaliser`. Lines end in CRLF.
///
/// Feed it `MasterDatabase` items in order with `take`, then call `finish`; or use `split`.
public struct HPDBSplitter {
    public struct OutputFile: Sendable, Equatable {
        public var name: String
        public var records: Int
        public var bytes: Int
        /// Lower-case hex SHA-256 of the file's bytes.
        public var sha256: String
    }

    public struct SkippedSystem: Sendable, Equatable {
        public var stateID: Int
        public var id: String
        public var name: String
    }

    public struct Result: Sendable, Equatable {
        public var dateModified: String
        /// `hpdb.cfg` first, then the state files by name.
        public var files: [OutputFile]
        public var skipped: [SkippedSystem]
        /// `dateModified` read as UTC, as the card's date is.
        public var date: Date? { ScannerCard.parseTimestamp(dateModified) }
    }

    public static let configName = "hpdb.cfg"
    public static func stateFileName(_ stateID: Int) -> String { String(format: "s_%06d.hpd", stateID) }

    private let folder: URL
    private var header: MasterDatabase.Header?
    private var config: RecordFileWriter?
    private var states: [Int: RecordFileWriter] = [:]
    private var stateInfo: [Int] = []
    private var stateInfoSet = Set<Int>()
    private var skipped: [SkippedSystem] = []

    /// `folder` must exist and be empty (listed with readdir, so hidden `._` files count).
    public init(into folder: URL) throws {
        let names = try CardListing.names(in: folder)
        guard names.isEmpty else { throw SplitError.folderNotEmpty(folder, names) }
        self.folder = folder
    }

    /// Splits a `MasterHpdb_*.gz` file into `folder`.
    public static func split(master url: URL, into folder: URL) throws -> Result {
        var splitter = try HPDBSplitter(into: folder)
        try MasterDatabase.read(url) { try splitter.take($0) }
        return try splitter.finish()
    }

    public mutating func take(_ item: MasterDatabase.Item) throws {
        switch item {
        case let .header(h):
            header = h
            config = try RecordFileWriter(folder.appendingPathComponent(Self.configName))
            try config!.write(h.records)
        case let .config(section, record):
            guard let config else { throw SplitError.noHeader }
            if section == .stateInfo, let id = record.id("StateId", at: 0) { stateInfo.append(id); stateInfoSet.insert(id) }
            try config.write([CardRecordNormaliser.card(record)])
        case let .system(system):
            guard let header else { throw SplitError.noHeader }
            guard stateInfoSet.contains(system.stateID) else {
                skipped.append(SkippedSystem(stateID: system.stateID, id: system.id, name: system.name))
                return
            }
            let writer: RecordFileWriter
            if let existing = states[system.stateID] {
                writer = existing
            } else {
                writer = try RecordFileWriter(folder.appendingPathComponent(Self.stateFileName(system.stateID)))
                try writer.write(Array(header.records.prefix(2)))
                states[system.stateID] = writer
            }
            try writer.write(system.records.map(CardRecordNormaliser.card))
        }
    }

    public mutating func finish() throws -> Result {
        guard let header, let config else { throw SplitError.noHeader }
        if let empty = stateInfo.first(where: { states[$0] == nil }) { throw SplitError.stateWithoutSystems(empty) }
        var files = [try config.close()]
        for id in states.keys.sorted() { files.append(try states[id]!.close()) }
        return Result(dateModified: header.dateModified, files: files, skipped: skipped)
    }
}

/// Writes records to a new file through a buffer, counting them and hashing the bytes.
final class RecordFileWriter {
    private let url: URL
    private let handle: FileHandle
    private var buffer = [UInt8]()
    private var hash = SHA256()
    private var records = 0
    private var bytes = 0

    init(_ url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw SplitError.cannotWrite(url)
        }
        self.url = url
        handle = try FileHandle(forWritingTo: url)
        buffer.reserveCapacity(1 << 20)
    }

    func write(_ records: [CardTextFile.Record]) throws {
        buffer.append(contentsOf: try CardTextFile(records: records).data())
        self.records += records.count
        if buffer.count >= 1 << 20 { try flush() }
    }

    private func flush() throws {
        guard !buffer.isEmpty else { return }
        hash.update(data: buffer)
        try handle.write(contentsOf: buffer)
        bytes += buffer.count
        buffer.removeAll(keepingCapacity: true)
    }

    func close() throws -> HPDBSplitter.OutputFile {
        try flush()
        try handle.close()
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return HPDBSplitter.OutputFile(name: url.lastPathComponent, records: records, bytes: bytes, sha256: digest)
    }
}

public enum SplitError: Error, Equatable, CustomStringConvertible {
    case folderNotEmpty(URL, [String])
    case noHeader
    case stateWithoutSystems(Int)
    case cannotWrite(URL)

    public var description: String {
        switch self {
        case let .folderNotEmpty(url, names): "\(url.path) is not empty (\(names.prefix(3).joined(separator: ", ")))."
        case .noHeader: "The master database has no header."
        case let .stateWithoutSystems(id):
            "StateId \(id) has a StateInfo but no systems; MacSDS has not seen this before and will not guess."
        case let .cannotWrite(url): "Cannot create \(url.path)."
        }
    }
}
