import CryptoKit
import Foundation
import Testing
@testable import SDSCard

typealias Record = CardTextFile.Record

/// A record of `type` with the given leading fields, padded with empty fields to `count`.
func record(_ fields: [String], count: Int) -> String {
    (fields + Array(repeating: "", count: max(0, count - fields.count))).joined(separator: "\t")
}

func scratchFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacSDS-split-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Card record normaliser")
struct CardRecordNormaliserTests {
    @Test("Master records get the card's padding", arguments: [
        ("Conventional\tCountyId=1\tStateId=1\tAutauga\tOff\t09/03/2025 11:44:42\tConventional",
         "Conventional\tCountyId=1\tStateId=1\tAutauga\tOff\t\tConventional\t\t\t\t\t\t\t\t"),
        ("C-Group\tCGroupId=2\tCountyId=1\tEMS\tOff\t34.2\t-82.4\t18.0\tCircle",
         "C-Group\tCGroupId=2\tCountyId=1\tEMS\tOff\t34.2\t-82.4\t18.0\tCircle\tOff\tGlobal"),
        ("C-Freq\tCFreqId=3\tCGroupId=2\tEMS\tOff\t155280000\tFM\tNAC=SRCH\t9",
         "C-Freq\tCFreqId=3\tCGroupId=2\tEMS\tOff\t155280000\tFM\tNAC=Srch\t9\t\t\t\t\t\t\t\t\t"),
        ("C-Freq\tCFreqId=3\tCGroupId=2\tEMS\tOff\t155280000\tFM\tNAC=293\t9",
         "C-Freq\tCFreqId=3\tCGroupId=2\tEMS\tOff\t155280000\tFM\tNAC=293\t9\t\t\t\t\t\t\t\t\t"),
        (record(["Site", "SiteId=4", "TrunkId=5", "A", "Off"], count: 17) + "\tSRCH",
         record(["Site", "SiteId=4", "TrunkId=5", "A", "Off"], count: 17) + "\tSrch\tGlobal"),
        (record(["Site", "SiteId=4", "TrunkId=5", "A", "Off"], count: 17) + "\t2A0",
         record(["Site", "SiteId=4", "TrunkId=5", "A", "Off"], count: 17) + "\t2A0\tGlobal"),
        ("T-Group\tTGroupId=6\tTrunkId=5\tOps\tOff\t41.2\t-91.2\t25.0\tCircle",
         "T-Group\tTGroupId=6\tTrunkId=5\tOps\tOff\t41.2\t-91.2\t25.0\tCircle\t"),
        ("T-Freq\tTFreqId=0\tSiteId=4\t\tOff\t461687500\t1\t2", "T-Freq\tTFreqId=0\tSiteId=4\t\t\t461687500\t1\t2"),
        (record(["Trunk", "TrunkId=5", "StateId=19", "X", "Off", "08/13/2021 13:02:49", "P25Standard"], count: 22),
         record(["Trunk", "TrunkId=5", "StateId=19", "X", "Off", "", "P25Standard"], count: 22)),
        ("AreaState\tTrunkId=5\tStateId=19", "AreaState\tTrunkId=5\tStateId=19"),
        ("Rectangle\tTGroupId=6\t32.8\t-96.8\t32.7\t-96.7", "Rectangle\t\t32.8\t-96.8\t32.7\t-96.7"),
    ])
    func normalises(master: String, card: String) throws {
        let normalised = try CardRecordNormaliser.card(Record(master.components(separatedBy: "\t")))
        #expect(normalised.fields.joined(separator: "\t") == card)
        // A card record is already in card form: unchanged.
        #expect(try CardRecordNormaliser.card(normalised) == normalised)
    }

    @Test("Unknown types and field counts are refused")
    func refuses() {
        #expect(throws: NormaliseError.unknownType("Mystery")) { try CardRecordNormaliser.card(Record(["Mystery", "X=1"])) }
        #expect(throws: NormaliseError.fieldCount(type: "C-Group", count: 10, expected: [9, 11])) {
            try CardRecordNormaliser.card(Record(["C-Group"] + Array(repeating: "x", count: 9)))
        }
        #expect(throws: NormaliseError.fieldCount(type: "TGID", count: 16, expected: [17, 17])) {
            try CardRecordNormaliser.card(Record(["TGID"] + Array(repeating: "x", count: 15)))
        }
    }
}

/// A master with full-length records: three states with StateInfo (0, 1, 19), one system in a
/// state without StateInfo (57).
enum SplitSample {
    static let header = ["TargetModel\tBCDx36HP", "FormatVersion\t1.00", "DateModified\t10/05/2025 17:00:01"]
    static let config = ["StateInfo\tStateId=0\tCountryId=0\t_MultipleStates\t", "StateInfo\tStateId=1\tCountryId=1\tAlabama\tAL",
                         "StateInfo\tStateId=19\tCountryId=1\tIowa\tIA", "CountyInfo\tCountyId=1\tStateId=1\tAutauga"]
    static let multi = ["Conventional\tAgencyId=7836\tStateId=0\tAir Shows - USA\tOff\t09/03/2025 11:44:42\tConventional",
                        "AreaState\tAgencyId=7836\tStateId=0", "AreaCounty\tAgencyId=7836\tCountyId=0"]
    static let alabama = ["Conventional\tCountyId=1\tStateId=1\tAutauga\tOff\t09/03/2025 11:44:42\tConventional",
                          "C-Group\tCGroupId=2\tCountyId=1\tEMS\tOff\t34.2\t-82.4\t18.0\tCircle",
                          "C-Freq\tCFreqId=3\tCGroupId=2\tEMS\tOff\t155280000\tFM\tNAC=SRCH\t9"]
    static let iowa = [record(["Trunk", "TrunkId=5", "StateId=19", "X", "Off", "08/13/2021 13:02:49", "P25Standard"], count: 22),
                       record(["Site", "SiteId=4", "TrunkId=5", "A", "Off"], count: 17) + "\tSRCH",
                       "T-Freq\tTFreqId=0\tSiteId=4\t\tOff\t461687500\t1\t2"]
    static let guam = [record(["Trunk", "TrunkId=9", "StateId=184", "Guam Government", "Off", "", "LTR"], count: 22)]
    static let second = ["Conventional\tCountyId=7\tStateId=1\tBaldwin\tOff\t09/03/2025 11:44:42\tConventional"]
    static let locate = ["LM\tStateId=1\tCountyId=1\tTrunkId=5\tSiteId=4\t0\t20\t71.2\t-156.7", "LM_Frequency\t138015000\t\t010"]

    static var lines: [String] { header + config + multi + alabama + iowa + guam + second + locate + ["File\tHomePatrol Database"] }
    static func data(_ lines: [String]) -> Data { Data(lines.map { $0 + "\r\n" }.joined().utf8) }

    static func split(_ lines: [String] = lines, into folder: URL) throws -> HPDBSplitter.Result {
        var splitter = try HPDBSplitter(into: folder)
        try MasterDatabase.read(unpacked: data(lines)) { try splitter.take($0) }
        return try splitter.finish()
    }
}

@Suite("HPDB splitter")
struct HPDBSplitterTests {
    @Test("Sample: hpdb.cfg and one normalised file per state; a state without StateInfo is left out")
    func sample() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try SplitSample.split(into: folder)

        #expect(try CardListing.names(in: folder) == ["hpdb.cfg", "s_000000.hpd", "s_000001.hpd", "s_000019.hpd"])
        #expect(result.files.map(\.name) == ["hpdb.cfg", "s_000000.hpd", "s_000001.hpd", "s_000019.hpd"])
        #expect(result.dateModified == "10/05/2025 17:00:01")
        #expect(result.skipped == [.init(stateID: 184, id: "TrunkId=9", name: "Guam Government")])

        func text(_ name: String) throws -> String { try String(contentsOf: folder.appendingPathComponent(name), encoding: .ascii) }
        let card = SplitSample.header.prefix(2).map { $0 + "\r\n" }.joined()
        #expect(try text("hpdb.cfg") == (SplitSample.header + SplitSample.config + SplitSample.locate).map { $0 + "\r\n" }.joined())
        #expect(try text("s_000001.hpd") == card + [
            "Conventional\tCountyId=1\tStateId=1\tAutauga\tOff\t\tConventional\t\t\t\t\t\t\t\t",
            "C-Group\tCGroupId=2\tCountyId=1\tEMS\tOff\t34.2\t-82.4\t18.0\tCircle\tOff\tGlobal",
            "C-Freq\tCFreqId=3\tCGroupId=2\tEMS\tOff\t155280000\tFM\tNAC=Srch\t9\t\t\t\t\t\t\t\t\t",
            "Conventional\tCountyId=7\tStateId=1\tBaldwin\tOff\t\tConventional\t\t\t\t\t\t\t\t",
        ].map { $0 + "\r\n" }.joined())
        #expect(try text("s_000019.hpd").contains("\tSrch\tGlobal\r\n"))
        #expect(try text("s_000019.hpd").contains("T-Freq\tTFreqId=0\tSiteId=4\t\t\t461687500\t1\t2\r\n"))

        for file in result.files {
            let data = try Data(contentsOf: folder.appendingPathComponent(file.name))
            #expect(file.bytes == data.count)
            #expect(file.sha256 == SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
            #expect(file.records == (try CardTextFile(data: data)).records.count)
        }
    }

    @Test("The output folder must be empty, hidden AppleDouble files included")
    func folderNotEmpty() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appendingPathComponent("._hpdb.cfg"))
        #expect(throws: SplitError.folderNotEmpty(folder, ["._hpdb.cfg"])) { try HPDBSplitter(into: folder) }
    }

    @Test("A state with StateInfo but no system is refused")
    func emptyState() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var lines = SplitSample.lines
        lines.insert("StateInfo\tStateId=2\tCountryId=1\tAlaska\tAK", at: 5)
        #expect(throws: SplitError.stateWithoutSystems(2)) { try SplitSample.split(lines, into: folder) }
    }
}

/// The revised conversion oracle, step 1 (`docs/research/database-update.md`): join a card's
/// `hpdb.cfg` and state files back into one master-shaped file, read it with the master parser,
/// split it again, and require every file to equal the card's byte for byte.
@Suite("Join-then-split oracle on the test cards", .enabled(if: LocalCards.available), .timeLimit(.minutes(3)))
struct JoinThenSplitTests {
    static func join(_ hpdb: URL) throws -> (data: Data, stateFiles: [String]) {
        let config = try CardTextFile(contentsOf: hpdb.appendingPathComponent("hpdb.cfg")).records
        let stateFiles = try CardListing.names(in: hpdb).filter { $0.hasPrefix("s_") && $0.hasSuffix(".hpd") }
        var records = config.filter { ["TargetModel", "FormatVersion", "DateModified", "StateInfo", "CountyInfo"].contains($0.type) }
        for name in stateFiles {
            // Back to master shape where the card dropped information: a Rectangle's MyId is empty on
            // the card and is the group or site it follows (the parser checks both, the normaliser blanks it).
            var owner = ""
            for var record in try CardTextFile(contentsOf: hpdb.appendingPathComponent(name)).records.dropFirst(2) {
                if ["C-Group", "T-Group", "Site"].contains(record.type) { owner = record.fields[1] }
                if record.type == "Rectangle", record.fields[1].isEmpty { record.fields[1] = owner }
                records.append(record)
            }
        }
        records += config.filter { ["LM", "LM_Frequency"].contains($0.type) }
        records.append(Record(MasterDatabase.endMark))
        // The card's hpdb.cfg must be exactly these sections in this order, or the join is wrong.
        #expect(config.map(\.type) == config.map(\.type).sorted { order($0) < order($1) })
        return (try CardTextFile(records: records).data(), stateFiles)
    }

    static func order(_ type: String) -> Int {
        ["TargetModel", "FormatVersion", "DateModified", "StateInfo", "CountyInfo", "LM", "LM_Frequency"].firstIndex(of: type) ?? 99
    }

    @Test("Every HPDB file comes back byte for byte", arguments: LocalCards.all)
    func roundTrip(card: URL) throws {
        let hpdb = card.appendingPathComponent("BCDx36HP/HPDB")
        let (joined, stateFiles) = try Self.join(hpdb)
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        var splitter = try HPDBSplitter(into: folder)
        try MasterDatabase.read(unpacked: joined) { try splitter.take($0) }
        let result = try splitter.finish()

        #expect(result.skipped.isEmpty)
        #expect(try CardListing.names(in: folder) == ["hpdb.cfg"] + stateFiles)
        #expect(try CardListing.names(in: hpdb).filter { !$0.hasPrefix(".") } == ["hpdb.cfg"] + stateFiles)
        for name in ["hpdb.cfg"] + stateFiles {
            let ours = try Data(contentsOf: folder.appendingPathComponent(name))
            let theirs = try Data(contentsOf: hpdb.appendingPathComponent(name))
            #expect(ours == theirs, "\(name) differs")
        }
    }
}

@Suite("Splitting the real master", .enabled(if: LocalMaster.available), .timeLimit(.minutes(3)))
struct RealMasterSplitTests {
    @Test("Card-shaped output: card field counts, no master-only spellings, one file per StateInfo", arguments: LocalMaster.files)
    func split(url: URL) throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var stateInfo: [Int] = []
        var splitter = try HPDBSplitter(into: folder)
        try MasterDatabase.read(url) { item in
            if case let .config(.stateInfo, r) = item { stateInfo.append(r.id("StateId", at: 0)!) }
            try splitter.take(item)
        }
        let result = try splitter.finish()

        #expect(result.files.map(\.name) == ["hpdb.cfg"] + stateInfo.sorted().map(HPDBSplitter.stateFileName))
        #expect(try CardListing.names(in: folder) == result.files.map(\.name))
        #expect(Set(result.skipped.map(\.stateID)).isDisjoint(with: stateInfo))
        if url.lastPathComponent.contains("10_05_2025") {
            #expect(Set(result.skipped.map(\.stateID)) == [57, 181, 184])
            #expect(result.skipped.count == 10)
        }
        for file in result.files {
            let data = try Data(contentsOf: folder.appendingPathComponent(file.name))
            #expect(file.bytes == data.count && file.sha256 == SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
            let records = try CardTextFile(data: data).records
            #expect(file.records == records.count)
            for record in records where CardRecordNormaliser.fieldCounts[record.type] != nil {
                guard record.fields.count == CardRecordNormaliser.fieldCounts[record.type]!.card else {
                    Issue.record("\(file.name): \(record.type) has \(record.fields.count) fields"); return
                }
                switch record.type {
                case "Conventional", "Trunk": #expect(record.fields[5] == "")
                case "T-Freq": #expect(record.fields[4] == "")
                case "Site": #expect(record.fields[17] != "SRCH")
                case "C-Freq": #expect(record.fields[7] != "NAC=SRCH")
                default: break
                }
            }
        }
    }
}
