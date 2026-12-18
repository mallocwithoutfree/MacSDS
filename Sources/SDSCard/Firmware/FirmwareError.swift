/// Why a firmware image was not staged, or a family not confirmed.
public enum FirmwareError: Error, Equatable, CustomStringConvertible {
    case familyNotForModel(family: String, model: String)
    case unreadableConfirmations(String, String)
    /// The user has not confirmed which firmware family this scanner belongs to.
    case familyNotConfirmed(model: String)
    case wrongFamily(image: String, confirmed: String)
    /// Nothing was given to stage.
    case nothingToStage
    /// Two MAIN or two SUB images at once (Uniden: never more than one of each).
    case twoOfAKind([String])
    /// A SUB image was given and the card's SUB version cannot be read.
    case subVersionUnknown
    case notNewer(installed: String, offered: String)
    /// The downloaded file's size differs from the server's `SIZE`.
    case sizeMismatch(expected: Int64, actual: Int64)
    /// The card's `firmware/` holds an image of another family (path relative to `firmware/`).
    case cardConflict(file: String, confirmed: String)
    /// Another MAIN image is already waiting in `firmware/` (path relative to `firmware/`).
    case otherImagePresent(String)
    /// The copy on the card does not match the download.
    case copyCorrupted(String)
    case notASubImage(String)
    /// The image's name is pinned, and its bytes are not the pinned ones. No override.
    case pinMismatch(name: String, expected: String, actual: String)
    /// No pinned hash for this image; staging it needs an explicit override.
    case notPinned(name: String, sha256: String)
    case unreadableInstalledVersion(String)
    /// The MAIN needs a newer SUB than the scanner would have afterwards. No override.
    case subTooOld(main: String, needs: String, installed: String)
    /// The SUB needs a newer MAIN than the scanner would have afterwards. No override.
    case mainTooOld(sub: String, needs: String, installed: String)
    /// The image has a SUB requirement and the card's SUB version cannot be read.
    case unreadableInstalledSub(main: String, needs: String)
    /// The file to copy is not named as the image it is said to be.
    case fileNameMismatch(file: String, image: String)
    /// After staging, `firmware/` does not hold exactly one image (paths relative to `firmware/`).
    case cardNotClean([String])

    public var description: String {
        switch self {
        case let .familyNotForModel(family, model): "\(family) firmware is not for an \(model)."
        case let .unreadableConfirmations(path, why): "Could not read the firmware family confirmations in \(path): \(why)."
        case let .familyNotConfirmed(model):
            "Which firmware family this \(model) belongs to has not been confirmed. Confirm it before updating."
        case let .wrongFamily(image, confirmed): "This is \(image) firmware; this scanner is confirmed as \(confirmed)."
        case .nothingToStage: "No firmware image was given to stage."
        case let .twoOfAKind(names):
            "Only one MAIN and one SUB image may be staged at a time (Uniden); given: \(names.joined(separator: ", "))."
        case .subVersionUnknown: "The card's SUB version cannot be read from scanner.inf, so a SUB image cannot be checked against it."
        case let .notNewer(installed, offered):
            "Firmware \(offered) is not newer than the installed \(installed). Downgrading needs explicit confirmation."
        case let .sizeMismatch(expected, actual): "The downloaded firmware is \(actual) bytes; the server says \(expected)."
        case let .cardConflict(file, confirmed):
            "The card holds \(file), which belongs to another family than the confirmed \(confirmed). Check the family."
        case let .otherImagePresent(file):
            "The card already holds a firmware image waiting to install (\(file)). Only one may be there at a time."
        case let .copyCorrupted(name): "The copy of \(name) on the card does not match the download."
        case let .notASubImage(file): "\(file) is not a SUB firmware container."
        case let .pinMismatch(name, expected, actual):
            "\(name) is not the image MacSDS knows by that name (SHA-256 \(actual), expected \(expected)). It may be damaged or altered; it will not be staged."
        case let .notPinned(name, sha256):
            "\(name) (SHA-256 \(sha256)) is not one of the images MacSDS has checked. Uniden's server offers no way to verify it; stage it only with --trust-unpinned."
        case let .fileNameMismatch(file, image): "The file \(file) is not the firmware image \(image)."
        case let .cardNotClean(images):
            "After staging, the card's firmware folder holds \(images.joined(separator: ", ")), not exactly one image. Do not restart the scanner until it is cleaned up."
        case let .unreadableInstalledVersion(text): "The card's firmware version \"\(text)\" is not in the form 1.10.00."
        case let .subTooOld(main, needs, installed):
            "MAIN \(main) requires SUB \(needs) or later (Uniden), and the scanner would be left with SUB \(installed). Stage SUB \(needs) or later with it."
        case let .mainTooOld(sub, needs, installed):
            "SUB \(sub) requires MAIN \(needs) or later (Uniden), and the scanner would be left with MAIN \(installed). Stage MAIN \(needs) or later with it."
        case let .unreadableInstalledSub(main, needs):
            "MAIN \(main) requires SUB \(needs) or later (Uniden), and the card's SUB version cannot be read from scanner.inf."
        }
    }
}
