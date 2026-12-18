import Foundation
import Testing
@testable import SDSCard

@Suite("Card text files")
struct CardTextFileTests {
    /// The two header lines every card file starts with, as on the test cards (`f_list.cfg` is exactly this).
    static let header = "TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\n"

    @Test("Header-only file: two records, fields kept")
    func headerOnly() throws {
        let file = try CardTextFile(data: Data(Self.header.utf8))
        #expect(file.records.map(\.fields) == [["TargetModel", "BCDx36HP"], ["FormatVersion", "1.00"]])
        #expect(file.targetModel == "BCDx36HP")
        #expect(file.formatVersion == "1.00")
        #expect(try file.data() == Data(Self.header.utf8))
    }

    @Test("Empty fields and a trailing TAB survive a round trip")
    func emptyFields() throws {
        // Edited from a real hpdb.cfg StateInfo line (trailing TAB) and scanner.inf (empty field).
        let text = Self.header + "StateInfo\tStateId=0\tCountryId=0\t_MultipleStates\t\r\nScanner\tSDS100\tX\t1.10.00 \t01\t\t1.00.00\r\n"
        let file = try CardTextFile(data: Data(text.utf8))
        #expect(file.records[2].fields == ["StateInfo", "StateId=0", "CountryId=0", "_MultipleStates", ""])
        #expect(file.records[3][parameter: 2] == "1.10.00 ")
        #expect(file.records[3][parameter: 3] == "01")
        #expect(file.records[3][parameter: 4] == "")
        #expect(file.records[3][parameter: 9] == nil)
        #expect(try file.data() == Data(text.utf8))
    }

    @Test("Faults are refused with the line number", arguments: [
        ("", CardFileError.empty),
        ("TargetModel\tBCDx36HP\nFormatVersion\t1.00\r\n", .bareLF(line: 1)),
        ("TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r", .bareCR(line: 2)),
        ("TargetModel\tBCDx36HP\r\nFormat\rVersion\t1.00\r\n", .bareCR(line: 2)),
        ("TargetModel\tBCDx36HP\r\nFormatVersion\t1.00", .noFinalLineBreak),
        ("TargetModel\tBCDx36HP\r\n\r\nFormatVersion\t1.00\r\n", .emptyLine(line: 2)),
        ("TargetModel\tBCDx36HP\r\nFormatVersion\t1.0\u{e9}\r\n", .notASCII(line: 2, byte: 0xC3)),
        ("TargetModel\tBCD\u{0}x36HP\r\n", .notASCII(line: 1, byte: 0)),
    ])
    func faults(text: String, expected: CardFileError) {
        #expect(throws: expected) { try CardTextFile(data: Data(text.utf8)) }
    }

    @Test("The writer refuses what the reader would refuse")
    func writerRefuses() {
        #expect(throws: CardFileError.notASCII(line: 1, byte: 0x0A)) {
            try CardTextFile(records: [.init(["Name", "a\nb"])]).data()
        }
        #expect(throws: CardFileError.notASCII(line: 1, byte: 0x09)) {
            try CardTextFile(records: [.init(["Name", "a\tb"])]).data()
        }
        #expect(throws: CardFileError.emptyLine(line: 2)) {
            try CardTextFile(records: [.init(["A"]), .init([""])]).data()
        }
    }

    @Test("Every text file on the test cards reads and writes back byte for byte", .enabled(if: LocalCards.available),
          arguments: LocalCards.all)
    func roundTripCard(card: URL) throws {
        let paths = LocalCards.textFiles(in: card)
        #expect(paths.count == 74)
        var records = 0
        for path in paths {
            let original = try Data(contentsOf: card.appendingPathComponent(path))
            let file = try CardTextFile(data: original)
            #expect(file.records.first?.type == "TargetModel", "\(path)")
            #expect(file.records.dropFirst().first?.type == "FormatVersion", "\(path)")
            #expect(try file.data() == original, "\(path)")
            records += file.records.count
        }
        #expect(records > 600_000)
    }
}
