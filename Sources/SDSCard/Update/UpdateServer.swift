import Foundation
import Security

/// Uniden's update folder on its FTP server (`ftp.homepatrol.com/BCDx36HP`, shared by every model):
/// master databases and firmware images. Opened logged in and in that folder.
public struct UpdateServer: Sendable {
    public static let host = "ftp.homepatrol.com"
    public static let directory = "/BCDx36HP"
    let ftp: FTPClient

    /// Where downloads are kept: `~/Library/Application Support/MacSDS/Downloads`.
    public static var defaultDownloads: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacSDS/Downloads", isDirectory: true)
    }

    /// Logs in and changes to the update folder.
    public static func open(_ ftp: FTPClient) async throws -> UpdateServer {
        try await ftp.connect()
        do {
            try await ftp.changeDirectory(directory)
        } catch {
            await ftp.close()
            throw error
        }
        return UpdateServer(ftp: ftp)
    }

    public func close() async { await ftp.close() }

    /// Runs `body` with a logged-in session in the update folder, closing it afterwards. The login is
    /// `UpdateLogin.resolve()`'s unless given. `body` runs on the caller's actor.
    public static func withSession<T: Sendable>(login: FTPLogin? = nil,
                                                isolation: isolated (any Actor)? = #isolation,
                                                _ body: (UpdateServer) async throws -> T) async throws -> T {
        let server = try await open(FTPClient(host: host, login: login ?? UpdateLogin.resolve()))
        do {
            let result = try await body(server)
            await server.close()
            return result
        } catch {
            await server.close()
            throw error
        }
    }

    /// The file names in the update folder.
    public func names() async throws -> [String] {
        try await ftp.nameList()
    }

    /// The server's size for a file.
    public func size(of name: String) async throws -> Int64 {
        try await ftp.size(of: name)
    }

    /// Makes sure `folder` holds `name` at the server's size, and with the pinned bytes when `pin` is
    /// given: a local copy that matches is kept, anything else is downloaded again (size checked by the
    /// client). A download that does not match the pin is removed and refused.
    public func fetch(_ name: String, into folder: URL, pin: PinnedImage? = nil) async throws -> (url: URL, size: Int64) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        let expected = try await ftp.size(of: name)
        if let local = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64, local == expected,
           try pin.map({ try CardBackup.sha256(of: url) == $0.sha256 }) ?? true {
            return (url, expected)
        }
        let size = try await ftp.download(name, to: url)
        if let pin {
            let actual = try CardBackup.sha256(of: url)
            guard actual == pin.sha256 else {
                try FileManager.default.removeItem(at: url)
                throw FirmwareError.pinMismatch(name: name, expected: pin.sha256, actual: actual)
            }
        }
        return (url, size)
    }

    /// Fetches a master database and reads it whole. One that does not read is removed.
    public func fetchMaster(_ master: MasterFile, into folder: URL) async throws -> (url: URL, summary: MasterDatabase.Summary) {
        let (url, _) = try await fetch(master.fileName, into: folder)
        do {
            return (url, try Self.checkMaster(url))
        } catch {
            try FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// Reads a master database file whole, checking its layout.
    public static func checkMaster(_ url: URL) throws -> MasterDatabase.Summary {
        do {
            return try MasterDatabase.read(url) { _ in }
        } catch {
            throw UpdateError.notAMaster(name: url.lastPathComponent, reason: "\(error)")
        }
    }
}

/// The Uniden FTP login: from `UNIDEN_FTP_USER` and `UNIDEN_FTP_PASS`, else from the Keychain. Never
/// stored in the repo or on disk by MacSDS.
public enum UpdateLogin {
    /// The Keychain item: a generic password with this service name; the account is the user name.
    public static let keychainService = "MacSDS Uniden FTP"

    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment,
                               keychain: () throws -> FTPLogin? = keychainLogin) throws -> FTPLogin {
        let user = environment["UNIDEN_FTP_USER"]
        let password = environment["UNIDEN_FTP_PASS"]
        if let user, let password {
            return FTPLogin(user: user, password: password)
        }
        if user != nil || password != nil {
            throw UpdateError.noLogin
        }
        guard let login = try keychain() else { throw UpdateError.noLogin }
        return login
    }

    /// Stores `login` in the Keychain (replacing any stored one).
    public static func store(_ login: FTPLogin) throws {
        let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService]
        SecItemDelete(match as CFDictionary)
        var add = match
        add[kSecAttrAccount as String] = login.user
        add[kSecValueData as String] = Data(login.password.utf8)
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw UpdateError.keychain(Int(status)) }
    }

    /// The login stored in the Keychain, or nil when there is none.
    public static func keychainLogin() throws -> FTPLogin? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let item = result as? [String: Any],
              let user = item[kSecAttrAccount as String] as? String,
              let data = item[kSecValueData as String] as? Data else {
            throw UpdateError.keychain(Int(status))
        }
        return FTPLogin(user: user, password: String(decoding: data, as: UTF8.self))
    }
}
