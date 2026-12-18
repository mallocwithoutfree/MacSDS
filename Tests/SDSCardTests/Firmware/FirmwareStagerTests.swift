import Foundation
import Testing
@testable import SDSCard

/// The card side is a temporary `firmware/` folder holding what the test cards hold there (the City and
/// Zip tables). Image contents are filler: MAIN images are encrypted, so only size and name matter.
@Suite("Firmware staging")
struct FirmwareStagerTests {
    let files = FileManager.default
    let us100 = FirmwareFamily.named("SDS-100")!
    let newMain = FirmwareImage(fileName: "SDS-100_V1_26_01.bin")!

    /// A card firmware folder and a downloaded image beside it.
    func scratch(image: FirmwareImage? = nil, bytes: Int = 4096, cardFiles: [String] = []) throws -> (target: FirmwareTarget, download: URL, root: URL) {
        let root = files.temporaryDirectory.appendingPathComponent("MacSDS-fw-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("card/BCDx36HP/firmware")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["CityTable_V1_00_00.dat", "ZipTable_V1_00_00.dat"] + cardFiles {
            let url = folder.appendingPathComponent(name)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: url)
        }
        let download = root.appendingPathComponent((image ?? newMain).fileName)
        try Data(repeating: 0xA5, count: bytes).write(to: download)
        let target = FirmwareTarget(
            model: "SDS100", installedMain: FirmwareVersion("1.10.00")!, installedSub: FirmwareVersion("1.03.15")!,
            confirmedFamily: us100, firmwareFolder: folder)
        return (target, download, root)
    }

    func cardFiles(_ target: FirmwareTarget) throws -> [String] {
        try CardListing.names(in: target.firmwareFolder)
    }

    @Test("A newer MAIN image for the confirmed family is copied into firmware/, nothing else")
    func stagesNewerMain() throws {
        let (target, download, root) = try scratch()
        defer { try? files.removeItem(at: root) }
        let staged = try FirmwareStager.stage(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        #expect(staged == target.firmwareFolder.appendingPathComponent("SDS-100_V1_26_01.bin"))
        #expect(try Data(contentsOf: staged) == Data(contentsOf: download))
        #expect(try cardFiles(target) == ["CityTable_V1_00_00.dat", "SDS-100_V1_26_01.bin", "ZipTable_V1_00_00.dat"])
    }

    @Test("check says what staging would change, and writes nothing")
    func checkPlans() throws {
        let (target, download, root) = try scratch(cardFiles: ["._SDS-100_V1_26_01.bin"])
        defer { try? files.removeItem(at: root) }
        let before = try cardFiles(target)
        let plan = try FirmwareStager.check(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        #expect(plan.changes == ["add     firmware/SDS-100_V1_26_01.bin (4096 bytes)", "remove  firmware/._SDS-100_V1_26_01.bin"])
        #expect(try cardFiles(target) == before)
        try FirmwareStager.stage(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        let again = try FirmwareStager.check(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        #expect(again.changes == ["replace firmware/SDS-100_V1_26_01.bin (4096 bytes)"])
    }

    @Test("check refuses what stage refuses, without reading the card first")
    func checkRefuses() throws {
        let (target, download, root) = try scratch(bytes: 10)
        defer { try? files.removeItem(at: root) }
        #expect(throws: FirmwareError.sizeMismatch(expected: 4096, actual: 10)) {
            try FirmwareStager.check(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        }
        var unconfirmed = target
        unconfirmed.confirmedFamily = nil
        #expect(throws: FirmwareError.familyNotConfirmed(model: "SDS100")) {
            try FirmwareStager.check(download, as: newMain, expectedSize: 10, to: unconfirmed, pins: pinned(download))
        }
    }

    @Test("Staging the same image again replaces it")
    func restage() throws {
        let (target, download, root) = try scratch()
        defer { try? files.removeItem(at: root) }
        try FirmwareStager.stage(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        try FirmwareStager.stage(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        #expect(try cardFiles(target).filter { $0.hasSuffix(".bin") } == ["SDS-100_V1_26_01.bin"])
    }

    @Test("The file's own name must be the image's: the label cannot vouch for other bytes")
    func labelMustMatchFile() throws {
        let (target, _, root) = try scratch()
        defer { try? files.removeItem(at: root) }
        let european = root.appendingPathComponent("SDS100E_V1_27_00.bin")
        try Data(repeating: 0xEE, count: 4096).write(to: european)
        #expect(throws: FirmwareError.fileNameMismatch(file: "SDS100E_V1_27_00.bin", image: "SDS-100_V1_26_01.bin")) {
            try FirmwareStager.stage(european, as: newMain, expectedSize: 4096, to: target, pins: pinned(european))
        }
        #expect(try cardFiles(target) == ["CityTable_V1_00_00.dat", "ZipTable_V1_00_00.dat"])
    }

    @Test("Without a confirmed family nothing is staged")
    func unconfirmed() throws {
        var (target, download, root) = try scratch()
        defer { try? files.removeItem(at: root) }
        target.confirmedFamily = nil
        #expect(throws: FirmwareError.familyNotConfirmed(model: "SDS100")) {
            try FirmwareStager.stage(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        }
        #expect(try cardFiles(target) == ["CityTable_V1_00_00.dat", "ZipTable_V1_00_00.dat"])
    }

    @Test("An image of another family than the confirmed one is refused")
    func otherFamily() throws {
        let european = FirmwareImage(fileName: "SDS100E_V1_27_00.bin")!
        let (target, download, root) = try scratch(image: european)
        defer { try? files.removeItem(at: root) }
        #expect(throws: FirmwareError.wrongFamily(image: "SDS100E", confirmed: "SDS-100")) {
            try FirmwareStager.stage(download, as: european, expectedSize: 4096, to: target, pins: pinned(download))
        }
    }

    @Test("A confirmed family that is not for the card's model is refused")
    func familyOfOtherModel() throws {
        let sds200 = FirmwareImage(fileName: "SDS200_V1_26_01.bin")!
        var (target, download, root) = try scratch(image: sds200)
        defer { try? files.removeItem(at: root) }
        target.confirmedFamily = FirmwareFamily.named("SDS200")
        #expect(throws: FirmwareError.familyNotForModel(family: "SDS200", model: "SDS100")) {
            try FirmwareStager.stage(download, as: sds200, expectedSize: 4096, to: target, pins: pinned(download))
        }
    }

    @Test("A SUB image alone is staged when the installed MAIN meets its requirement")
    func subAlone() throws {
        let sub = FirmwareImage(fileName: "SDS-100-SUB_V1_03_15.firm")!
        let (scratchTarget, download, root) = try scratch(image: sub)
        defer { try? files.removeItem(at: root) }
        try subContainer("SDS-100", size: 4096).write(to: download)
        var target = scratchTarget
        target.installedMain = FirmwareVersion("1.26.01")!
        target.installedSub = FirmwareVersion("1.02.01")
        try FirmwareStager.stage(download, as: sub, expectedSize: 4096, to: target, pins: pinned(download))
        #expect(try cardFiles(target) == ["CityTable_V1_00_00.dat", "SDS-100-SUB_V1_03_15.firm", "ZipTable_V1_00_00.dat"])
    }

    @Test("A MAIN that needs a newer SUB than installed is refused, with no override (SUB 1.02.01, as on the test scanners)")
    func subTooOld() throws {
        let (scratchTarget, download, root) = try scratch()
        defer { try? files.removeItem(at: root) }
        var target = scratchTarget
        target.installedSub = FirmwareVersion("1.02.01")
        #expect(throws: FirmwareError.subTooOld(main: "1.26.01", needs: "1.03.15", installed: "1.02.01")) {
            try FirmwareStager.check(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download),
                                     trustUnpinned: true, allowDowngrade: true)
        }
        target.installedSub = nil
        #expect(throws: FirmwareError.unreadableInstalledSub(main: "1.26.01", needs: "1.03.15")) {
            try FirmwareStager.stage(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        }
        #expect(try cardFiles(target) == ["CityTable_V1_00_00.dat", "ZipTable_V1_00_00.dat"])
    }

    @Test("SUB requirement: from MAIN 1.23.20, SUB 1.03.15; none before", arguments: [
        ("1.23.15", nil), ("1.23.19", nil), ("1.23.20", "1.03.15"), ("1.26.01", "1.03.15"), ("1.27.00", "1.03.15"),
    ] as [(String, String?)])
    func subRequirement(main: String, sub: String?) throws {
        #expect(SubRequirement.minimumSub(forMain: FirmwareVersion(main)!)?.description == sub)
        // An older MAIN with no requirement stages whatever the SUB, even an unreadable one.
        if sub == nil {
            try SubRequirement.check(main: FirmwareVersion(main)!, installedSub: nil)
        } else {
            try SubRequirement.check(main: FirmwareVersion(main)!, installedSub: FirmwareVersion("1.03.15"))
            try SubRequirement.check(main: FirmwareVersion(main)!, installedSub: FirmwareVersion("1.04.00"))
        }
    }

    @Test("An image not newer than the installed one needs an explicit downgrade", arguments: ["1.10.00", "1.09.02"])
    func notNewer(version: String) throws {
        let name = "SDS-100_V\(version.replacingOccurrences(of: ".", with: "_")).bin"
        let older = FirmwareImage(fileName: name)!
        let (target, download, root) = try scratch(image: older)
        defer { try? files.removeItem(at: root) }
        #expect(throws: FirmwareError.notNewer(installed: "1.10.00", offered: version)) {
            try FirmwareStager.stage(download, as: older, expectedSize: 4096, to: target, pins: pinned(download))
        }
        try FirmwareStager.stage(download, as: older, expectedSize: 4096, to: target, pins: pinned(download), allowDowngrade: true)
        #expect(try cardFiles(target).contains(name))
    }

    @Test("A download whose size differs from the server's is refused before the card is touched")
    func sizeMismatch() throws {
        let (target, download, root) = try scratch(bytes: 4095)
        defer { try? files.removeItem(at: root) }
        #expect(throws: FirmwareError.sizeMismatch(expected: 4096, actual: 4095)) {
            try FirmwareStager.stage(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        }
        #expect(try cardFiles(target) == ["CityTable_V1_00_00.dat", "ZipTable_V1_00_00.dat"])
    }

    @Test("A card holding another family's image contradicts the confirmation", arguments: [
        "SDS100E_V1_27_00.bin", "sub/USDS100-SUB_V1_03_06.firm",
    ])
    func cardContradicts(file: String) throws {
        let (target, download, root) = try scratch(cardFiles: [file])
        defer { try? files.removeItem(at: root) }
        #expect(throws: FirmwareError.cardConflict(file: file, confirmed: "SDS-100")) {
            try FirmwareStager.stage(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        }
    }

    @Test("Never two MAIN images at once: another waiting .bin is refused", arguments: [
        "SDS-100_V1_24_00.bin", "SomethingElse.bin",
    ])
    func anotherImageWaiting(file: String) throws {
        let (target, download, root) = try scratch(cardFiles: [file])
        defer { try? files.removeItem(at: root) }
        #expect(throws: FirmwareError.otherImagePresent(file)) {
            try FirmwareStager.stage(download, as: newMain, expectedSize: 4096, to: target, pins: pinned(download))
        }
    }

    /// Layout from the real `SDS-100-SUB_V1_03_15.firm` (90,464 bytes): the family name and a NUL
    /// at offset 0 and again at the start of the last 32 bytes. The bytes between are filler here.
    func subContainer(_ family: String, size: Int = 90464) -> Data {
        var data = Data(repeating: 0xFF, count: size)
        let mark = Data((family + "-SUB").utf8) + Data([0])
        data.replaceSubrange(0..<mark.count, with: mark)
        data.replaceSubrange((size - 32)..<(size - 32 + mark.count), with: mark)
        return data
    }

    @Test("A SUB container starts and ends with SDS-100-SUB, whichever family's name it is served under")
    func subContainerCheck() throws {
        let root = files.temporaryDirectory.appendingPathComponent("MacSDS-sub-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        // Every family's SUB file on the server is the same bytes, marked SDS-100-SUB (2026-12-16).
        let sds200 = root.appendingPathComponent("SDS200-SUB_V1_03_15.firm")
        try subContainer("SDS-100").write(to: sds200)
        try FirmwareStager.checkSubContainer(sds200)
        let unknownMark = root.appendingPathComponent("SDS100E-SUB_V1_03_15.firm")
        try subContainer("SDS100E").write(to: unknownMark)
        #expect(throws: FirmwareError.notASubImage("SDS100E-SUB_V1_03_15.firm")) {
            try FirmwareStager.checkSubContainer(unknownMark)
        }
        let truncated = root.appendingPathComponent("truncated.firm")
        try subContainer("SDS-100").prefix(40000).write(to: truncated)
        #expect(throws: FirmwareError.notASubImage("truncated.firm")) {
            try FirmwareStager.checkSubContainer(truncated)
        }
    }

    @Test("A pinned name with other bytes is refused, even when unpinned images are trusted")
    func pinMismatch() throws {
        let (target, download, root) = try scratch(bytes: 2_162_688)
        defer { try? files.removeItem(at: root) }
        let actual = try CardBackup.sha256(of: download)
        #expect(throws: FirmwareError.pinMismatch(name: newMain.fileName, expected: PinnedFirmware.images[newMain.fileName]!.sha256, actual: actual)) {
            try FirmwareStager.check(download, as: newMain, expectedSize: 2_162_688, to: target, trustUnpinned: true)
        }
        #expect(try cardFiles(target) == ["CityTable_V1_00_00.dat", "ZipTable_V1_00_00.dat"])
    }

    @Test("A renamed image of another family cannot pass as a pinned one (review finding 1)")
    func renamedOtherFamily() throws {
        // A Europe image renamed to the US name: name, family and size all match; only the hash cannot.
        let (target, download, root) = try scratch(bytes: 2_162_688)
        defer { try? files.removeItem(at: root) }
        #expect(throws: FirmwareError.self) {
            try FirmwareStager.stage(download, as: newMain, expectedSize: 2_162_688, to: target)
        }
        #expect(try cardFiles(target) == ["CityTable_V1_00_00.dat", "ZipTable_V1_00_00.dat"])
    }

    @Test("An unpinned image is refused unless explicitly trusted")
    func unpinned() throws {
        let (target, download, root) = try scratch()
        defer { try? files.removeItem(at: root) }
        let actual = try CardBackup.sha256(of: download)
        #expect(throws: FirmwareError.notPinned(name: newMain.fileName, sha256: actual)) {
            try FirmwareStager.check(download, as: newMain, expectedSize: 4096, to: target, pins: [:])
        }
        let plan = try FirmwareStager.check(download, as: newMain, expectedSize: 4096, to: target, pins: [:], trustUnpinned: true)
        #expect(plan.changes.count == 1)
    }

    @Test("The pins agree with what was recorded from the server")
    func pinsMatchServer() throws {
        #expect(PinnedFirmware.images["SDS-100_V1_26_01.bin"] == PinnedImage(
            size: 2_162_688, sha256: "cfb07e720b37f88e58a738d3bd81d25b5d1f4484711167e653be301fbdac7d9a"))
        #expect(PinnedFirmware.images["SDS-100-SUB_V1_03_15.firm"]?.sha256 == "c8fbee4370589ee801ee8bdf97f4476f7cf5d6362add850a13810b0750520909")
        #expect(PinnedFirmware.images["SDS200-SUB_V1_03_15.firm"] == PinnedFirmware.images["SDS-100-SUB_V1_03_15.firm"])
        for (name, pin) in PinnedFirmware.images {
            #expect(FirmwareImage(fileName: name) != nil, "\(name)")
            #expect(pin.sha256.count == 64 && pin.sha256.allSatisfy(\.isHexDigit), "\(name)")
        }
    }
}

/// Pins for a test's own filler image, so the other checks are what a test exercises.
func pinned(_ download: URL) -> [String: PinnedImage] {
    let size = (try? FileManager.default.attributesOfItem(atPath: download.path)[.size] as? Int64) ?? -1
    return [download.lastPathComponent: PinnedImage(size: size, sha256: (try? CardBackup.sha256(of: download)) ?? "")]
}

/// On the test card copies (home Mac only; skipped elsewhere).
@Suite("Firmware target from a real card", .enabled(if: LocalCards.available))
struct FirmwareTargetCardTests {
    @Test("Model and installed version come from scanner.inf; the family only from a confirmation")
    func fromCard() throws {
        let card = try ScannerCard(at: try #require(LocalCards.card("sds100")))
        let store = try FamilyConfirmations(
            file: FileManager.default.temporaryDirectory.appendingPathComponent("MacSDS-\(UUID().uuidString).json"))
        let target = try FirmwareTarget(card: card, confirmations: store)
        #expect(target.model == "SDS100")
        #expect(target.installedMain.description == "1.10.00")
        #expect(target.installedSub?.description == "1.02.01")
        #expect(target.confirmedFamily == nil)
        #expect(target.firmwareFolder.path.hasSuffix("BCDx36HP/firmware"))
    }
}

/// Staging onto a real FAT32 volume, as a scanner card is.
@Suite("Firmware staging on FAT32", .serialized, .enabled(if: FATImage.available))
struct FirmwareStagerFATTests {
    let files = FileManager.default
    let image = FirmwareImage(fileName: "SDS-100_V1_26_01.bin")!

    func setUp(_ fat: FATImage) throws -> (target: FirmwareTarget, download: URL) {
        let folder = fat.mount.appendingPathComponent("BCDx36HP/firmware")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let download = files.temporaryDirectory.appendingPathComponent("MacSDS-dl-\(UUID().uuidString)")
            .appendingPathComponent(image.fileName)
        try files.createDirectory(at: download.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xA5, count: 4096).write(to: download)
        let target = FirmwareTarget(model: "SDS100", installedMain: FirmwareVersion("1.10.00")!,
                                    installedSub: FirmwareVersion("1.03.15")!,
                                    confirmedFamily: FirmwareFamily.named("SDS-100")!, firmwareFolder: folder)
        return (target, download)
    }

    /// With readdir: FileManager hides AppleDouble `._` files on FAT, and the bootloader does not.
    func listing(_ folder: URL) throws -> [String] {
        try CardListing.names(in: folder)
    }

    @Test("Staging leaves exactly the image: no AppleDouble file, no partial")
    func clean() throws {
        let fat = try FATImage()
        let (target, download) = try setUp(fat)
        try FirmwareStager.stage(download, as: image, expectedSize: 4096, to: target, pins: pinned(download))
        #expect(try listing(target.firmwareFolder) == [image.fileName])
    }

    @Test("A staged image that macOS tagged since (its `._` file) is restaged cleanly")
    func taggedThenRestaged() throws {
        let fat = try FATImage()
        let (target, download) = try setUp(fat)
        try FirmwareStager.stage(download, as: image, expectedSize: 4096, to: target, pins: pinned(download))
        let staged = target.firmwareFolder.appendingPathComponent(image.fileName)
        try Data("tag".utf8).withUnsafeBytes { bytes in
            guard setxattr(staged.path, "com.apple.quarantine", bytes.baseAddress, bytes.count, 0, 0) == 0 else {
                throw FATImageError("setxattr: \(errno)")
            }
        }
        #expect(try listing(target.firmwareFolder).contains("._" + image.fileName))
        try FirmwareStager.stage(download, as: image, expectedSize: 4096, to: target, pins: pinned(download))
        #expect(try listing(target.firmwareFolder) == [image.fileName])
    }
}
