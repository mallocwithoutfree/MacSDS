import Foundation
import Testing
@testable import SDSCard

@Suite("FTP listings")
struct FTPListingTests {
    let transcript = FTPTranscript.homepatrol

    @Test("The real LIST parses whole, with the same names as NLST")
    func realList() throws {
        let entries = try FTPListing.parse(list: try #require(transcript.listing("LIST")))
        let names = FTPListing.parse(nameList: try #require(transcript.listing("NLST")))
        #expect(entries.count == 348)
        #expect(entries.map(\.name) == names)
        #expect(entries.filter(\.isDirectory).map(\.name) == ["archive"])
        #expect(entries.first { $0.name == "SDS-100-SUB_V1_03_15.firm" }?.size == 90464)
        #expect(entries.filter { $0.name.hasPrefix("MasterHpdb_") }.count == 186)
    }

    @Test("Two-digit years and 12-hour times read as the server meant them")
    func dates() throws {
        let entries = try FTPListing.parse(list: try #require(transcript.listing("LIST")))
        let archive = try #require(entries.first { $0.name == "archive" })
        #expect(archive.size == nil)
        #expect(archive.listed == DateComponents(year: 2026, month: 3, day: 28, hour: 0, minute: 1))
        let wf1 = try #require(entries.first { $0.name == "BC-WF1_V7_28.bin" })
        #expect(wf1.listed == DateComponents(year: 2015, month: 2, day: 6, hour: 9, minute: 8))
        let zip = try #require(entries.first { $0.name == "ZipTable_V1_00_00.dat" })
        #expect(zip.listed.hour == 22)
    }

    @Test("Noon is 12PM and 1999 is still the past")
    func edges() throws {
        let entries = try FTPListing.parse(list: "01-02-99  12:30PM                  10 old file.txt\r\n")
        #expect(entries == [FTPListEntry(
            name: "old file.txt", isDirectory: false, size: 10,
            listed: DateComponents(year: 1999, month: 1, day: 2, hour: 12, minute: 30))])
    }

    @Test("A LIST line in another format is refused, not skipped")
    func unixListingRefused() {
        let line = "-rw-r--r--   1 ftp ftp  90464 Oct 17  2025 SDS-100-SUB_V1_03_15.firm"
        #expect(throws: FTPError.unparsableListing(line)) { try FTPListing.parse(list: line + "\r\n") }
    }

    /// Hand-made hostile input: Regex `\d` matches any Unicode digit, `Int()` only ASCII ones.
    @Test("Non-ASCII digits are refused as unreadable, not trusted or crashed on")
    func nonASCIIDigits() {
        for line in ["٠١-02-15  09:08AM                  10 x.bin", "01-02-15  09:08AM                  ١٠ x.bin"] {
            #expect(throws: FTPError.unparsableListing(line)) { try FTPListing.parse(list: line) }
        }
        #expect(throws: FTPError.unparsableTime("2025101720015١")) {
            try FTPListing.parse(modificationTime: "2025101720015١")
        }
    }

    @Test("MDTM times are UTC, with or without fractions")
    func modificationTime() throws {
        let expected = Date(timeIntervalSince1970: 1_760_731_310)  // 2025-10-17T20:01:50Z
        #expect(try FTPListing.parse(modificationTime: "20251017200150") == expected)
        #expect(try FTPListing.parse(modificationTime: "20251017200150.250") == expected.addingTimeInterval(0.25))
        #expect(throws: FTPError.unparsableTime("2025-10-17")) { try FTPListing.parse(modificationTime: "2025-10-17") }
    }
}
