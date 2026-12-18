import Foundation

/// Low-level writes to a scanner card (FAT32), shared by the firmware stager and the database writer.
enum CardIO {
    /// Writes `data` and forces it to the medium (F_FULLFSYNC) before returning, so a rename that
    /// follows cannot reach the card ahead of the contents.
    static func writeDurably(_ data: Data, to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        guard fcntl(handle.fileDescriptor, F_FULLFSYNC) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Flushes a folder's entries (the rename) to the medium. msdosfs may not support F_FULLFSYNC on
    /// a folder; then plain fsync, whose failure is an error.
    static func syncFolder(_ folder: URL) throws {
        let descriptor = open(folder.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        if fcntl(descriptor, F_FULLFSYNC) != 0 {
            guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    /// Removes every extended attribute of `file`, and its AppleDouble `._` companion if one is left.
    static func stripExtendedAttributes(_ file: URL) throws {
        let size = listxattr(file.path, nil, 0, XATTR_NOFOLLOW)
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: size)
            guard listxattr(file.path, &buffer, size, XATTR_NOFOLLOW) == size else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let names = buffer.split(separator: 0).map { String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }
            for name in names where removexattr(file.path, name, XATTR_NOFOLLOW) != 0 && errno != ENOATTR {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        let companion = file.deletingLastPathComponent().appendingPathComponent("._" + file.lastPathComponent)
        if unlink(companion.path) != 0 && errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Throws the current `errno` as a POSIXError.
    static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
