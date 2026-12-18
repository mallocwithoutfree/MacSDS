import Foundation
import Testing
@testable import SDSCard

/// Synthetic favorites folders. The test cards have no favorites, so these follow the File
/// Specification (V1.08, `F-List` 117 fields) plus the shapes sdsctl's notes report from real
/// cards at firmware 1.26.01: an 118-field `F-List`, 9-field `T-Freq`, a bare `UnitID` record and
/// `DQKs_Status`. No real programming data.
enum FavoritesSample {
    static let header = "TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\n"

    /// An `F-List` record: name, file name, LocationControl, Monitor, quick key, number tag, 10
    /// startup keys and 100 S-Qkeys (117 fields), or one more when `extra`.
    static func fList(_ name: String, _ file: String, monitor: String = "On", quickKey: String = "Off",
                      extra: Bool = false) -> String {
        var fields = ["F-List", name, file, "Off", monitor, quickKey, "Off"]
        fields += Array(repeating: "Off", count: 10) + Array(repeating: "On", count: 100)
        if extra { fields.append("Off") }
        return fields.joined(separator: "\t") + "\r\n"
    }

    /// One conventional system (2 departments, 3 channels) and one trunk system (1 site, 1
    /// department, 2 talkgroups), with records the spec lists for favorites and the observed extras.
    static let listFile = header + [
        record(["Conventional", "", "", "Town Fire", "Off", "", "Conventional"], count: 15),
        record(["DQKs_Status", ""], count: 101),
        record(["C-Group", "", "", "Dispatch", "Off", "36.1", "-94.1", "10.0", "Circle"], count: 11),
        record(["C-Freq", "", "", "Main", "Off", "154430000", "FM", "", "3"], count: 18),
        record(["C-Freq", "", "", "Tac", "Off", "154445000", "FM", "", "3"], count: 18),
        record(["C-Group", "", "", "EMS", "Off", "36.1", "-94.1", "10.0", "Circle"], count: 11),
        record(["C-Freq", "", "", "EMS", "Off", "155340000", "FM", "", "4"], count: 18),
        record(["Trunk", "", "", "County P25", "Off", "", "P25Standard"], count: 22),
        record(["DQKs_Status", ""], count: 101),
        record(["Site", "", "", "Simulcast", "Off"], count: 19),
        record(["T-Freq", "", "", "", "", "769956250", "1", "Any"], count: 9),
        record(["BandPlan_P25", ""], count: 34),
        record(["T-Group", "", "", "Sheriff", "Off", "36.1", "-94.1", "25.0", "Circle"], count: 10),
        record(["TGID", "", "", "SO Dispatch", "Off", "TGID=101", "AUTO", "2"], count: 17),
        record(["TGID", "", "", "SO Tac", "Off", "TGID=102", "AUTO", "2"], count: 18),
        "UnitID",
        record(["UnitIds", "", "", "Car 1", "1234"], count: 6),
    ].map { $0 + "\r\n" }.joined()

    /// A folder with `files` (name to text) written as given.
    static func folder(_ files: [String: String]) throws -> URL {
        let folder = try scratchFolder()
        for (name, text) in files {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        return folder
    }
}

@Suite("Favorites catalog")
struct FavoritesCatalogTests {
    @Test("A card without favorites: no lists, nothing unlisted")
    func empty() throws {
        let folder = try FavoritesSample.folder(["f_list.cfg": FavoritesSample.header])
        defer { try? FileManager.default.removeItem(at: folder) }
        let catalog = try FavoritesCatalog.read(folder: folder)
        #expect(catalog == FavoritesCatalog(lists: [], unlistedFiles: [], otherRecords: [:]))
    }

    @Test("Lists in f_list.cfg order, with settings and counts; observed extras counted, not refused")
    func lists() throws {
        let folder = try FavoritesSample.folder([
            "f_list.cfg": FavoritesSample.header
                + FavoritesSample.fList("County", "f_000002.hpd", monitor: "On", quickKey: "1")
                + FavoritesSample.fList("Travel", "f_000001.hpd", monitor: "Off", extra: true),
            "f_000001.hpd": FavoritesSample.listFile,
            "f_000002.hpd": FavoritesSample.header + record(["Conventional", "", "", "Empty", "Off", "", "Conventional"], count: 15) + "\r\n",
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let catalog = try FavoritesCatalog.read(folder: folder)

        #expect(catalog.lists.map(\.name) == ["County", "Travel"])
        #expect(catalog.lists.map(\.position) == [1, 2])
        #expect(catalog.lists.map(\.fieldCount) == [117, 118])
        #expect(catalog.lists.allSatisfy { $0.problem == nil })
        #expect(catalog.unlistedFiles.isEmpty)

        let county = catalog.lists[0]
        #expect(county.monitor == "On" && county.quickKey == "1" && county.numberTag == "Off" && county.locationControl == "Off")
        #expect(county.contents?.systems == 1 && county.contents?.channels == 0)

        var expected = FavoritesCatalog.Contents()
        expected.conventionalSystems = 1
        expected.trunkSystems = 1
        expected.departments = 3
        expected.channels = 5
        expected.sites = 1
        expected.records = 19
        expected.otherRecords = ["DQKs_Status": 2, "T-Freq": 1, "BandPlan_P25": 1, "UnitID": 1, "UnitIds": 1]
        #expect(catalog.lists[1].contents == expected)
        #expect(catalog.lists[1].monitor == "Off")
    }

    @Test("A list whose file is missing, unreadable or not a favorites file is kept, with the problem")
    func problems() throws {
        let folder = try FavoritesSample.folder([
            "f_list.cfg": FavoritesSample.header
                + FavoritesSample.fList("Gone", "f_000009.hpd")
                + FavoritesSample.fList("Bad bytes", "f_000002.hpd")
                + FavoritesSample.fList("Wrong model", "f_000003.hpd")
                + FavoritesSample.fList("Escape", "../HPDB/hpdb.cfg")
                + FavoritesSample.fList("No file", "")
                + FavoritesSample.fList("Twice", "f_000004.hpd")
                + FavoritesSample.fList("Twice again", "F_000004.HPD"),
            "f_000002.hpd": FavoritesSample.header + "Conventional\n",
            "f_000003.hpd": "TargetModel\tBCD996P2\r\nFormatVersion\t1.00\r\n",
            "f_000004.hpd": FavoritesSample.header,
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let catalog = try FavoritesCatalog.read(folder: folder)

        #expect(catalog.lists.count == 7)
        let problems = catalog.lists.map(\.problem)
        #expect(problems[0] == "f_000009.hpd is missing")
        #expect(problems[1] == "f_000002.hpd: Line 3 has an LF without CR.")
        #expect(problems[2]?.contains("TargetModel is BCD996P2") == true)
        #expect(problems[3] == "../HPDB/hpdb.cfg is not a plain file name")
        #expect(problems[4] == "the list names no file")
        #expect(problems[5] == nil)
        #expect(problems[6] == "F_000004.HPD is also the file of an earlier list")
        #expect(catalog.lists.filter { $0.problem != nil }.allSatisfy { $0.contents == nil })
    }

    @Test("File names match without case, as on FAT; unlisted .hpd files are reported, ._ files are not")
    func names() throws {
        let folder = try FavoritesSample.folder([
            "f_list.cfg": FavoritesSample.header + FavoritesSample.fList("Upper", "f_000001.hpd") + "Extra\tx\r\n",
            "F_000001.HPD": FavoritesSample.header,
            "f_000007.hpd": FavoritesSample.header,
            "._f_000001.hpd": "AppleDouble",
            "notes.txt": "x",
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let catalog = try FavoritesCatalog.read(folder: folder)
        #expect(catalog.lists.first?.problem == nil)
        #expect(catalog.lists.first?.contents?.records == 2)
        #expect(catalog.unlistedFiles == ["f_000007.hpd"])
        #expect(catalog.otherRecords == ["Extra": 1])
    }

    @Test("f_list.cfg itself must be readable, with the BCDx36HP header and a file name per list")
    func badConfig() throws {
        for text in ["", "TargetModel\tBCDx36HP\n", "TargetModel\tBCD996P2\r\nFormatVersion\t1.00\r\n",
                     FavoritesSample.header + "F-List\tName only\r\n"] {
            let folder = try FavoritesSample.folder(["f_list.cfg": text])
            defer { try? FileManager.default.removeItem(at: folder) }
            #expect(throws: CardError.self) { try FavoritesCatalog.read(folder: folder) }
        }
        let missing = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: missing) }
        #expect(throws: CardError.self) { try FavoritesCatalog.read(folder: missing) }
    }
}

@Suite("Favorites on the test cards", .enabled(if: LocalCards.available))
struct FavoritesCardTests {
    @Test("Neither card has favorites lists", arguments: LocalCards.all)
    func none(card: URL) throws {
        let catalog = try FavoritesCatalog.read(card: ScannerCard(at: card))
        #expect(catalog.lists.isEmpty && catalog.unlistedFiles.isEmpty && catalog.otherRecords.isEmpty)
    }
}
