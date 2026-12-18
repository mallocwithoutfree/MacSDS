import Foundation

extension FirmwareImage {
    /// What a default update stages: the newest MAIN and the newest SUB on the server for `family`, each
    /// only when newer than the installed one (a SUB also when the installed SUB cannot be read; the
    /// stager then refuses with the reason). Empty when the card has the newest of both.
    public static func updates(for family: FirmwareFamily, target: FirmwareTarget, among names: [String]) -> [FirmwareImage] {
        var wanted: [FirmwareImage] = []
        if let main = newest(.main, for: family, among: names), main.version > target.installedMain {
            wanted.append(main)
        }
        if let sub = newest(.sub, for: family, among: names), target.installedSub.map({ sub.version > $0 }) ?? true {
            wanted.append(sub)
        }
        return wanted
    }
}
