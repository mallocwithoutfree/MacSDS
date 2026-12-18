import Testing
@testable import SDSCard

@Suite("Master database files on the server")
struct MasterFileTests {
    let serverNames = FTPListing.parse(nameList: FTPTranscript.homepatrol.listing("NLST")!)

    @Test("Names parse to their date; the newest on the server is 12/13/2026")
    func names() throws {
        let masters = serverNames.compactMap(MasterFile.init(fileName:))
        #expect(masters.count == 186)
        let newest = try #require(MasterFile.newest(among: serverNames))
        #expect(newest.fileName == "MasterHpdb_12_13_2026.gz")
        #expect(newest.dateText == "12/13/2026")
        #expect(MasterFile(fileName: "MasterHpdb_13_01_2026.gz") == nil)
        #expect(MasterFile(fileName: "MasterHpdb_12_13_2026.zip") == nil)
        #expect(MasterFile(fileName: "MasterHpdb_١٢_13_2026.gz") == nil)
    }

    @Test("Newer than the card's database by calendar day", arguments: [
        ("03/06/2022 17:00:01", true),  // the test SDS100 card
        ("12/13/2026 08:00:00", false),  // the same master already applied
        ("12/14/2026 08:00:00", false),
    ])
    func newerThanCard(cardDate: String, newer: Bool) throws {
        let master = try #require(MasterFile(fileName: "MasterHpdb_12_13_2026.gz"))
        #expect(try master.isNewer(thanCardDate: cardDate) == newer)
    }

    @Test("A card date that is not MM/DD/YYYY hh:mm:ss is an error, not 'up to date'")
    func badCardDate() throws {
        let master = try #require(MasterFile(fileName: "MasterHpdb_12_13_2026.gz"))
        #expect(throws: UpdateError.unreadableCardDate("2026-12-13")) { try master.isNewer(thanCardDate: "2026-12-13") }
    }
}
