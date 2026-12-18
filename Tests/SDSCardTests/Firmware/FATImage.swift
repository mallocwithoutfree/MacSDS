import Foundation

/// A real FAT32 volume (a disk image made and mounted with `hdiutil`), because a scanner card is
/// FAT32 and APFS hides what matters there: AppleDouble `._` files, case-insensitive names.
final class FATImage {
    static var available: Bool { FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") }

    let mount: URL
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacSDS-fat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent("card.dmg").path
        try Self.run(["create", "-size", "40m", "-fs", "MS-DOS FAT32", "-volname", "CARD", "-layout", "MBRSPUD", image])
        let output = try Self.run(["attach", "-nobrowse", "-mountrandom", folder.path, image])
        guard let path = output.split(separator: "\n").last?.split(separator: "\t").last
            .map({ $0.trimmingCharacters(in: .whitespaces) }), path.hasPrefix("/") else {
            throw FATImageError("no mount point in: \(output)")
        }
        mount = URL(fileURLWithPath: path, isDirectory: true)
    }

    deinit {
        _ = try? Self.run(["detach", mount.path, "-force"])
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw FATImageError("hdiutil \(arguments.first ?? "") failed: \(output)")
        }
        return output
    }
}

struct FATImageError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
