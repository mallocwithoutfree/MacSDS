import CryptoKit
import Foundation
import Testing
import zlib
@testable import SDSCard

/// A small master in the real layout, built from shortened records of the 2025 master (one
/// conventional and one trunk system). Not Uniden data in any useful amount.
enum SampleMaster {
    static let lines = [
        "TargetModel\tBCDx36HP",
        "FormatVersion\t1.00",
        "DateModified\t10/05/2025 17:00:01",
        "StateInfo\tStateId=1\tCountryId=1\tAlabama\tAL",
        "StateInfo\tStateId=19\tCountryId=1\tIowa\tIA",
        "CountyInfo\tCountyId=1\tStateId=1\tAutauga",
        "Conventional\tCountyId=2313\tStateId=45\tAbbeville\tOff\t09/03/2025 11:44:42\tConventional",
        "AreaState\tCountyId=2313\tStateId=45",
        "AreaCounty\tCountyId=2313\tCountyId=2313",
        "C-Group\tCGroupId=2261\tCountyId=2313\tEMS\tOff\t34.233450\t-82.466520\t18.0\tCircle",
        "Rectangle\tCGroupId=2261\t32.844000\t-96.820200\t32.818900\t-96.779700",
        "C-Freq\tCFreqId=11576\tCGroupId=2261\tEMS\tOff\t155280000\tFM\t\t9",
        "Trunk\tTrunkId=9740\tStateId=19\t Eastern Iowa Power Cooperative\tOff\t08/13/2021 13:02:49\tDmrOneFrequency",
        "AreaState\tTrunkId=9740\tStateId=19",
        "Site\tSiteId=31095\tTrunkId=9740\tBennett\tOff\t41.772220\t-90.995000\t20.0\tAUTO",
        "T-Freq\tTFreqId=0\tSiteId=31095\t\tOff\t461687500\t1\t2",
        "BandPlan_P25\tSiteId=31095\t406012500\t12500",
        "T-Group\tTGroupId=26372\tTrunkId=9740\tOperations\tOff\t41.249450\t-91.277890\t25.0\tCircle",
        "TGID\tTid=320086\tTGroupId=26372\tOperations 56\tOff\t56\tALL\t34",
        "FleetMap\tTrunkId=9740\t0\t0\t6\t7\t4\t0\t0\t0",
        "LM\tStateId=2\tCountyId=83\tTrunkId=11653\tSiteId=39227\t0\t20\t71.291690\t-156.788360",
        "LM_Frequency\t138015000\t\t010",
        "File\tHomePatrol Database",
    ]

    static func text(_ lines: [String] = lines) -> Data { Data(lines.map { $0 + "\r\n" }.joined().utf8) }

    /// `lines` with line `n` (1-based) replaced, or removed when `with` is nil.
    static func changing(_ n: Int, to replacement: String?) -> [String] {
        var copy = lines
        if let replacement { copy[n - 1] = replacement } else { copy.remove(at: n - 1) }
        return copy
    }
}

/// gzip with the system zlib, for building test inputs.
func gzip(_ data: Data, level: Int32 = 6) -> Data {
    var stream = z_stream()
    precondition(deflateInit2_(&stream, level, Z_DEFLATED, 16 + MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                               ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK)
    defer { deflateEnd(&stream) }
    var output = [UInt8](repeating: 0, count: Int(deflateBound(&stream, UInt(data.count))) + 64)
    var input = [UInt8](data)
    let produced = input.withUnsafeMutableBufferPointer { inp in
        output.withUnsafeMutableBufferPointer { out in
            stream.next_in = inp.baseAddress; stream.avail_in = UInt32(inp.count)
            stream.next_out = out.baseAddress; stream.avail_out = UInt32(out.count)
            precondition(deflate(&stream, Z_FINISH) == Z_STREAM_END)
            return out.count - Int(stream.avail_out)
        }
    }
    return Data(output[0..<produced])
}

@Suite("Streaming record reader")
struct CardRecordReaderTests {
    static func read(_ data: Data, pieces size: Int) throws -> [CardTextFile.Record] {
        var reader = CardRecordReader()
        var records: [CardTextFile.Record] = []
        let bytes = [UInt8](data)
        var start = 0
        while start < bytes.count {
            let end = min(start + size, bytes.count)
            try bytes[start..<end].withUnsafeBufferPointer { try reader.feed($0) { records.append($0) } }
            start = end
        }
        try reader.finish()
        return records
    }

    @Test("Same records however the bytes are cut", arguments: [1, 2, 3, 7, 64, 1 << 20])
    func pieces(size: Int) throws {
        let data = SampleMaster.text()
        #expect(try Self.read(data, pieces: size) == CardTextFile(data: data).records)
        #expect(try Self.read(data, pieces: size).count == SampleMaster.lines.count)
    }

    @Test("Same error however the bytes are cut", arguments: [1, 2, 5, 1 << 20])
    func faultPieces(size: Int) throws {
        let faults: [(String, CardFileError)] = [
            ("", .empty),
            ("A\tB\nC\r\n", .bareLF(line: 1)),
            ("A\r\nB\r", .bareCR(line: 2)),
            ("A\r\nB\rC\r\n", .bareCR(line: 2)),
            ("A\r\nB", .noFinalLineBreak),
            ("A\r\n\r\nB\r\n", .emptyLine(line: 2)),
            ("A\r\nB\u{1}\rC", .notASCII(line: 2, byte: 1)),
        ]
        for (text, expected) in faults {
            #expect(throws: expected) { _ = try Self.read(Data(text.utf8), pieces: size) }
        }
    }
}

@Suite("gzip")
struct GunzipTests {
    static func unpack(_ data: Data, pieceSize: Int = 1 << 20) throws -> Data {
        var out = Data()
        try Gunzip.read(data, pieceSize: pieceSize) { out.append($0) }
        return out
    }

    @Test("Round trip, in small and large pieces", arguments: [7, 4096, 1 << 20])
    func roundTrip(pieceSize: Int) throws {
        let text = Data((0..<20_000).map { "line \($0)\tvalue\r\n" }.joined().utf8)
        #expect(try Self.unpack(gzip(text), pieceSize: pieceSize) == text)
    }

    @Test("Concatenated members read as one stream")
    func members() throws {
        #expect(try Self.unpack(gzip(Data("one\r\n".utf8)) + gzip(Data("two\r\n".utf8))) == Data("one\r\ntwo\r\n".utf8))
    }

    @Test("Damaged, cut-off and foreign input is refused")
    func faults() throws {
        let packed = gzip(Data((0..<5000).map { "record \($0)\r\n" }.joined().utf8))
        #expect(throws: GzipError.notGzip) { try Self.unpack(Data("plain text".utf8)) }
        #expect(throws: GzipError.truncated) { try Self.unpack(packed.prefix(packed.count / 2)) }
        #expect(throws: GzipError.truncated) { try Self.unpack(packed.dropLast(1)) }
        var badCRC = packed
        badCRC[badCRC.count - 6] ^= 0xFF  // inside the CRC-32 of the trailer
        #expect(throws: GzipError.zlib("incorrect data check")) { try Self.unpack(badCRC) }
        var badLength = packed
        badLength[badLength.count - 1] ^= 0x01  // the ISIZE of the trailer
        #expect(throws: GzipError.zlib("incorrect length check")) { try Self.unpack(badLength) }
        #expect(throws: GzipError.trailingData(offset: packed.count)) { try Self.unpack(packed + Data([0, 0, 0])) }
    }
}

@Suite("Master database")
struct MasterDatabaseTests {
    static func items(_ lines: [String] = SampleMaster.lines) throws -> ([MasterDatabase.Item], MasterDatabase.Summary) {
        var items: [MasterDatabase.Item] = []
        let summary = try MasterDatabase.read(unpacked: SampleMaster.text(lines)) { items.append($0) }
        return (items, summary)
    }

    @Test("Sample: header, then config records and whole systems in file order")
    func sample() throws {
        let (items, summary) = try Self.items()
        guard case let .header(header) = items.first else { Issue.record("no header first"); return }
        #expect(header.dateModified == "10/05/2025 17:00:01")
        #expect(header.date == ISO8601DateFormatter().date(from: "2025-10-05T17:00:01Z"))
        #expect(items.count == 1 + 3 + 2 + 2)
        guard case let .system(conventional) = items[4], case let .system(trunk) = items[5] else {
            Issue.record("systems not at 4 and 5"); return
        }
        #expect(conventional.kind == .conventional && conventional.stateID == 45 && conventional.id == "CountyId=2313")
        #expect(conventional.records.count == 6)
        #expect(trunk.kind == .trunk && trunk.stateID == 19 && trunk.name == " Eastern Iowa Power Cooperative")
        #expect(trunk.records.map(\.type) == ["Trunk", "AreaState", "Site", "T-Freq", "BandPlan_P25", "T-Group", "TGID", "FleetMap"])
        #expect(items[6] == .config(.locateMe, CardTextFile.Record(SampleMaster.lines[20].components(separatedBy: "\t"))))
        #expect(summary.recordCount == SampleMaster.lines.count)
        #expect(summary.countsByType["AreaState"] == 2)
        #expect(summary.conventionalSystems == 1 && summary.trunkSystems == 1)
        #expect(summary.statesWithSystems == [45, 19])
        #expect(summary.statesWithoutInfo == [45])
    }

    @Test("Writing every item's records back, plus the end mark, gives the input bytes")
    func reassembles() throws {
        let (items, _) = try Self.items()
        #expect(try CardTextFile(records: Self.records(items) + [.init(MasterDatabase.endMark)]).data() == SampleMaster.text())
    }

    static func records(_ items: [MasterDatabase.Item]) -> [CardTextFile.Record] {
        items.flatMap { item -> [CardTextFile.Record] in
            switch item {
            case let .header(h): h.records
            case let .config(_, r): [r]
            case let .system(s): s.records
            }
        }
    }

    @Test("Layout faults are refused with the line", arguments: [
        (SampleMaster.changing(1, to: "TargetModel\tBCD536HP"), MasterDatabaseError.unsupported("TargetModel BCD536HP")),
        (SampleMaster.changing(2, to: "FormatVersion\t2.00"), .unsupported("FormatVersion 2.00")),
        (SampleMaster.changing(2, to: nil), .badHeader(line: 2, expected: "FormatVersion")),
        (SampleMaster.changing(3, to: "DateModified\t2025-10-05"), .badHeader(line: 3, expected: "DateModified MM/dd/yyyy HH:mm:ss")),
        (SampleMaster.changing(6, to: "Mystery\tX=1"), .unknownRecordType("Mystery", line: 6)),
        (SampleMaster.changing(6, to: "C-Group\tCGroupId=1\tCountyId=2313\tX"), .misplaced("C-Group", line: 6)),
        (SampleMaster.changing(13, to: "CountyInfo\tCountyId=1\tStateId=1\tAutauga"), .misplaced("CountyInfo", line: 13)),
        (SampleMaster.changing(21, to: "StateInfo\tStateId=1\tCountryId=1\tAlabama\tAL"), .misplaced("StateInfo", line: 21)),
        (SampleMaster.changing(23, to: nil), .noEndMark),
        (SampleMaster.changing(5, to: "StateInfo\tStateId=1\tCountryId=1\tAlabama\tAL"),
         .badRecord(line: 5, type: "StateInfo", why: "no StateId, or a StateId seen before")),
        (SampleMaster.lines + ["LM_Frequency\t1\t\t010"], .afterEndMark(line: 24)),
    ])
    func layoutFaults(lines: [String], expected: MasterDatabaseError) {
        #expect(throws: expected) { _ = try Self.items(lines) }
    }

    @Test("A record whose parent is not the nearest one above it is refused", arguments: [
        (12, "C-Freq\tCFreqId=1\tCGroupId=9999\tEMS"),
        (11, "Rectangle\tCGroupId=1\t1\t2\t3\t4"),
        (14, "AreaState\tTrunkId=1\tStateId=19"),
        (16, "T-Freq\tTFreqId=0\tSiteId=1\t\tOff"),
        (17, "BandPlan_P25\tSiteId=1\t406012500"),
        (19, "TGID\tTid=1\tTGroupId=1\tX"),
        (20, "FleetMap\tTrunkId=1\t0"),
        (15, "Site\tSiteId=31095\tTrunkId=1\tBennett"),
    ])
    func parentFaults(line: Int, text: String) {
        let error = #expect(throws: MasterDatabaseError.self) { _ = try Self.items(SampleMaster.changing(line, to: text)) }
        guard case let .badRecord(at, _, why) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(at == line && why.contains("parent"))
    }

    @Test("A Rectangle not directly after its group or site is refused")
    func rectanglePosition() {
        // Lines 10-12 are C-Group, Rectangle, C-Freq. Put the Rectangle after the C-Freq: its owner is
        // still the nearest group, but it no longer follows it, and on a card position is the only link.
        var lines = SampleMaster.lines
        lines.swapAt(10, 11)
        let error = #expect(throws: MasterDatabaseError.self) { _ = try Self.items(lines) }
        guard case let .badRecord(line, "Rectangle", why) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(line == 12 && why.contains("not directly after"))
    }

    @Test("A trunk record inside a conventional system is refused")
    func wrongKind() {
        let error = #expect(throws: MasterDatabaseError.self) {
            _ = try Self.items(SampleMaster.changing(12, to: "Site\tSiteId=1\tCountyId=2313\tX"))
        }
        guard case let .badRecord(line, type, why) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(line == 12 && type == "Site" && why.contains("Conventional"))
    }

    @Test("A system without MyId and StateId is refused")
    func badSystem() {
        let error = #expect(throws: MasterDatabaseError.self) {
            _ = try Self.items(SampleMaster.changing(13, to: "Trunk\tTrunkId=9740\tCountyId=19\tX"))
        }
        guard case .badRecord(13, "Trunk", _) = error else { Issue.record("\(String(describing: error))"); return }
    }

    @Test("gzip-packed sample reads the same")
    func packed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacSDS-master-\(UUID().uuidString).gz")
        try gzip(SampleMaster.text()).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var items: [MasterDatabase.Item] = []
        try MasterDatabase.read(url) { items.append($0) }
        #expect(items == (try Self.items()).0)
    }
}

/// The real master in `LocalData/master/` (git-ignored: Uniden data). Skipped where absent.
enum LocalMaster {
    static let folder = LocalCards.root.deletingLastPathComponent().appendingPathComponent("master", isDirectory: true)
    static let files: [URL] = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        .filter { $0.hasPrefix("MasterHpdb_") && $0.hasSuffix(".gz") }.sorted()
        .map { folder.appendingPathComponent($0) }
    static var available: Bool { !files.isEmpty }
}

@Suite("Real master database", .enabled(if: LocalMaster.available), .timeLimit(.minutes(2)))
struct RealMasterTests {
    @Test("Reads whole and writes back byte for byte (SHA-256 of the unpacked bytes)", arguments: LocalMaster.files)
    func roundTrip(url: URL) throws {
        var unpacked = SHA256()
        try Gunzip.read(url) { unpacked.update(bufferPointer: UnsafeRawBufferPointer($0)) }

        var rewritten = SHA256()
        var countByType: [String: Int] = [:]
        var systems = 0
        func write(_ records: [CardTextFile.Record]) throws {
            for record in records { countByType[record.type, default: 0] += 1 }
            rewritten.update(data: try CardTextFile(records: records).data())
        }
        let summary = try MasterDatabase.read(url) { item in
            switch item {
            case let .header(h): try write(h.records)
            case let .config(_, r): try write([r])
            case let .system(s): systems += 1; try write(s.records)
            }
        }
        try write([.init(MasterDatabase.endMark)])

        #expect(rewritten.finalize() == unpacked.finalize())
        #expect(countByType == summary.countsByType)
        #expect(summary.recordCount == countByType.values.reduce(0, +))
        #expect(systems == summary.conventionalSystems + summary.trunkSystems)
        #expect(summary.countsByType["Conventional"] == summary.conventionalSystems)
        #expect(summary.countsByType["Trunk"] == summary.trunkSystems)
        #expect(summary.header.date != nil)
    }

    @Test("Sentinel 3.02.00's master: counts measured with awk on 2026-12-15")
    func sentinelMaster() throws {
        guard let url = LocalMaster.files.first(where: { $0.lastPathComponent.contains("10_05_2025") }) else { return }
        let summary = try MasterDatabase.read(url) { _ in }
        #expect(summary.header.dateModified == "10/05/2025 17:00:01")
        #expect(summary.recordCount == 689_184)
        #expect(summary.countsByType["StateInfo"] == 68)
        #expect(summary.countsByType["CountyInfo"] == 3849)
        #expect(summary.conventionalSystems == 9300)
        #expect(summary.trunkSystems == 5541)
        #expect(summary.countsByType["TGID"] == 212_699)
        #expect(summary.countsByType["C-Freq"] == 203_436)
        #expect(summary.statesWithSystems.count == 71)
        #expect(summary.statesWithoutInfo == [57, 181, 184])
    }
}
