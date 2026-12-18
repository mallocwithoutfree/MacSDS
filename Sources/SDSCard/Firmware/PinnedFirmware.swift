import Foundation

/// The size and SHA-256 of a firmware image we have checked.
public struct PinnedImage: Sendable, Equatable {
    public let size: Int64
    public let sha256: String

    public init(size: Int64, sha256: String) {
        self.size = size
        self.sha256 = sha256
    }
}

/// Firmware images whose bytes are known, by file name. Uniden's server is plain FTP (TLS refused) and
/// publishes no hashes or signatures, so an image is trusted only if it matches a pin here: a pinned
/// name with other bytes is refused outright, and an unpinned image needs an explicit override.
///
/// Recorded 2026-12-16 by downloading from `ftp.homepatrol.com/BCDx36HP` from one network
/// (`docs/research/database-update.md`, "Firmware pins"), and confirmed from a second network on
/// 2026-12-16 before the first real install. Adding a pin: download it twice over different networks, compare.
///
/// Every family's SUB file is the same bytes (checked for 1.03.06 and 1.03.15 across all five
/// families), so the SDS200 SUB pin equals the SDS-100 one.
public enum PinnedFirmware {
    public static let images: [String: PinnedImage] = [
        "SDS-100_V1_26_01.bin": PinnedImage(
            size: 2_162_688, sha256: "cfb07e720b37f88e58a738d3bd81d25b5d1f4484711167e653be301fbdac7d9a"),
        "SDS200_V1_26_01.bin": PinnedImage(
            size: 2_162_688, sha256: "40df3820f6a669add0980953a48ca7b5f95785b2e02dc3fd3a80be930197d40d"),
        "SDS-100-SUB_V1_03_15.firm": PinnedImage(
            size: 90_464, sha256: "c8fbee4370589ee801ee8bdf97f4476f7cf5d6362add850a13810b0750520909"),
        "SDS200-SUB_V1_03_15.firm": PinnedImage(
            size: 90_464, sha256: "c8fbee4370589ee801ee8bdf97f4476f7cf5d6362add850a13810b0750520909"),
    ]
}
