import CryptoKit
import Foundation

/// The scanner a firmware image would be staged for.
public struct FirmwareTarget: Sendable {
    public var model: String
    /// The installed MAIN version (`scanner.inf` F_Ver).
    public var installedMain: FirmwareVersion
    /// The installed SUB version (`scanner.inf` SCPU_Ver); nil if it is not in the form 1.02.01.
    public var installedSub: FirmwareVersion?
    /// The family the user confirmed for this scanner; nil if not yet confirmed.
    public var confirmedFamily: FirmwareFamily?
    /// The card's `BCDx36HP/firmware` folder.
    public var firmwareFolder: URL

    public init(model: String, installedMain: FirmwareVersion, installedSub: FirmwareVersion?,
                confirmedFamily: FirmwareFamily?, firmwareFolder: URL) {
        self.model = model
        self.installedMain = installedMain
        self.installedSub = installedSub
        self.confirmedFamily = confirmedFamily
        self.firmwareFolder = firmwareFolder
    }

    /// The scanner whose card this is, with the family the user confirmed for it.
    public init(card: ScannerCard, confirmations: FamilyConfirmations) throws {
        try card.requireRealInfo()
        guard let installed = FirmwareVersion(card.info.firmwareVersion) else {
            throw FirmwareError.unreadableInstalledVersion(card.info.firmwareVersion)
        }
        self.init(
            model: card.info.model, installedMain: installed, installedSub: FirmwareVersion(card.info.subCPUVersion),
            confirmedFamily: try confirmations.family(model: card.info.model, esn: card.info.esn),
            firmwareFolder: card.folder.appendingPathComponent("firmware", isDirectory: true))
    }
}

/// One image to stage: the downloaded file, the image it is, and its size as the server or pin gives it.
public struct StagingItem: Sendable, Equatable {
    public var download: URL
    public var image: FirmwareImage
    public var expectedSize: Int64

    public init(_ download: URL, as image: FirmwareImage, expectedSize: Int64) {
        self.download = download
        self.image = image
        self.expectedSize = expectedSize
    }
}

/// Puts downloaded firmware where the scanner installs it from: `BCDx36HP/firmware/`, MAIN `.bin`
/// and SUB `.firm` alike, at most one of each (Uniden's manual-install readmes, read 2026-12-16:
/// "Do not upload multiple main firmware", "Do not upload multiple sub firmware"). The bootloader
/// installs them on the next power cycle and deletes them; nothing here writes the scanner's flash.
///
/// Refuses (and leaves the card untouched) unless: the user has confirmed the scanner's family, every
/// image is of that family, each image is newer than the installed one of its kind (or a downgrade is
/// explicitly allowed), the MAIN and SUB the scanner would end up with meet each other's requirements
/// (`SubRequirement`; no override), each download's size matches and its bytes match its pin (or
/// unpinned images are explicitly trusted), a SUB file is a SUB container, nothing on the card
/// contradicts the family, and no other image is already waiting.
///
/// A MAIN and a SUB are written as `.partial` files first, and both renamed into place only when both
/// are written and verified, so a failed write never leaves one of a required pair alone. (A crash
/// between the two renames could; running `stage` again completes it.)
public enum FirmwareStager {
    /// What staging would do to the card, one line per file, relative to `BCDx36HP/`.
    public struct Plan: Sendable, Equatable {
        /// Where each item goes, in the order given.
        public var destinations: [URL]
        public var changes: [String]
        /// The first item's destination.
        public var destination: URL { destinations[0] }
    }

    /// Every refusal `stage` makes for one image, and what it would change; writes nothing.
    public static func check(
        _ download: URL, as image: FirmwareImage, expectedSize: Int64, to target: FirmwareTarget,
        pins: [String: PinnedImage] = PinnedFirmware.images, trustUnpinned: Bool = false, allowDowngrade: Bool = false
    ) throws -> Plan {
        try check([StagingItem(download, as: image, expectedSize: expectedSize)], to: target, pins: pins,
                  trustUnpinned: trustUnpinned, allowDowngrade: allowDowngrade)
    }

    /// Every refusal `stage` makes for a MAIN, a SUB, or one of each, and what it would change; writes nothing.
    public static func check(
        _ items: [StagingItem], to target: FirmwareTarget,
        pins: [String: PinnedImage] = PinnedFirmware.images, trustUnpinned: Bool = false, allowDowngrade: Bool = false
    ) throws -> Plan {
        guard !items.isEmpty else { throw FirmwareError.nothingToStage }
        let main = items.filter { $0.image.kind == .main }
        let sub = items.filter { $0.image.kind == .sub }
        guard main.count <= 1, sub.count <= 1 else {
            throw FirmwareError.twoOfAKind(items.map(\.image.fileName))
        }
        // The checks below are about each image; they only hold for a file if it is that image.
        for item in items where item.download.lastPathComponent != item.image.fileName {
            throw FirmwareError.fileNameMismatch(file: item.download.lastPathComponent, image: item.image.fileName)
        }
        guard let family = target.confirmedFamily else { throw FirmwareError.familyNotConfirmed(model: target.model) }
        guard family.model == target.model else {
            throw FirmwareError.familyNotForModel(family: family.name, model: target.model)
        }
        for item in items where item.image.family != family {
            throw FirmwareError.wrongFamily(image: item.image.family.name, confirmed: family.name)
        }
        if let image = main.first?.image {
            guard image.version > target.installedMain || allowDowngrade else {
                throw FirmwareError.notNewer(installed: target.installedMain.description, offered: image.version.description)
            }
        }
        if let image = sub.first?.image {
            guard let installed = target.installedSub else { throw FirmwareError.subVersionUnknown }
            guard image.version > installed || allowDowngrade else {
                throw FirmwareError.notNewer(installed: "SUB " + installed.description, offered: "SUB " + image.version.description)
            }
        }
        // What the scanner would run after installing: each requirement holds for that pair.
        let resultingMain = main.first?.image.version ?? target.installedMain
        let resultingSub = sub.first?.image.version ?? target.installedSub
        if main.first != nil {
            try SubRequirement.check(main: resultingMain, installedSub: resultingSub)
        }
        if let subVersion = sub.first?.image.version {
            try SubRequirement.check(sub: subVersion, main: resultingMain)
        }

        var sizes: [Int64] = []
        for item in items {
            let size = try FileManager.default.attributesOfItem(atPath: item.download.path)[.size] as? Int64 ?? -1
            guard size == item.expectedSize else {
                throw FirmwareError.sizeMismatch(expected: item.expectedSize, actual: size)
            }
            // Identity: the server is plain FTP with no hashes, so only a pin vouches for the bytes.
            let actual = try CardBackup.sha256(of: item.download)
            if let pin = pins[item.image.fileName] {
                guard pin.size == size, pin.sha256 == actual else {
                    throw FirmwareError.pinMismatch(name: item.image.fileName, expected: pin.sha256, actual: actual)
                }
            } else if !trustUnpinned {
                throw FirmwareError.notPinned(name: item.image.fileName, sha256: actual)
            }
            if item.image.kind == .sub {
                try checkSubContainer(item.download)
            }
            sizes.append(size)
        }

        let images = items.map(\.image)
        let present = try checkCard(target.firmwareFolder, for: images, family: family)
        var changes: [String] = []
        for (item, size) in zip(items, sizes) {
            let verb = present.contains(item.image.fileName) ? "replace" : "add    "
            changes.append("\(verb) firmware/\(item.image.fileName) (\(size) bytes)")
        }
        let leftovers = images.reduce(into: Set<String>()) { $0.formUnion(ownLeftovers($1)) }
        changes += present.intersection(leftovers).sorted().map { "remove  firmware/\($0)" }
        return Plan(destinations: images.map { target.firmwareFolder.appendingPathComponent($0.fileName) }, changes: changes)
    }

    /// Stages one image (see `stage(_:to:...)`).
    @discardableResult
    public static func stage(
        _ download: URL, as image: FirmwareImage, expectedSize: Int64, to target: FirmwareTarget,
        pins: [String: PinnedImage] = PinnedFirmware.images, trustUnpinned: Bool = false, allowDowngrade: Bool = false
    ) throws -> URL {
        try stage([StagingItem(download, as: image, expectedSize: expectedSize)], to: target, pins: pins,
                  trustUnpinned: trustUnpinned, allowDowngrade: allowDowngrade)[0]
    }

    /// Stages a MAIN, a SUB, or one of each; returns where each went.
    @discardableResult
    public static func stage(
        _ items: [StagingItem], to target: FirmwareTarget,
        pins: [String: PinnedImage] = PinnedFirmware.images, trustUnpinned: Bool = false, allowDowngrade: Bool = false
    ) throws -> [URL] {
        try stage(items, to: target, pins: pins, trustUnpinned: trustUnpinned, allowDowngrade: allowDowngrade,
                  failAfterPlacing: nil)
    }

    /// Test hook: thrown after `failAfterPlacing` images are in place, to prove the take-back.
    struct SimulatedFailure: Error {}

    static func stage(
        _ items: [StagingItem], to target: FirmwareTarget, pins: [String: PinnedImage], trustUnpinned: Bool,
        allowDowngrade: Bool, failAfterPlacing: Int?
    ) throws -> [URL] {
        let plan = try check(items, to: target, pins: pins, trustUnpinned: trustUnpinned, allowDowngrade: allowDowngrade)
        var contents: [Data] = []
        for item in items {
            let bytes = try Data(contentsOf: item.download)
            guard Int64(bytes.count) == item.expectedSize else {
                throw FirmwareError.sizeMismatch(expected: item.expectedSize, actual: Int64(bytes.count))
            }
            // The bytes written are the bytes read here: check them against the pin again.
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            if let pin = pins[item.image.fileName], pin.sha256 != digest {
                throw FirmwareError.pinMismatch(name: item.image.fileName, expected: pin.sha256, actual: digest)
            }
            contents.append(bytes)
        }
        // Leftovers of an earlier staging of these images (`._` files, partial copies) go first.
        for image in items.map(\.image) {
            for name in ownLeftovers(image) {
                let url = target.firmwareFolder.appendingPathComponent(name)
                if unlink(url.path) != 0 && errno != ENOENT {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }

        // Raw bytes, not copyItem (which copies extended attributes). On FAT, extended attributes live
        // in AppleDouble `._<name>` files, which the bootloader could take for a second image; macOS
        // may also tag new files itself (com.apple.provenance, quarantine), so they are stripped after.
        let files = FileManager.default
        let partials = items.map { target.firmwareFolder.appendingPathComponent($0.image.fileName + ".partial") }
        var placed: [URL] = []
        do {
            for (index, item) in items.enumerated() {
                try CardIO.writeDurably(contents[index], to: partials[index])
                guard try CardBackup.sha256(of: partials[index]) == CardBackup.sha256(of: item.download) else {
                    throw FirmwareError.copyCorrupted(item.image.fileName)
                }
            }
            for (partial, destination) in zip(partials, plan.destinations) {
                if files.fileExists(atPath: destination.path) {
                    try files.removeItem(at: destination)
                }
                try files.moveItem(at: partial, to: destination)
                placed.append(destination)
                try CardIO.stripExtendedAttributes(destination)
                if placed.count == failAfterPlacing { throw SimulatedFailure() }
            }
            try CardIO.syncFolder(target.firmwareFolder)
        } catch {
            // Never leave one image of a pair: take back whatever this call put in place.
            for url in partials + placed {
                try? files.removeItem(at: url)
                unlink(url.deletingLastPathComponent().appendingPathComponent("._" + url.lastPathComponent).path)
            }
            try? CardIO.syncFolder(target.firmwareFolder)
            throw error
        }
        // What the bootloader will see: exactly our images, nothing else that looks like one.
        let images = try CardListing.subpaths(of: target.firmwareFolder).filter(looksLikeImage)
        guard images == items.map(\.image.fileName).sorted() else { throw FirmwareError.cardNotClean(images) }
        return plan.destinations
    }

    /// A name the bootloader might take for an image, or a part of one: `.bin` or `.firm` anywhere in it.
    static func looksLikeImage(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.contains(".bin") || lower.contains(".firm")
    }

    /// A SUB image is a plain container that names its family (`SDS-100-SUB` and a NUL) at offset 0
    /// and at the start of its last 32 bytes. Checked after download; MAIN images are encrypted and
    /// cannot be checked this way.
    /// The SUB container's format: `SDS-100-SUB\0` at offset 0 and at the start of the last 32 bytes.
    /// Every family's SUB file on the server carries that same mark (they are the same bytes), so this
    /// says nothing about the family; the pins identify the image.
    public static func checkSubContainer(_ file: URL) throws {
        let data = try Data(contentsOf: file)
        let mark = Data("SDS-100-SUB".utf8) + Data([0])
        guard data.count >= 64, data.prefix(mark.count) == mark,
              data.suffix(32).prefix(mark.count) == mark
        else { throw FirmwareError.notASubImage(file.lastPathComponent) }
    }

    /// The companion files a previous staging of this same image may have left: its AppleDouble file
    /// and a partial copy (and that partial's AppleDouble file). Staging replaces them.
    private static func ownLeftovers(_ image: FirmwareImage) -> Set<String> {
        let partial = image.fileName + ".partial"
        return ["._" + image.fileName, partial, "._" + partial]
    }

    /// Refuses a card that contradicts the family or already holds another image (of either kind);
    /// returns the names in `firmware/`, subfolders included.
    private static func checkCard(_ folder: URL, for images: [FirmwareImage], family: FirmwareFamily) throws -> Set<String> {
        // readdir, not FileManager: FileManager hides `._` files on FAT, the bootloader does not.
        let paths = try CardListing.subpaths(of: folder)
        for path in paths {
            let name = (path as NSString).lastPathComponent
            if let found = FirmwareImage(fileName: name), found.family != family {
                throw FirmwareError.cardConflict(file: path, confirmed: family.name)
            }
        }
        let allowed = images.reduce(into: Set(images.map(\.fileName))) { $0.formUnion(ownLeftovers($1)) }
        for path in paths where looksLikeImage(path) && !allowed.contains(path) {
            throw FirmwareError.otherImagePresent(path)
        }
        return Set(paths)
    }
}
