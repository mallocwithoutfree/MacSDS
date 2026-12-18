import Foundation

/// Whether the server offers a newer MAIN image than the one installed. Never "up to date" without
/// an answer: an unreadable installed version is an error, and no image on the server says so.
public enum MainUpdate: Sendable, Equatable {
    case available(FirmwareImage)
    case upToDate(FirmwareImage)
    case noneOnServer

    public static func check(installed: String, family: FirmwareFamily, names: [String]) throws -> MainUpdate {
        guard let version = FirmwareVersion(installed) else { throw FirmwareError.unreadableInstalledVersion(installed) }
        guard let newest = FirmwareImage.newest(.main, for: family, among: names) else { return .noneOnServer }
        if newest.version > version {
            return .available(newest)
        }
        return .upToDate(newest)
    }
}
