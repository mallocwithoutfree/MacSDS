import Foundation

/// The favorites lists on a card, read only: each list's name and settings from
/// `favorites_lists/f_list.cfg`, and what its `f_NNNNNN.hpd` file holds.
///
/// Read-only by design (v1 never edits favorites). It is tolerant where a writer must be strict: a
/// list whose file is missing or unreadable is reported with the problem, not dropped, and record
/// types or extra fields that the File Specification does not list are counted, not refused. Real
/// cards carry such extras (sdsctl's notes on an SDS100/SDS200 at firmware 1.26.01: 118-field
/// `F-List`, 9-field `T-Freq`, a bare `UnitID` record). The test cards have no favorites, so the tests
/// use synthetic files built from the spec and those notes.
public struct FavoritesCatalog: Sendable, Equatable {
    /// The folder on the card, relative to `BCDx36HP`.
    public static let folderName = "favorites_lists"
    public static let listFileName = "f_list.cfg"

    /// The lists, in `f_list.cfg` order (the scanner's order).
    public var lists: [List]
    /// `.hpd` files in the folder that no list names (the spec: `f_list.cfg` manages the file
    /// names). Shown so nothing on the card goes unseen.
    public var unlistedFiles: [String]
    /// Record types in `f_list.cfg` other than the header and `F-List`, with counts.
    public var otherRecords: [String: Int]

    public struct List: Sendable, Equatable {
        /// 1-based position in `f_list.cfg`.
        public var position: Int
        /// `UserName`: the name the scanner shows.
        public var name: String
        /// `Filename`, as written in `f_list.cfg`.
        public var fileName: String
        /// `LocationControl` (On/Off), `Monitor` (On/Off), `Quick key` and `NumberTag` (Off or 0-99),
        /// as written; nil when the record is too short to have them.
        public var locationControl: String?
        public var monitor: String?
        public var quickKey: String?
        public var numberTag: String?
        /// Fields in the `F-List` record, record type included (117 per the spec; 118 seen).
        public var fieldCount: Int
        /// What the list's file holds, or nil when it could not be read (see `problem`).
        public var contents: Contents?
        public var problem: String?
    }

    /// Counts of what one favorites `.hpd` file holds.
    public struct Contents: Sendable, Equatable {
        public var conventionalSystems = 0
        public var trunkSystems = 0
        /// `C-Group` + `T-Group`.
        public var departments = 0
        /// `C-Freq` + `TGID`: the channels the scanner scans.
        public var channels = 0
        public var sites = 0
        /// Every record, header included.
        public var records = 0
        /// Record types not counted above, with counts (header records excluded).
        public var otherRecords: [String: Int] = [:]

        public var systems: Int { conventionalSystems + trunkSystems }

        public init() {}

        init(_ file: CardTextFile) {
            for record in file.records {
                records += 1
                switch record.type {
                case "TargetModel", "FormatVersion": break
                case "Conventional": conventionalSystems += 1
                case "Trunk": trunkSystems += 1
                case "C-Group", "T-Group": departments += 1
                case "C-Freq", "TGID": channels += 1
                case "Site": sites += 1
                default: otherRecords[record.type, default: 0] += 1
                }
            }
        }
    }

    /// Reads the favorites of an opened card.
    public static func read(card: ScannerCard) throws -> FavoritesCatalog {
        try read(folder: card.folder.appendingPathComponent(folderName, isDirectory: true))
    }

    /// Reads a `favorites_lists` folder. Throws only when `f_list.cfg` itself cannot be read or is
    /// not a favorites list file; problems with a list's own file are reported on that list.
    public static func read(folder: URL) throws -> FavoritesCatalog {
        let config = try ScannerCard.read(folder.appendingPathComponent(listFileName), "\(folderName)/\(listFileName)")
        try ScannerCard.checkHeader(config, "\(folderName)/\(listFileName)")
        let names = try CardListing.names(in: folder)

        var lists: [List] = []
        var others: [String: Int] = [:]
        var used: Set<String> = []
        for record in config.records.dropFirst(2) {
            guard record.type == "F-List" else {
                others[record.type, default: 0] += 1
                continue
            }
            let position = lists.count + 1
            guard let name = record[parameter: 0], let fileName = record[parameter: 1] else {
                throw CardError.malformed("\(folderName)/\(listFileName)",
                                          "F-List record \(position) has no name or file name")
            }
            var list = List(position: position, name: name, fileName: fileName,
                            locationControl: record[parameter: 2], monitor: record[parameter: 3],
                            quickKey: record[parameter: 4], numberTag: record[parameter: 5],
                            fieldCount: record.fields.count)
            switch match(fileName, in: names) {
            case .failure(let problem):
                list.problem = problem.text
            case .success(let actual) where used.contains(actual.lowercased()):
                list.problem = "\(fileName) is also the file of an earlier list"
            case .success(let actual):
                used.insert(actual.lowercased())
                do {
                    let file = try CardTextFile(contentsOf: folder.appendingPathComponent(actual))
                    try ScannerCard.checkHeader(file, actual)
                    list.contents = Contents(file)
                } catch let error as CardError {
                    list.problem = error.description
                } catch let error as CardFileError {
                    list.problem = "\(actual): \(error.description)"
                } catch {
                    list.problem = "\(actual) cannot be read: \(error.localizedDescription)"
                }
            }
            lists.append(list)
        }

        let unlisted = names.filter {
            !$0.hasPrefix("._") && $0.lowercased().hasSuffix(".hpd") && !used.contains($0.lowercased())
        }
        return FavoritesCatalog(lists: lists, unlistedFiles: unlisted, otherRecords: others)
    }

    /// The name in the folder that `fileName` opens. The card is FAT, which ignores case, so the
    /// scanner finds a file whatever its case; so do we.
    private static func match(_ fileName: String, in names: [String]) -> Result<String, Problem> {
        guard !fileName.isEmpty else { return .failure(Problem(text: "the list names no file")) }
        guard !fileName.contains("/"), !fileName.contains("\\"), fileName != ".", fileName != ".." else {
            return .failure(Problem(text: "\(fileName) is not a plain file name"))
        }
        if names.contains(fileName) { return .success(fileName) }
        if let other = names.first(where: { $0.lowercased() == fileName.lowercased() }) { return .success(other) }
        return .failure(Problem(text: "\(fileName) is missing"))
    }

    private struct Problem: Error { var text: String }
}
