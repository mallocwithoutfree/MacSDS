import Foundation
import Testing
@testable import SDSCard

@Suite("Scanner card detection", .enabled(if: LocalCards.available))
struct ScannerCardTests {
    @Test("The test SDS100 card: model, versions, database date")
    func sds100() throws {
        let card = try ScannerCard(at: #require(LocalCards.card("sds100")))
        #expect(card.info.model == "SDS100")
        #expect(card.info.firmwareVersion == "1.10.00")  // VER said "Version 1.10.00"
        #expect(card.info.fields[3] == "1.10.00 ")       // as written, with its trailing space
        #expect(card.info.subCPUVersion == "1.02.01")
        #expect(card.info.zipTableVersion == "1.00.00")
        #expect(card.info.cityTableVersion == "1.00.00")
        #expect(card.info.esn.wholeMatch(of: /\d{5}-\d{9}-[0-9A-F]{3}/) != nil)
        #expect(card.databaseDateModified == "03/06/2022 17:00:01")
        #expect(card.databaseDate == Date(timeIntervalSince1970: 1_646_586_001))
    }

    @Test("The test SDS200 card: model, versions, database date")
    func sds200() throws {
        let card = try ScannerCard(at: #require(LocalCards.card("sds200")))
        #expect(card.info.model == "SDS200")
        #expect(card.info.firmwareVersion == "1.10.07")  // VER said "Version 1.10.07"
        #expect(card.info.subCPUVersion == "1.02.01")
        #expect(card.databaseDateModified == "03/14/2021 17:00:02")
    }

    @Test("The BCDx36HP folder itself can be given instead of the card root")
    func openFolder() throws {
        let root = try #require(LocalCards.card("sds100"))
        let card = try ScannerCard(at: root.appendingPathComponent("BCDx36HP"))
        #expect(card.root.standardizedFileURL.path == root.standardizedFileURL.path)
    }

    @Test("A folder that is not a card is refused")
    func notACard() {
        let somewhere = LocalCards.root.deletingLastPathComponent()
        #expect(throws: CardError.noScannerFolder(somewhere.standardizedFileURL.path)) {
            try ScannerCard(at: somewhere)
        }
    }

    @Test("Missing parts are refused", arguments: ["scanner.inf", "profile.cfg", "HPDB/hpdb.cfg",
                                                   "favorites_lists/f_list.cfg", "firmware"])
    func missingParts(name: String) throws {
        let copy = try LocalCards.scratchCopy(of: #require(LocalCards.card("sds100")))
        defer { try? FileManager.default.removeItem(at: copy) }
        #expect(try ScannerCard(at: copy).info.model == "SDS100")  // the scratch copy itself is accepted
        try FileManager.default.removeItem(at: copy.appendingPathComponent("BCDx36HP/\(name)"))
        #expect(throws: CardError.missing(name)) { try ScannerCard(at: copy) }
    }

    @Test("A BCD436HP card, same folder and files, is refused")
    func otherModel() throws {
        let copy = try LocalCards.scratchCopy(of: #require(LocalCards.card("sds100")))
        defer { try? FileManager.default.removeItem(at: copy) }
        try edit(copy, "scanner.inf") { $0.replacingOccurrences(of: "\tSDS100\t", with: "\tBCD436HP\t") }
        #expect(throws: CardError.unsupportedModel("BCD436HP")) { try ScannerCard(at: copy) }
    }

    @Test("Malformed scanner.inf and hpdb.cfg are refused", arguments: [
        ("scanner.inf", "\r\n", "\n"),                         // LF line endings
        ("scanner.inf", "TargetModel\tBCDx36HP", "TargetModel\tBCD996P2"),
        ("scanner.inf", "Scanner\t", "Scanners\t"),             // no Scanner record
        ("scanner.inf", "\t1.02.01", ""),                      // a field short
        ("HPDB/hpdb.cfg", "DateModified\t", "DateChanged\t"),
    ])
    func malformed(name: String, find: String, replace: String) throws {
        let copy = try LocalCards.scratchCopy(of: #require(LocalCards.card("sds100")))
        defer { try? FileManager.default.removeItem(at: copy) }
        try edit(copy, name) { $0.replacingOccurrences(of: find, with: replace) }
        #expect {
            try ScannerCard(at: copy)
        } throws: { error in
            guard case let .malformed(file, _)? = error as? CardError else { return false }
            return file == name
        }
    }

    private func edit(_ card: URL, _ name: String, _ change: (String) -> String) throws {
        let url = card.appendingPathComponent("BCDx36HP/\(name)")
        let text = try String(contentsOf: url, encoding: .ascii)
        let changed = change(text)
        #expect(changed != text, "the edit must change \(name)")
        try Data(changed.utf8).write(to: url)
    }
}

/// scanner.inf placeholders, as the test SDS100 wrote them on 2026-12-16 after a stopped USB copy.
@Suite("scanner.inf placeholders")
struct ScannerInfoPlaceholderTests {
    @Test("Placeholder values are recognised", arguments: ["XXXXX-XXXXXXXXX-XXX", "VX.XX.XX", "X.XX.XX", "vx.xx.xx"])
    func placeholder(value: String) {
        #expect(ScannerInfo.isPlaceholder(value))
    }

    @Test("Real values are not placeholders",
          arguments: ["12345-123456789-1AB", "1.02.01", "1.26.01", "V1.03.15", "", "SDS100", "XX-1"])
    func real(value: String) {
        #expect(!ScannerInfo.isPlaceholder(value))
    }
}

@Suite("scanner.inf placeholders on a card", .enabled(if: LocalCards.available))
struct ScannerCardPlaceholderTests {
    let files = FileManager.default

    /// A scratch copy of the test SDS100 card with the placeholders the scanner wrote, ESN and SUB.
    func placeholderCard() throws -> URL {
        let copy = try LocalCards.scratchCopy(of: #require(LocalCards.card("sds100")))
        let url = copy.appendingPathComponent("BCDx36HP/scanner.inf")
        let text = try String(contentsOf: url, encoding: .ascii)
        let changed = text.replacing(/\d{5}-\d{9}-[0-9A-F]{3}/, with: "XXXXX-XXXXXXXXX-XXX")
            .replacingOccurrences(of: "\t1.02.01", with: "\tVX.XX.XX")
        #expect(changed != text)
        try Data(changed.utf8).write(to: url)
        return copy
    }

    @Test("The card still opens and says which fields are placeholders")
    func readable() throws {
        let copy = try placeholderCard()
        defer { try? files.removeItem(at: copy) }
        let card = try ScannerCard(at: copy)
        #expect(card.info.placeholderFields == ["ESN", "SUB version"])
        #expect(throws: CardError.placeholderInfo(["ESN", "SUB version"])) { try card.requireRealInfo() }
        #expect(throws: Never.self) { try ScannerCard(at: #require(LocalCards.card("sds100"))).requireRealInfo() }
    }

    @Test("No backup is made: it would be filed under the placeholder ESN")
    func noBackup() throws {
        let copy = try placeholderCard()
        let backups = files.temporaryDirectory.appendingPathComponent("MacSDS-backups-\(UUID().uuidString)")
        defer { try? files.removeItem(at: copy); try? files.removeItem(at: backups) }
        #expect(throws: CardError.placeholderInfo(["ESN", "SUB version"])) {
            try CardBackup.create(from: ScannerCard(at: copy), into: backups)
        }
        #expect(!files.fileExists(atPath: backups.path))
    }

    @Test("No family is confirmed under a placeholder ESN, and no firmware target is made")
    func noFamily() throws {
        let copy = try placeholderCard()
        let store = files.temporaryDirectory.appendingPathComponent("MacSDS-families-\(UUID().uuidString).json")
        defer { try? files.removeItem(at: copy); try? files.removeItem(at: store) }
        var confirmations = try FamilyConfirmations(file: store)
        let card = try ScannerCard(at: copy)
        #expect(throws: CardError.placeholderInfo(["ESN"])) {
            try confirmations.confirm(#require(FirmwareFamily.named("SDS-100")), model: "SDS100", esn: card.info.esn)
        }
        #expect(!files.fileExists(atPath: store.path))
        #expect(throws: CardError.placeholderInfo(["ESN", "SUB version"])) {
            try FirmwareTarget(card: card, confirmations: confirmations)
        }
    }
}
