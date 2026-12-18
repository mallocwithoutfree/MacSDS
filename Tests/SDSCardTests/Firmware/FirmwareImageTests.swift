import Testing
@testable import SDSCard

@Suite("Firmware families, versions and image names")
struct FirmwareImageTests {
    /// Every name on Uniden's server, from the recorded NLST.
    let serverNames = FTPListing.parse(nameList: FTPTranscript.homepatrol.listing("NLST")!)

    @Test("US family first, then the others, per model")
    func candidates() {
        #expect(FirmwareFamily.candidates(forModel: "SDS100").map(\.name) == ["SDS-100", "SDS100E", "USDS100"])
        #expect(FirmwareFamily.candidates(forModel: "SDS200").map(\.name) == ["SDS200", "SDS200E"])
        #expect(FirmwareFamily.candidates(forModel: "BCD436HP").isEmpty)
        #expect(FirmwareFamily.named("SDS100E")?.region == .europe)
    }

    @Test("Versions read from scanner.inf and from file names, compared by number")
    func versions() throws {
        let installed = try #require(FirmwareVersion("1.10.00"))
        let offered = try #require(FirmwareVersion("1.26.01"))
        #expect(installed < offered)
        #expect(try #require(FirmwareVersion("1.9.99")) < installed)
        #expect(FirmwareVersion("1.10") == nil)
        #expect(FirmwareVersion("1.10.x") == nil)
        #expect(offered.description == "1.26.01")
    }

    @Test("MAIN and SUB image names parse into family, kind and version")
    func names() throws {
        let main = try #require(FirmwareImage(fileName: "SDS-100_V1_26_01.bin"))
        #expect(main.family.name == "SDS-100")
        #expect(main.kind == .main)
        #expect(main.version.description == "1.26.01")
        let sub = try #require(FirmwareImage(fileName: "SDS-100-SUB_V1_03_15.firm"))
        #expect(sub.family.name == "SDS-100")
        #expect(sub.kind == .sub)
        // Kind and extension must agree; unknown families and other files are not images.
        #expect(FirmwareImage(fileName: "SDS-100-SUB_V1_03_15.bin") == nil)
        #expect(FirmwareImage(fileName: "SDS-100_V1_26_01.firm") == nil)
        #expect(FirmwareImage(fileName: "BCD436HP_V1_28_24.bin") == nil)
        #expect(FirmwareImage(fileName: "CityTable_V1_00_00.dat") == nil)
    }

    @Test("Every SDS image on the server parses; the newest per family match the server survey")
    func serverListing() {
        let images = serverNames.compactMap(FirmwareImage.init(fileName:))
        let sdsNames = serverNames.filter { name in
            FirmwareFamily.all.contains { name.hasPrefix($0.name + "_") || name.hasPrefix($0.name + "-SUB_") }
        }
        #expect(images.map(\.fileName) == sdsNames)
        let newest = { (family: String, kind: FirmwareImage.Kind) in
            FirmwareImage.newest(kind, for: FirmwareFamily.named(family)!, among: serverNames)?.fileName
        }
        #expect(newest("SDS-100", .main) == "SDS-100_V1_26_01.bin")
        #expect(newest("SDS-100", .sub) == "SDS-100-SUB_V1_03_15.firm")
        #expect(newest("SDS200", .main) == "SDS200_V1_26_01.bin")
        #expect(newest("SDS100E", .main) == "SDS100E_V1_27_00.bin")
        #expect(newest("SDS200E", .sub) == "SDS200E-SUB_V1_03_15.firm")
        #expect(newest("USDS100", .main) == "USDS100_V1_23_15.bin")
        #expect(newest("USDS100", .sub) == "USDS100-SUB_V1_03_06.firm")
    }
}
