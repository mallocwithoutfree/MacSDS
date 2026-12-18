/// Which SUB version a MAIN image needs, and which MAIN a SUB needs. Staging that would leave the
/// scanner with a pair Uniden rules out is refused, with no override: Uniden pairs them, and does not
/// say what happens otherwise.
///
/// Source: Uniden's SDS100 and SDS200 firmware pages (info.uniden.com, UnidenMan4/SDS100FirmwareUpdate
/// and SDS200FirmwareUpdate, read 2026-12-16): "1.23.20 Main" "Requires SUB V1.03.15 or later", and
/// "1.03.15 Sub" "Requires Main V1.23.20 or later". Uniden's `SDS200 V1.03.05 Sub.zip` readme: "This
/// sub is compatible with main V1.23.05 and above". Read for the US families; applied to every family,
/// since every family's SUB file is the same bytes (`database-update.md`).
public enum SubRequirement {
    /// From this MAIN version on, at least this SUB version. Keep sorted by `main`.
    static let table: [(main: FirmwareVersion, sub: FirmwareVersion)] = [
        (FirmwareVersion("1.23.20")!, FirmwareVersion("1.03.15")!),
    ]

    /// From this SUB version on, at least this MAIN version. Keep sorted by `sub`.
    static let mainTable: [(sub: FirmwareVersion, main: FirmwareVersion)] = [
        (FirmwareVersion("1.03.05")!, FirmwareVersion("1.23.05")!),
        (FirmwareVersion("1.03.15")!, FirmwareVersion("1.23.20")!),
    ]

    /// The oldest MAIN that SUB `sub` runs with; nil when Uniden states no requirement.
    public static func minimumMain(forSub sub: FirmwareVersion) -> FirmwareVersion? {
        mainTable.filter { sub >= $0.sub }.map(\.main).max()
    }

    /// Throws unless MAIN `main` meets SUB `sub`'s requirement.
    public static func check(sub: FirmwareVersion, main: FirmwareVersion) throws {
        guard let needed = minimumMain(forSub: sub), main < needed else { return }
        throw FirmwareError.mainTooOld(sub: sub.description, needs: needed.description, installed: main.description)
    }

    /// The oldest SUB that MAIN `main` runs with; nil when Uniden states no requirement.
    public static func minimumSub(forMain main: FirmwareVersion) -> FirmwareVersion? {
        table.filter { main >= $0.main }.map(\.sub).max()
    }

    /// Throws unless the installed SUB meets MAIN `main`'s requirement.
    public static func check(main: FirmwareVersion, installedSub: FirmwareVersion?) throws {
        guard let needed = minimumSub(forMain: main) else { return }
        guard let installed = installedSub else {
            throw FirmwareError.unreadableInstalledSub(main: main.description, needs: needed.description)
        }
        guard installed >= needed else {
            throw FirmwareError.subTooOld(main: main.description, needs: needed.description, installed: installed.description)
        }
    }
}
