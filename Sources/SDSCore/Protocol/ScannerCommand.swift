/// The commands MacSDS can send to a scanner. There is no raw-command path: a command that is not a
/// case here cannot be put on the wire.
///
/// The allowlist is the v1 subset of Uniden's Remote Command Specification V1.02 (see
/// `docs/research/sds-protocol.md`, "v1 command subset"), plus the undocumented `VOL`/`SQL` and
/// `KEY` with press mode `P`, which the owner approved on 2026-12-15. `GLT,FL` and `GLT,DEPT` are documented
/// read-only list commands, already run on the test SDS200.
public enum ScannerCommand: Sendable, Equatable, Hashable {
    /// `MDL`: the model name.
    case model
    /// `VER`: the MAIN firmware version.
    case firmwareVersion
    /// `GSI`: one status document.
    case status
    /// `PSI,<ms>`: the scanner pushes a status document at this interval; 0 stops the push.
    case statusPush(intervalMS: Int)
    /// `KEY,<code>,P`: one press of a front-panel key.
    case key(ScannerKey)
    /// `HLD`: hold on a system, department, site or channel.
    case hold(ScannerTarget)
    /// `AVD`: avoid or stop avoiding.
    case avoid(ScannerTarget, AvoidAction)
    /// `NXT` / `PRV`: step forward or back, 1 to 8 times.
    case next(ScannerTarget, count: Int)
    case previous(ScannerTarget, count: Int)
    /// `VOL` / `VOL,<n>` (undocumented, approved). Sets the scanner's speaker, not network audio.
    case volume
    case setVolume(Int)
    /// `SQL` / `SQL,<n>` (undocumented, approved).
    case squelch
    case setSquelch(Int)
    /// `GLT,FL`: the favorites lists (and the built-in monitor lists).
    case favoritesLists
    /// `GLT,DEPT,<system index>`: the departments of a system.
    case departments(system: UInt32)

    /// The range `setVolume` accepts: the larger of the spec's two ranges (0-29); the model may allow less.
    public static let volumeRange = 0...29
    /// The range `setSquelch` accepts: the larger of the spec's two ranges (0-19).
    public static let squelchRange = 0...19
    /// `PSI` intervals other than 0 (stop). The scanner's own limits are not documented.
    public static let pushIntervalRange = 100...60_000
    public static let stepRange = 1...8

    /// The leading token of the command, which its reply repeats.
    public var token: String {
        switch self {
        case .model: "MDL"
        case .firmwareVersion: "VER"
        case .status: "GSI"
        case .statusPush: "PSI"
        case .key: "KEY"
        case .hold: "HLD"
        case .avoid: "AVD"
        case .next: "NXT"
        case .previous: "PRV"
        case .volume, .setVolume: "VOL"
        case .squelch, .setSquelch: "SQL"
        case .favoritesLists, .departments: "GLT"
        }
    }

    /// What a successful reply looks like.
    public enum ReplyKind: Sendable { case line, xml }

    public var replyKind: ReplyKind {
        switch self {
        case .status, .favoritesLists, .departments: .xml
        default: .line
        }
    }

    /// True when sending the command twice has the same effect as once, so a reply lost on UDP may be
    /// asked for again. Key presses, holds, avoids and steps are never repeated.
    public var isRepeatable: Bool {
        switch self {
        case .model, .firmwareVersion, .status, .statusPush, .volume, .setVolume, .squelch, .setSquelch,
             .favoritesLists, .departments: true
        case .key, .hold, .avoid, .next, .previous: false
        }
    }

    /// The command line without its CR.
    public func encoded() throws(ScannerCommandError) -> String {
        switch self {
        case .model: return "MDL"
        case .firmwareVersion: return "VER"
        case .status: return "GSI"
        case let .statusPush(ms):
            guard ms == 0 || Self.pushIntervalRange.contains(ms) else { throw .outOfRange("PSI interval", ms) }
            return "PSI,\(ms)"
        case let .key(key): return "KEY,\(key.rawValue),P"
        case let .hold(target): return "HLD,\(target.arguments)"
        case let .avoid(target, action): return "AVD,\(target.arguments),\(action.rawValue)"
        case let .next(target, count):
            guard Self.stepRange.contains(count) else { throw .outOfRange("step count", count) }
            return "NXT,\(target.arguments),\(count)"
        case let .previous(target, count):
            guard Self.stepRange.contains(count) else { throw .outOfRange("step count", count) }
            return "PRV,\(target.arguments),\(count)"
        case .volume: return "VOL"
        case let .setVolume(level):
            guard Self.volumeRange.contains(level) else { throw .outOfRange("volume", level) }
            return "VOL,\(level)"
        case .squelch: return "SQL"
        case let .setSquelch(level):
            guard Self.squelchRange.contains(level) else { throw .outOfRange("squelch", level) }
            return "SQL,\(level)"
        case .favoritesLists: return "GLT,FL"
        case let .departments(system): return "GLT,DEPT,\(system)"
        }
    }
}

public enum ScannerCommandError: Error, Equatable, CustomStringConvertible {
    case outOfRange(String, Int)

    public var description: String {
        switch self {
        case let .outOfRange(what, value): "The \(what) \(value) is out of range."
        }
    }
}

/// What `HLD`, `AVD`, `NXT` and `PRV` act on. Indexes come from a status document (`Index`
/// attributes) and stop being valid when its `DB_Counter` changes (spec p.25).
public enum ScannerTarget: Sendable, Equatable, Hashable {
    case system(UInt32)
    case department(UInt32, system: UInt32)
    case site(UInt32)
    /// A conventional channel (`CFREQ`).
    case channel(UInt32)
    /// A trunked talkgroup channel (`TGID`).
    case talkgroup(UInt32)

    /// `<tkw>,<x1>,<x2>`; x2 is empty except for a department (spec p.13).
    var arguments: String {
        switch self {
        case let .system(index): "SYS,\(index),"
        case let .department(index, system): "DEPT,\(index),\(system)"
        case let .site(index): "SITE,\(index),"
        case let .channel(index): "CFREQ,\(index),"
        case let .talkgroup(index): "TGID,\(index),"
        }
    }
}

/// `AVD` status values (spec p.7).
public enum AvoidAction: Int, Sendable, Equatable, Hashable {
    case permanent = 1
    case temporary = 2
    case stop = 3
}

/// Front-panel keys, with the codes from the spec's key table (p.35). The SDS200 is not in that table;
/// check each key on hardware before relying on it there.
public enum ScannerKey: String, Sendable, CaseIterable {
    case menu = "M", function = "F", avoid = "L"
    case digit0 = "0", digit1 = "1", digit2 = "2", digit3 = "3", digit4 = "4"
    case digit5 = "5", digit6 = "6", digit7 = "7", digit8 = "8", digit9 = "9"
    /// `.` / No
    case dot = "."
    /// E / Yes
    case enter = "E"
    /// Soft keys 1-3 (System, Department, Channel).
    case system = "A", department = "B", channel = "C"
    case knobRight = ">", knobLeft = "<", knobPush = "^"
    case backlight = "V", replay = "Y", zip = "Z", range = "R"
}
