import Foundation

public enum UpdateError: Error, Equatable, CustomStringConvertible {
    /// The card's database date is not `MM/DD/YYYY hh:mm:ss`.
    case unreadableCardDate(String)
    /// No Uniden FTP login in the environment or the Keychain.
    case noLogin
    /// The Keychain refused the lookup (OSStatus).
    case keychain(Int)
    /// A downloaded master database did not read as one.
    case notAMaster(name: String, reason: String)

    public var description: String {
        switch self {
        case .noLogin:
            """
            No login for Uniden's update server. Set UNIDEN_FTP_USER and UNIDEN_FTP_PASS (both), or store it \
            in the Keychain once: security add-generic-password -s "\(UpdateLogin.keychainService)" -a <user> -w
            """
        case let .keychain(status): "The Keychain refused the login lookup (OSStatus \(status))."
        case let .notAMaster(name, reason): "\(name) is not a readable master database: \(reason)"
        case let .unreadableCardDate(text): "The card's database date \"\(text)\" is not in the form MM/DD/YYYY hh:mm:ss."
        }
    }
}
