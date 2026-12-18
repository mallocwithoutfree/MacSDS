import Testing
@testable import SDSCard

@Suite("Is a MAIN update available (review finding 2: no 'up to date' without an answer)")
struct MainUpdateTests {
    let names = FTPListing.parse(nameList: FTPTranscript.homepatrol.listing("NLST")!)
    let us100 = FirmwareFamily.named("SDS-100")!

    @Test("Older installed: the newest is offered")
    func available() throws {
        #expect(try MainUpdate.check(installed: "1.10.00", family: us100, names: names)
            == .available(FirmwareImage(fileName: "SDS-100_V1_26_01.bin")!))
    }

    @Test("Same version installed: up to date")
    func upToDate() throws {
        #expect(try MainUpdate.check(installed: "1.26.01", family: us100, names: names)
            == .upToDate(FirmwareImage(fileName: "SDS-100_V1_26_01.bin")!))
    }

    @Test("No image for the family on the server: says so")
    func noneOnServer() throws {
        #expect(try MainUpdate.check(installed: "1.10.00", family: us100, names: ["SDS200_V1_26_01.bin"]) == .noneOnServer)
    }

    @Test("An installed version that does not parse is an error")
    func unreadable() {
        #expect(throws: FirmwareError.unreadableInstalledVersion("1.10")) {
            try MainUpdate.check(installed: "1.10", family: us100, names: names)
        }
    }
}
