import Foundation
import Testing
@testable import SDSCard

/// A SUB container as the real files are laid out: `SDS-100-SUB\0` at offset 0 and at the start of
/// the last 32 bytes; filler between.
func subContainerBytes(size: Int = 4096) -> Data {
    var data = Data(repeating: 0xFF, count: size)
    let mark = Data("SDS-100-SUB".utf8) + Data([0])
    data.replaceSubrange(0..<mark.count, with: mark)
    data.replaceSubrange((size - 32)..<(size - 32 + mark.count), with: mark)
    return data
}

/// MAIN and SUB staged together, as Uniden's manual-install readmes do it (both in `firmware/`).
/// The test scanner: MAIN 1.10.00, SUB 1.02.01; the newest US pair is MAIN 1.26.01 + SUB 1.03.15.
@Suite("Firmware staging: MAIN and SUB together")
struct FirmwareSubStagingTests {
    let files = FileManager.default
    let main = FirmwareImage(fileName: "SDS-100_V1_26_01.bin")!
    let sub = FirmwareImage(fileName: "SDS-100-SUB_V1_03_15.firm")!
    static let tables = ["CityTable_V1_00_00.dat", "ZipTable_V1_00_00.dat"]

    struct Scratch {
        var target: FirmwareTarget
        var root: URL
        var items: [StagingItem]
        var pins: [String: PinnedImage]
    }

    /// A card firmware folder holding the City and Zip tables (plus `cardFiles`), and downloads of `images`.
    func scratch(_ images: [FirmwareImage], cardFiles: [String] = [], main installedMain: String = "1.10.00",
                 sub installedSub: String? = "1.02.01") throws -> Scratch {
        let root = files.temporaryDirectory.appendingPathComponent("MacSDS-fwsub-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("card/BCDx36HP/firmware")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in Self.tables + cardFiles {
            try Data([1]).write(to: folder.appendingPathComponent(name))
        }
        var items: [StagingItem] = []
        var pins: [String: PinnedImage] = [:]
        for image in images {
            let download = root.appendingPathComponent(image.fileName)
            try (image.kind == .sub ? subContainerBytes() : Data(repeating: 0xA5, count: 4096)).write(to: download)
            items.append(StagingItem(download, as: image, expectedSize: 4096))
            pins.merge(pinned(download)) { $1 }
        }
        let target = FirmwareTarget(model: "SDS100", installedMain: FirmwareVersion(installedMain)!,
                                    installedSub: installedSub.flatMap(FirmwareVersion.init),
                                    confirmedFamily: FirmwareFamily.named("SDS-100")!, firmwareFolder: folder)
        return Scratch(target: target, root: root, items: items, pins: pins)
    }

    func listing(_ target: FirmwareTarget) throws -> [String] {
        try CardListing.names(in: target.firmwareFolder)
    }

    @Test("MAIN 1.26.01 and SUB 1.03.15 go into firmware/ together, and nothing else")
    func both() throws {
        let s = try scratch([main, sub])
        defer { try? files.removeItem(at: s.root) }
        let plan = try FirmwareStager.check(s.items, to: s.target, pins: s.pins)
        #expect(plan.changes == ["add     firmware/SDS-100_V1_26_01.bin (4096 bytes)",
                                 "add     firmware/SDS-100-SUB_V1_03_15.firm (4096 bytes)"])
        #expect(try listing(s.target) == Self.tables)
        let staged = try FirmwareStager.stage(s.items, to: s.target, pins: s.pins)
        #expect(staged.map(\.lastPathComponent) == [main.fileName, sub.fileName])
        #expect(try listing(s.target) == (Self.tables + [main.fileName, sub.fileName]).sorted())
        for item in s.items {
            #expect(try Data(contentsOf: s.target.firmwareFolder.appendingPathComponent(item.image.fileName))
                == Data(contentsOf: item.download))
        }
        // Staging the same pair again replaces both.
        let again = try FirmwareStager.check(s.items, to: s.target, pins: s.pins)
        #expect(again.changes.allSatisfy { $0.hasPrefix("replace") })
    }

    @Test("Either one alone is refused on the test scanner: each needs the other (no override)")
    func eachNeedsTheOther() throws {
        let s = try scratch([main, sub])
        defer { try? files.removeItem(at: s.root) }
        #expect(throws: FirmwareError.subTooOld(main: "1.26.01", needs: "1.03.15", installed: "1.02.01")) {
            try FirmwareStager.stage([s.items[0]], to: s.target, pins: s.pins, trustUnpinned: true, allowDowngrade: true)
        }
        #expect(throws: FirmwareError.mainTooOld(sub: "1.03.15", needs: "1.23.20", installed: "1.10.00")) {
            try FirmwareStager.stage([s.items[1]], to: s.target, pins: s.pins, trustUnpinned: true, allowDowngrade: true)
        }
        #expect(try listing(s.target) == Self.tables)
    }

    @Test("A downgrade pair must match too: MAIN 1.23.15 with SUB 1.03.15 is refused")
    func downgradePair() throws {
        let older = FirmwareImage(fileName: "SDS-100_V1_23_15.bin")!
        let s = try scratch([older, sub], main: "1.26.01", sub: "1.02.01")
        defer { try? files.removeItem(at: s.root) }
        #expect(throws: FirmwareError.mainTooOld(sub: "1.03.15", needs: "1.23.20", installed: "1.23.15")) {
            try FirmwareStager.check(s.items, to: s.target, pins: s.pins, allowDowngrade: true)
        }
    }

    @Test("Never two of a kind, and never nothing")
    func twoOfAKind() throws {
        let otherMain = FirmwareImage(fileName: "SDS-100_V1_24_00.bin")!
        let s = try scratch([main, otherMain])
        defer { try? files.removeItem(at: s.root) }
        #expect(throws: FirmwareError.twoOfAKind([main.fileName, otherMain.fileName])) {
            try FirmwareStager.check(s.items, to: s.target, pins: s.pins)
        }
        #expect(throws: FirmwareError.nothingToStage) {
            try FirmwareStager.check([], to: s.target, pins: s.pins)
        }
    }

    @Test("A SUB not newer than installed needs an explicit downgrade; an unreadable SUB version is refused")
    func subVersion() throws {
        var s = try scratch([sub], main: "1.26.01", sub: "1.03.15")
        defer { try? files.removeItem(at: s.root) }
        #expect(throws: FirmwareError.notNewer(installed: "SUB 1.03.15", offered: "SUB 1.03.15")) {
            try FirmwareStager.check(s.items, to: s.target, pins: s.pins)
        }
        _ = try FirmwareStager.check(s.items, to: s.target, pins: s.pins, allowDowngrade: true)
        s.target.installedSub = nil
        #expect(throws: FirmwareError.subVersionUnknown) {
            try FirmwareStager.check(s.items, to: s.target, pins: s.pins, allowDowngrade: true)
        }
    }

    @Test("A file named as a SUB that is not a SUB container is refused before the card is touched")
    func notAContainer() throws {
        let s = try scratch([main, sub])
        defer { try? files.removeItem(at: s.root) }
        try Data(repeating: 0xA5, count: 4096).write(to: s.items[1].download)
        let pins = s.pins.merging(pinned(s.items[1].download)) { $1 }
        #expect(throws: FirmwareError.notASubImage(sub.fileName)) {
            try FirmwareStager.stage(s.items, to: s.target, pins: pins)
        }
        #expect(try listing(s.target) == Self.tables)
    }

    @Test("Another image waiting, of either kind, is refused", arguments: [
        "SDS-100-SUB_V1_03_06.firm", "SDS-100_V1_24_00.bin", "SDS-100-SUB_V1_03_06.firm.partial",
    ])
    func otherWaiting(file: String) throws {
        let s = try scratch([main, sub], cardFiles: [file])
        defer { try? files.removeItem(at: s.root) }
        #expect(throws: FirmwareError.otherImagePresent(file)) {
            try FirmwareStager.check(s.items, to: s.target, pins: s.pins)
        }
    }

    @Test("A failure after the first image is in place takes it back: never one of a pair alone")
    func takeBack() throws {
        let s = try scratch([main, sub])
        defer { try? files.removeItem(at: s.root) }
        #expect(throws: FirmwareStager.SimulatedFailure.self) {
            try FirmwareStager.stage(s.items, to: s.target, pins: s.pins, trustUnpinned: false, allowDowngrade: false,
                                     failAfterPlacing: 1)
        }
        #expect(try listing(s.target) == Self.tables)
        // And a clean run afterwards stages both.
        try FirmwareStager.stage(s.items, to: s.target, pins: s.pins)
        #expect(try listing(s.target) == (Self.tables + [main.fileName, sub.fileName]).sorted())
    }

    @Test("The SUB's bytes must match its pin, as a MAIN's do")
    func subPin() throws {
        let s = try scratch([main, sub])
        defer { try? files.removeItem(at: s.root) }
        var pins = s.pins
        pins[sub.fileName] = PinnedImage(size: 4096, sha256: String(repeating: "0", count: 64))
        #expect(throws: FirmwareError.self) {
            try FirmwareStager.stage(s.items, to: s.target, pins: pins, trustUnpinned: true)
        }
        #expect(try listing(s.target) == Self.tables)
    }
}

@Suite("Firmware staging on FAT32: MAIN and SUB", .serialized, .enabled(if: FATImage.available))
struct FirmwareSubStagingFATTests {
    @Test("Both images land with no AppleDouble file and no partial")
    func clean() throws {
        let files = FileManager.default
        let fat = try FATImage()
        let folder = fat.mount.appendingPathComponent("BCDx36HP/firmware")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let downloads = files.temporaryDirectory.appendingPathComponent("MacSDS-dl-\(UUID().uuidString)")
        defer { try? files.removeItem(at: downloads) }
        try files.createDirectory(at: downloads, withIntermediateDirectories: true)
        let main = FirmwareImage(fileName: "SDS-100_V1_26_01.bin")!
        let sub = FirmwareImage(fileName: "SDS-100-SUB_V1_03_15.firm")!
        var items: [StagingItem] = []
        var pins: [String: PinnedImage] = [:]
        for (image, bytes) in [(main, Data(repeating: 0xA5, count: 4096)), (sub, subContainerBytes())] {
            let url = downloads.appendingPathComponent(image.fileName)
            try bytes.write(to: url)
            items.append(StagingItem(url, as: image, expectedSize: 4096))
            pins.merge(pinned(url)) { $1 }
        }
        let target = FirmwareTarget(model: "SDS100", installedMain: FirmwareVersion("1.10.00")!,
                                    installedSub: FirmwareVersion("1.02.01"),
                                    confirmedFamily: FirmwareFamily.named("SDS-100")!, firmwareFolder: folder)
        try FirmwareStager.stage(items, to: target, pins: pins)
        #expect(try CardListing.names(in: folder) == [sub.fileName, main.fileName].sorted())
        withExtendedLifetime(fat) {}
    }
}
