import Foundation

/// One line of a `LIST` reply.
public struct FTPListEntry: Sendable, Equatable {
    public var name: String
    public var isDirectory: Bool
    /// Bytes; nil for a directory.
    public var size: Int64?
    /// The date and time as listed, in the server's local time zone, which the listing does not
    /// state. Good for display; use `MDTM` (UTC) when the exact time matters.
    public var listed: DateComponents
}

/// Parsers for what Uniden's server (Microsoft FTP Service) sends in listings and `MDTM` replies.
enum FTPListing {
    /// `NLST`: one name per line.
    static func parse(nameList text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// `LIST` in the MS-DOS style IIS uses: `MM-DD-YY  hh:mmAM  <DIR>|size  name`.
    /// Any other line is an error: a listing we cannot read must not be partly believed.
    static func parse(list text: String) throws -> [FTPListEntry] {
        try text.split(whereSeparator: \.isNewline).map { line in
            let refuse = FTPError.unparsableListing(String(line))
            guard let match = line.wholeMatch(of: msdosLine) else { throw refuse }
            let (_, month, day, year, hour12, minute, half, sizeField, name) = match.output
            guard let month = Int(month), let day = Int(day), let year = Int(year), let hour12 = Int(hour12),
                  let minute = Int(minute) else { throw refuse }
            var hour = hour12 % 12
            if half == "PM" {
                hour += 12
            }
            let isDirectory = sizeField == "<DIR>"
            var size: Int64?
            if !isDirectory {
                guard let bytes = Int64(sizeField) else { throw refuse }
                size = bytes
            }
            return FTPListEntry(
                name: String(name), isDirectory: isDirectory, size: size,
                listed: DateComponents(year: fullYear(year), month: month, day: day, hour: hour, minute: minute))
        }
    }

    /// `MDTM` reply text: `YYYYMMDDhhmmss[.sss]`, always UTC (RFC 3659 section 3).
    static func parse(modificationTime text: String) throws -> Date {
        guard let match = text.wholeMatch(of: mdtm) else { throw FTPError.unparsableTime(text) }
        let (_, year, month, day, hour, minute, second, fraction) = match.output
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let year = Int(year), let month = Int(month), let day = Int(day), let hour = Int(hour),
              let minute = Int(minute), let second = Int(second),
              let date = calendar.date(from: DateComponents(
                  year: year, month: month, day: day, hour: hour, minute: minute, second: second))
        else { throw FTPError.unparsableTime(text) }
        guard let fraction else { return date }
        guard let value = Double("0." + fraction) else { throw FTPError.unparsableTime(text) }
        return date.addingTimeInterval(value)
    }

    /// Two-digit years as POSIX `strptime` `%y` reads them: 69-99 are 19xx, 00-68 are 20xx. Uniden's
    /// server lists files from 2013 on.
    private static func fullYear(_ twoDigits: Int) -> Int {
        twoDigits >= 69 ? 1900 + twoDigits : 2000 + twoDigits
    }

    // [0-9], not \d: \d matches any Unicode digit, which Int() does not read.
    nonisolated(unsafe) private static let msdosLine =
        /([0-9]{2})-([0-9]{2})-([0-9]{2}) +([0-9]{2}):([0-9]{2})(AM|PM) +(<DIR>|[0-9]+) +(.+)/
    nonisolated(unsafe) private static let mdtm =
        /([0-9]{4})([0-9]{2})([0-9]{2})([0-9]{2})([0-9]{2})([0-9]{2})(?:\.([0-9]{1,6}))?/
}
