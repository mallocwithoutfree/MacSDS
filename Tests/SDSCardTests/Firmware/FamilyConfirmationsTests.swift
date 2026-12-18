import Foundation
import Testing
@testable import SDSCard

@Suite("Firmware family confirmations")
struct FamilyConfirmationsTests {
    let esn = "00000-0000000-000"  // placeholder: real serial numbers stay out of tests

    func scratchFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MacSDS-families-\(UUID().uuidString)/families.json")
    }

    @Test("Nothing is confirmed until the user confirms; the answer survives a reload")
    func confirmAndReload() throws {
        let file = scratchFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var store = try FamilyConfirmations(file: file)
        #expect(try store.family(model: "SDS100", esn: esn) == nil)
        try store.confirm(FirmwareFamily.named("SDS-100")!, model: "SDS100", esn: esn)
        #expect(try FamilyConfirmations(file: file).family(model: "SDS100", esn: esn)?.name == "SDS-100")
        #expect(try FamilyConfirmations(file: file).family(model: "SDS200", esn: esn) == nil)
    }

    /// The app and the CLI may each hold a store on the same file.
    @Test("Two stores on one file: neither loses the other's confirmation, and reads are current")
    func twoWriters() throws {
        let file = scratchFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var app = try FamilyConfirmations(file: file)
        var cli = try FamilyConfirmations(file: file)
        try cli.confirm(FirmwareFamily.named("SDS-100")!, model: "SDS100", esn: esn)
        #expect(try app.family(model: "SDS100", esn: esn)?.name == "SDS-100")
        try app.confirm(FirmwareFamily.named("SDS200")!, model: "SDS200", esn: esn)
        let fresh = try FamilyConfirmations(file: file)
        #expect(try fresh.family(model: "SDS100", esn: esn)?.name == "SDS-100")
        #expect(try fresh.family(model: "SDS200", esn: esn)?.name == "SDS200")
    }

    @Test("A family of another model cannot be confirmed")
    func wrongModel() throws {
        var store = try FamilyConfirmations(file: scratchFile())
        #expect(throws: FirmwareError.familyNotForModel(family: "SDS200", model: "SDS100")) {
            try store.confirm(FirmwareFamily.named("SDS200")!, model: "SDS100", esn: esn)
        }
    }

    @Test("A damaged confirmations file is an error, not an empty store")
    func damaged() throws {
        let file = scratchFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: file)
        #expect(throws: FirmwareError.self) { try FamilyConfirmations(file: file) }
    }

    @Test("A stored family name this version does not know counts as unconfirmed (the user is asked again)")
    func unknownFamily() throws {
        let file = scratchFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version":1,"scanners":{"SDS100 \#(esn)":"SDS-999"}}"#.utf8).write(to: file)
        let store = try FamilyConfirmations(file: file)
        #expect(try store.family(model: "SDS100", esn: esn) == nil)
    }
}
