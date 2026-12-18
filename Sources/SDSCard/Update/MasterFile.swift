import Foundation

/// A master database file on Uniden's server, `MasterHpdb_MM_DD_YYYY.gz`.
public struct MasterFile: Sendable, Equatable {
    public let fileName: String
    public let year: Int
    public let month: Int
    public let day: Int

    public init?(fileName: String) {
        guard let match = fileName.wholeMatch(of: /MasterHpdb_([0-9]{2})_([0-9]{2})_([0-9]{4})\.gz/),
              let month = Int(match.1), let day = Int(match.2), let year = Int(match.3),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        self.fileName = fileName
        self.year = year
        self.month = month
        self.day = day
    }

    /// The date as the card's `DateModified` writes it: `MM/DD/YYYY`.
    public var dateText: String { String(format: "%02d/%02d/%04d", month, day, year) }

    /// The newest master among a directory listing's names.
    public static func newest(among names: [String]) -> MasterFile? {
        names.compactMap { MasterFile(fileName: $0) }.max { $0.sortKey < $1.sortKey }
    }

    /// Whether this master is from a later day than a card database dated `MM/DD/YYYY hh:mm:ss`.
    public func isNewer(thanCardDate text: String) throws -> Bool {
        guard let match = text.wholeMatch(of: /([0-9]{2})\/([0-9]{2})\/([0-9]{4}) [0-9]{2}:[0-9]{2}:[0-9]{2}/),
              let month = Int(match.1), let day = Int(match.2), let year = Int(match.3) else {
            throw UpdateError.unreadableCardDate(text)
        }
        return sortKey > year * 10_000 + month * 100 + day
    }

    private var sortKey: Int { year * 10_000 + month * 100 + day }
}
