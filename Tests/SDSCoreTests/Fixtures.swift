import Foundation

/// Locates `Tests/Fixtures` from this source file, so tests need no bundled resources.
enum Fixtures {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // SDSCoreTests
        .deletingLastPathComponent()  // Tests
        .appendingPathComponent("Fixtures")

    static func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    static func text(_ path: String) throws -> String {
        try String(contentsOf: url(path), encoding: .utf8)
    }

    /// Every capture fixture: sdsctl's and the test scanners'.
    static let captures = [
        "third_party/sdsctl/sds100-info.jsonl",
        "third_party/sdsctl/sds200-network-recovery-probe.jsonl",
    ] + jims

    /// Captures recorded on the test scanners with `sdscap` (radio unit IDs masked).
    static let jims = [
        "captures/sds100-fw1.10.00-usb-identify.jsonl",
        "captures/sds100-fw1.10.00-usb-levels.jsonl",
        "captures/sds100-fw1.10.00-usb-push.jsonl",
        "captures/sds100-fw1.10.00-usb-status.jsonl",
        "captures/sds200-fw1.10.07-udp-departments.jsonl",
        "captures/sds200-fw1.10.07-udp-favorites.jsonl",
        "captures/sds200-fw1.10.07-udp-identify.jsonl",
        "captures/sds200-fw1.10.07-udp-levels.jsonl",
        "captures/sds200-fw1.10.07-udp-push.jsonl",
        "captures/sds200-fw1.10.07-udp-status.jsonl",
    ]
}
