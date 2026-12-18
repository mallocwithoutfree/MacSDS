import Foundation

/// Directory listings of a card as the scanner sees them.
///
/// FileManager hides AppleDouble `._` files on FAT volumes (checked 2026-12-16: `contentsOfDirectory`
/// and `subpathsOfDirectory` omit `._B.bin`, `readdir` lists it). The scanner's bootloader sees them,
/// so anything that decides what is on a card lists it with `readdir`.
enum CardListing {
    /// Names in `folder`, sorted, without `.` and `..`.
    static func names(in folder: URL) throws -> [String] {
        guard let directory = opendir(folder.path) else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSFilePathErrorKey: folder.path, NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO),
            ])
        }
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
            }
            if name != "." && name != ".." {
                names.append(name)
            }
        }
        return names.sorted()
    }

    /// Every path under `folder`, relative to it, subfolders included, sorted.
    static func subpaths(of folder: URL) throws -> [String] {
        var paths: [String] = []
        for name in try names(in: folder) {
            paths.append(name)
            let url = folder.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                paths += try subpaths(of: url).map { name + "/" + $0 }
            }
        }
        return paths.sorted()
    }
}
