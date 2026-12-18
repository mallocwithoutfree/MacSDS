import Foundation

/// Turns a master database record into the form the scanner card holds.
///
/// The master leaves off trailing optional fields and differs from the card in a few spellings.
/// Every rule below holds for every record of both test cards (2021 and 2022 databases, written
/// by the scanner or Sentinel) against the 2025 master; see `docs/research/database-update.md`,
/// "Master vs card" and "Splitter groundwork". Where the File Specification V1.08 and the cards
/// disagree (`T-Freq` field 4), the cards win: that form is proven to work on the scanners.
///
/// Already-normalised records (from a card) are returned unchanged, so card -> master shape ->
/// card is the identity. A record whose field count is neither the master's nor the card's is
/// refused: a new master format is investigated, not written to a card.
public enum CardRecordNormaliser {
    public typealias Record = CardTextFile.Record

    /// Field counts (type included): master form, card form.
    static let fieldCounts: [String: (master: Int, card: Int)] = [
        "Conventional": (7, 15), "C-Group": (9, 11), "C-Freq": (9, 18), "Site": (18, 19), "T-Group": (9, 10),
        "Trunk": (22, 22), "TGID": (17, 17), "T-Freq": (8, 8), "FleetMap": (10, 10), "BandPlan_Mot": (26, 26),
        "BandPlan_P25": (34, 34), "Rectangle": (6, 6), "AreaState": (3, 3), "AreaCounty": (3, 3),
        "StateInfo": (5, 5), "CountyInfo": (4, 4), "LM": (9, 9), "LM_Frequency": (4, 4),
    ]

    /// What the card adds after the master's fields (File Specification defaults, as on the cards).
    static let padding: [String: [String]] = [
        "Conventional": Array(repeating: "", count: 8),   // Quick Key ... Digital Threshold Level
        "C-Group": ["Off", "Global"],                       // Quick Key, Filter
        "C-Freq": Array(repeating: "", count: 9),           // Audio Option's followers ... Priority Channel
        "Site": ["Global"],                                 // Filter
        "T-Group": [""],                                    // Quick Key
    ]

    public static func card(_ record: Record) throws -> Record {
        let type = record.type
        guard let counts = fieldCounts[type] else { throw NormaliseError.unknownType(type) }
        var fields = record.fields
        if fields.count == counts.master, counts.master != counts.card {
            fields += padding[type]!
        } else if fields.count != counts.card {
            throw NormaliseError.fieldCount(type: type, count: fields.count, expected: [counts.master, counts.card])
        }
        switch type {
        case "Conventional", "Trunk":
            fields[5] = ""                    // date of last change: blank on every card system
        case "T-Freq":
            fields[4] = ""                    // Reserve(Avoid): master and spec "Off", every card ""
        case "Rectangle":
            fields[1] = ""                    // MyId: every card leaves it empty; the rectangle follows its owner
        case "Site":
            if fields[17] == "SRCH" { fields[17] = "Srch" }        // NAC: spec and cards spell it Srch
        case "C-Freq":
            if fields[7] == "NAC=SRCH" { fields[7] = "NAC=Srch" }  // Audio Option, same spelling
        default:
            break
        }
        return Record(fields)
    }
}

public enum NormaliseError: Error, Equatable, CustomStringConvertible {
    case unknownType(String)
    case fieldCount(type: String, count: Int, expected: [Int])

    public var description: String {
        switch self {
        case let .unknownType(type): "No card form is known for \(type) records."
        case let .fieldCount(type, count, expected):
            "\(type) has \(count) fields; MacSDS knows \(expected.map(String.init).joined(separator: " or ")). "
                + "This master has a format MacSDS has not seen."
        }
    }
}
