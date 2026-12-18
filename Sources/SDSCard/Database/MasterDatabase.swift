import Foundation

/// Uniden's master database, `MasterHpdb_<date>.gz`: the whole HomePatrol database (HPDB) for
/// the US and Canada, which Sentinel splits into a card's `HPDB/hpdb.cfg` and `HPDB/s_NNNNNN.hpd`.
///
/// Read with `read(_:visit:)`, which unpacks and parses as it goes and hands over one item at a
/// time: the header, then each state/county/location record, and each system with its records.
/// Nothing is kept, so memory stays small however large the master.
///
/// Layout, measured on the master bundled with Sentinel 3.02.00 (dated 10/05/2025, 689,184
/// records), and enforced here so a master that differs is refused, not split wrongly:
///
///     TargetModel BCDx36HP, FormatVersion 1.00, DateModified <MM/dd/yyyy HH:mm:ss>
///     StateInfo ...      (hpdb.cfg)
///     CountyInfo ...     (hpdb.cfg)
///     systems: Conventional or Trunk, each followed by its own records (s_NNNNNN.hpd)
///     LM ...             (hpdb.cfg)
///     LM_Frequency ...   (hpdb.cfg)
///     File HomePatrol Database   (end mark; not on the card)
///
/// Inside a system every record names its parent (File Specification V1.08, "MyId/ParentId"),
/// and the parent is always the nearest one above it: a `C-Freq` belongs to the `C-Group` before
/// it, a `T-Freq` or `BandPlan_*` to the `Site` before it, a `TGID` to the `T-Group` before it, a
/// `Rectangle` to the group or site before it, and `AreaState`, `AreaCounty`, `FleetMap`,
/// `C-Group`, `T-Group` and `Site` to the system. That holds for every record of the 2025 master
/// and is checked for every record read.
public enum MasterDatabase {
    public typealias Record = CardTextFile.Record

    public struct Header: Sendable, Equatable {
        public var targetModel: String
        public var formatVersion: String
        /// As written, e.g. `10/05/2025 17:00:01`; the same text goes into `hpdb.cfg`.
        public var dateModified: String
        /// The three records, as read.
        public var records: [Record]

        /// `dateModified` read as UTC (the file gives no zone; the card's `hpdb.cfg` is read the same way).
        public var date: Date? { ScannerCard.parseTimestamp(dateModified) }
    }

    /// The records that go into `hpdb.cfg` rather than a state file.
    public enum Section: String, Sendable, CaseIterable {
        case stateInfo = "StateInfo", countyInfo = "CountyInfo", locateMe = "LM", locateMeFrequency = "LM_Frequency"
    }

    public struct System: Sendable, Equatable {
        public enum Kind: String, Sendable { case conventional = "Conventional", trunk = "Trunk" }
        public var kind: Kind
        /// The `Conventional`/`Trunk` record first, then its own records in file order.
        public var records: [Record]
        /// Its MyId as written (`CountyId=…` or `AgencyId=…` for conventional, `TrunkId=…` for trunk).
        public var id: String { records[0].fields[1] }
        /// The state whose `s_NNNNNN.hpd` holds it (`StateId=…`).
        public var stateID: Int { records[0].id("StateId", at: 1)! }
        public var name: String { records[0].fields[3] }
    }

    public enum Item: Sendable, Equatable {
        case header(Header)
        /// A `StateInfo`, `CountyInfo`, `LM` or `LM_Frequency` record.
        case config(Section, Record)
        case system(System)
    }

    public struct Summary: Sendable, Equatable {
        public var header: Header
        public var recordCount: Int
        /// Records per type, `File` included.
        public var countsByType: [String: Int]
        public var conventionalSystems: Int
        public var trunkSystems: Int
        /// State IDs that have at least one system.
        public var statesWithSystems: Set<Int>
        /// State IDs that have systems but no `StateInfo` record. In the 2025 master: 57, 181, 184
        /// (Puerto Rico, US Virgin Islands, Guam; 10 trunk systems). Neither of the test cards has a
        /// state file for them. What the splitter does with them is plan M1b task 4's decision.
        public var statesWithoutInfo: Set<Int>
    }

    /// Record types a system may own, by system kind (File Specification V1.08; all seen in the master).
    static let children: [System.Kind: Set<String>] = [
        .conventional: ["AreaState", "AreaCounty", "C-Group", "C-Freq", "Rectangle"],
        .trunk: ["AreaState", "AreaCounty", "Site", "T-Freq", "T-Group", "TGID", "FleetMap",
                 "BandPlan_Mot", "BandPlan_P25", "Rectangle"],
    ]

    static let endMark = ["File", "HomePatrol Database"]

    /// Reads a `MasterHpdb_*.gz` file.
    @discardableResult
    public static func read(_ url: URL, visit: (Item) throws -> Void) throws -> Summary {
        try withoutActuallyEscaping(visit) { visit in
            var parser = Parser(visit: visit)
            try Gunzip.read(url) { piece in try parser.feed(piece) }
            return try parser.finish()
        }
    }

    /// Reads a master already unpacked (tests, or `.hpd`-style input).
    @discardableResult
    public static func read(unpacked data: Data, visit: (Item) throws -> Void) throws -> Summary {
        try withoutActuallyEscaping(visit) { visit in
            var parser = Parser(visit: visit)
            try data.withUnsafeBytes { try parser.feed($0.bindMemory(to: UInt8.self)) }
            return try parser.finish()
        }
    }

    // MARK: Parser

    struct Parser {
        enum Stage: Int, Comparable {
            case header, stateInfo, countyInfo, systems, locateMe, locateMeFrequency, ended
            static func < (a: Stage, b: Stage) -> Bool { a.rawValue < b.rawValue }
        }

        let visit: (Item) throws -> Void
        var reader = CardRecordReader()
        var stage = Stage.header
        var headerRecords: [Record] = []
        var header: Header?
        var system: System?
        // The nearest parents inside the current system.
        var group: String?, site: String?, rectangleOwner: String?
        /// The type of the record before, inside the current system.
        var previousType = ""
        var recordCount = 0
        var counts: [String: Int] = [:]
        var conventional = 0, trunk = 0
        var states = Set<Int>()
        var infoStates = Set<Int>()

        init(visit: @escaping (Item) throws -> Void) { self.visit = visit }

        mutating func feed(_ piece: UnsafeBufferPointer<UInt8>) throws {
            // Collected first: `take` cannot run while `reader` is being changed.
            var batch: [Record] = []
            try reader.feed(piece) { batch.append($0) }
            let first = reader.line - batch.count
            for (offset, record) in batch.enumerated() { try take(record, line: first + offset) }
        }

        mutating func finish() throws -> Summary {
            try reader.finish()
            guard stage == .ended, let header else {
                throw MasterDatabaseError.noEndMark
            }
            return Summary(header: header, recordCount: recordCount, countsByType: counts,
                           conventionalSystems: conventional, trunkSystems: trunk, statesWithSystems: states,
                           statesWithoutInfo: states.subtracting(infoStates))
        }

        private mutating func take(_ record: Record, line: Int) throws {
            recordCount += 1
            counts[record.type, default: 0] += 1
            let type = record.type
            if stage == .ended { throw MasterDatabaseError.afterEndMark(line: line) }

            if stage == .header {
                let expected = ["TargetModel", "FormatVersion", "DateModified"][headerRecords.count]
                guard type == expected, record.fields.count == 2 else {
                    throw MasterDatabaseError.badHeader(line: line, expected: expected)
                }
                headerRecords.append(record)
                if headerRecords.count == 3 {
                    let h = Header(targetModel: headerRecords[0].fields[1], formatVersion: headerRecords[1].fields[1],
                                   dateModified: headerRecords[2].fields[1], records: headerRecords)
                    guard h.targetModel == "BCDx36HP" else { throw MasterDatabaseError.unsupported("TargetModel \(h.targetModel)") }
                    guard h.formatVersion == "1.00" else { throw MasterDatabaseError.unsupported("FormatVersion \(h.formatVersion)") }
                    guard h.date != nil else { throw MasterDatabaseError.badHeader(line: line, expected: "DateModified MM/dd/yyyy HH:mm:ss") }
                    header = h
                    stage = .stateInfo
                    try visit(.header(h))
                }
                return
            }

            if let kind = System.Kind(rawValue: type) {
                try advance(to: .systems, type: type, line: line)
                try flushSystem()
                guard record.fields.count > 3, record.id("StateId", at: 1) != nil, isID(record.fields[1]) else {
                    throw MasterDatabaseError.badRecord(line: line, type: type, why: "no MyId and StateId")
                }
                system = System(kind: kind, records: [record])
                group = nil; site = nil; rectangleOwner = nil; previousType = type
                return
            }
            if let section = Section(rawValue: type) {
                let target: Stage = switch section {
                case .stateInfo: .stateInfo
                case .countyInfo: .countyInfo
                case .locateMe: .locateMe
                case .locateMeFrequency: .locateMeFrequency
                }
                try advance(to: target, type: type, line: line)
                try flushSystem()
                if section == .stateInfo {
                    guard let id = record.id("StateId", at: 0), infoStates.insert(id).inserted else {
                        throw MasterDatabaseError.badRecord(line: line, type: type, why: "no StateId, or a StateId seen before")
                    }
                }
                try visit(.config(section, record))
                return
            }
            if record.fields == MasterDatabase.endMark {
                try flushSystem()
                stage = .ended
                return
            }
            guard MasterDatabase.children.values.contains(where: { $0.contains(type) }) else {
                throw MasterDatabaseError.unknownRecordType(type, line: line)
            }
            guard stage == .systems, var current = system else {
                throw MasterDatabaseError.misplaced(type, line: line)
            }
            guard MasterDatabase.children[current.kind]!.contains(type) else {
                throw MasterDatabaseError.badRecord(line: line, type: type, why: "not allowed in a \(current.kind.rawValue) system")
            }
            try checkParent(record, line: line, system: current.id)
            current.records.append(record)
            system = current
            previousType = type
        }

        private mutating func advance(to target: Stage, type: String, line: Int) throws {
            guard target >= stage else { throw MasterDatabaseError.misplaced(type, line: line) }
            stage = target
        }

        private mutating func flushSystem() throws {
            guard let done = system else { return }
            system = nil
            if done.kind == .conventional { conventional += 1 } else { trunk += 1 }
            states.insert(done.stateID)
            try visit(.system(done))
        }

        /// Checks the record's parent ID against the nearest parent, and records it as a parent if it is one.
        private mutating func checkParent(_ record: Record, line: Int, system id: String) throws {
            let type = record.type
            func field(_ n: Int) throws -> String {
                guard n < record.fields.count, isID(record.fields[n]) else {
                    throw MasterDatabaseError.badRecord(line: line, type: type, why: "field \(n) is not an ID")
                }
                return record.fields[n]
            }
            func expect(_ got: String, _ want: String?, _ what: String) throws {
                guard got == want else {
                    throw MasterDatabaseError.badRecord(line: line, type: type,
                                                        why: "parent \(got) is not the \(what) above it (\(want ?? "none"))")
                }
            }
            switch type {
            case "AreaState", "AreaCounty", "FleetMap":
                try expect(field(1), id, "system")
            case "C-Group", "T-Group":
                try expect(field(2), id, "system")
                group = try field(1); rectangleOwner = group
            case "Site":
                try expect(field(2), id, "system")
                site = try field(1); rectangleOwner = site
            case "C-Freq", "TGID":
                try expect(field(2), group, "group")
            case "T-Freq":
                try expect(field(2), site, "site")
            case "BandPlan_Mot", "BandPlan_P25":
                try expect(field(1), site, "site")
            case "Rectangle":
                try expect(field(1), rectangleOwner, "group or site")
                // The card blanks this ID (CardRecordNormaliser), so there position is the only link.
                guard ["C-Group", "T-Group", "Site", "Rectangle"].contains(previousType) else {
                    throw MasterDatabaseError.badRecord(line: line, type: type, why: "not directly after its group or site")
                }
            default:
                break
            }
        }

        private func isID(_ field: String) -> Bool {
            guard let equals = field.firstIndex(of: "=") else { return false }
            return field[..<equals].hasSuffix("Id") && Int(field[field.index(after: equals)...]) != nil
        }
    }
}

extension CardTextFile.Record {
    /// The number of an ID field such as `StateId=45`, if parameter `index` is `<name>=<number>`.
    public func id(_ name: String, at index: Int) -> Int? {
        guard let field = self[parameter: index], field.hasPrefix(name + "=") else { return nil }
        return Int(field.dropFirst(name.count + 1))
    }
}

public enum MasterDatabaseError: Error, Equatable, CustomStringConvertible {
    case badHeader(line: Int, expected: String)
    case unsupported(String)
    case unknownRecordType(String, line: Int)
    case misplaced(String, line: Int)
    case badRecord(line: Int, type: String, why: String)
    case noEndMark
    case afterEndMark(line: Int)

    public var description: String {
        switch self {
        case let .badHeader(line, expected): "Line \(line): expected \(expected)."
        case let .unsupported(what): "This master database has \(what); MacSDS knows only TargetModel BCDx36HP, FormatVersion 1.00."
        case let .unknownRecordType(type, line): "Line \(line): unknown record type \(type)."
        case let .misplaced(type, line): "Line \(line): \(type) is out of place."
        case let .badRecord(line, type, why): "Line \(line) (\(type)): \(why)."
        case .noEndMark: "The master database is incomplete: no `File HomePatrol Database` record at the end."
        case let .afterEndMark(line): "Line \(line): data after the end record."
        }
    }
}
