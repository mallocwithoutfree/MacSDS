import Foundation
import Testing

/// The test card copies in `LocalData/cards/` (git-ignored: Uniden database data and serial numbers).
/// Tests that need them are skipped where the folder is absent, e.g. on a fresh clone.
enum LocalCards {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // SDSCardTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // repo
        .appendingPathComponent("LocalData/cards", isDirectory: true)

    /// Each card copy: a folder holding `BCDx36HP/`.
    static let all: [URL] = {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().map { root.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("BCDx36HP/scanner.inf").path) }
    }()

    static var available: Bool { !all.isEmpty }

    static func card(_ prefix: String) -> URL? { all.first { $0.lastPathComponent.hasPrefix(prefix) } }

    /// Every Uniden text file on a card (everything except the binary `.dat` tables and macOS
    /// metadata), relative to the card root.
    static func textFiles(in card: URL) -> [String] {
        let folder = card.appendingPathComponent("BCDx36HP")
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])!
        var paths: [String] = []
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  url.pathExtension != "dat", !url.lastPathComponent.hasPrefix(".") else { continue }
            paths.append(String(url.path.dropFirst(card.path.count + 1)))
        }
        return paths.sorted()
    }

    /// A scratch copy of a card's small files (everything but `HPDB/s_*`), for fault-case tests.
    static func scratchCopy(of card: URL) throws -> URL {
        let files = FileManager.default
        let target = files.temporaryDirectory.appendingPathComponent("MacSDS-card-\(UUID().uuidString)", isDirectory: true)
        let source = card.appendingPathComponent("BCDx36HP")
        for folder in ["HPDB", "favorites_lists", "firmware"] {
            try files.createDirectory(at: target.appendingPathComponent("BCDx36HP/\(folder)"), withIntermediateDirectories: true)
        }
        for name in ["scanner.inf", "profile.cfg", "HPDB/hpdb.cfg", "favorites_lists/f_list.cfg"] {
            try files.copyItem(at: source.appendingPathComponent(name), to: target.appendingPathComponent("BCDx36HP/\(name)"))
        }
        return target
    }
}
