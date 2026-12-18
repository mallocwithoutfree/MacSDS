import CryptoKit
import Foundation
import Testing
@testable import SDSCard

@Suite("FTP client against the recorded Uniden server", .serialized)
struct FTPClientTests {
    let login = FTPLogin(user: "uniden", password: FakeFTPServer.password)
    let firmware = "SDS-100-SUB_V1_03_15.firm"

    func client(_ server: FakeFTPServer, password: String? = nil, timeout: Duration = .seconds(5)) -> FTPClient {
        FTPClient(host: "127.0.0.1", port: server.port,
                  login: FTPLogin(user: login.user, password: password ?? login.password), timeout: timeout)
    }

    func scratchFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("MacSDS-ftp-\(UUID().uuidString)")
    }

    @Test("Logs in, binary mode, as the real session did")
    func login() async throws {
        let server = try await FakeFTPServer()
        defer { server.stop() }
        let ftp = client(server)
        try await ftp.connect()
        await ftp.close()
        #expect(server.commands == ["USER uniden", "PASS \(FakeFTPServer.password)", "TYPE I", "QUIT"])
    }

    @Test("A wrong password is reported as a rejected login")
    func wrongPassword() async throws {
        let server = try await FakeFTPServer()
        defer { server.stop() }
        await #expect(throws: FTPError.loginRejected("530 User cannot log in.")) {
            try await client(server, password: "wrong").connect()
        }
    }

    @Test("A failed login leaves nothing open: the next connect tries again, commands are refused")
    func failedLoginCloses() async throws {
        let server = try await FakeFTPServer()
        defer { server.stop() }
        let ftp = client(server, password: "wrong")
        await #expect(throws: FTPError.loginRejected("530 User cannot log in.")) { try await ftp.connect() }
        await #expect(throws: FTPError.notConnected) { try await ftp.changeDirectory("/BCDx36HP") }
        await #expect(throws: FTPError.loginRejected("530 User cannot log in.")) { try await ftp.connect() }
        #expect(!server.commands.contains("CWD /BCDx36HP"))
    }

    @Test("Lists the update directory by name and in full over EPSV")
    func listings() async throws {
        let server = try await FakeFTPServer()
        defer { server.stop() }
        let ftp = client(server)
        try await ftp.connect()
        try await ftp.changeDirectory("/BCDx36HP")
        let names = try await ftp.nameList()
        let entries = try await ftp.list()
        await ftp.close()
        #expect(names.count == 348)
        #expect(entries.map(\.name) == names)
        #expect(server.commands.filter { $0 == "EPSV" }.count == 2)
        #expect(!server.commands.contains("PASV"))
    }

    @Test("Falls back to PASV, and connects to the control host, not the address PASV names")
    func passiveFallback() async throws {
        var faults = FakeFTPServer.Faults()
        faults.refuseEPSV = true
        let server = try await FakeFTPServer(faults: faults)
        defer { server.stop() }
        let ftp = client(server)
        try await ftp.connect()
        try await ftp.changeDirectory("/BCDx36HP")
        #expect(try await ftp.nameList().count == 348)
        #expect(try await ftp.nameList().count == 348)
        await ftp.close()
        // EPSV is tried once; after a refusal the client goes straight to PASV.
        #expect(server.commands.filter { $0 == "EPSV" }.count == 1)
        #expect(server.commands.filter { $0 == "PASV" }.count == 2)
    }

    /// RFC 2428 section 3: the data connection goes to the control connection's address. Looking the
    /// name up again could pick another address or family (IPv6 vs IPv4), which IIS rejects.
    @Test("Data connections reuse the address the control connection reached, not the host name")
    func dataGoesToControlAddress() async throws {
        let server = try await FakeFTPServer()
        defer { server.stop() }
        let ftp = FTPClient(host: "localhost", port: server.port, login: login, timeout: .seconds(5))
        try await ftp.connect()
        try await ftp.changeDirectory("/BCDx36HP")
        #expect(try await ftp.nameList().count == 348)
        #expect(await ftp.dataHost.map { "\($0)" } == "127.0.0.1")
        await ftp.close()
    }

    @Test("SIZE and MDTM of a file")
    func sizeAndTime() async throws {
        let server = try await FakeFTPServer()
        defer { server.stop() }
        let ftp = client(server)
        try await ftp.connect()
        try await ftp.changeDirectory("/BCDx36HP")
        #expect(try await ftp.size(of: firmware) == 90464)
        #expect(try await ftp.modificationTime(of: firmware) == Date(timeIntervalSince1970: 1_760_731_310))
        await ftp.close()
    }

    @Test("A missing file is an error carrying the server's 550")
    func missingFile() async throws {
        let server = try await FakeFTPServer()
        defer { server.stop() }
        let ftp = client(server)
        try await ftp.connect()
        try await ftp.changeDirectory("/BCDx36HP")
        let notFound = FTPError.unexpectedReply(
            command: "SIZE no-such-file.bin", reply: "550 The system cannot find the file specified. ")
        await #expect(throws: notFound) { try await ftp.size(of: "no-such-file.bin") }
        // The connection is still usable after a failed command.
        #expect(try await ftp.size(of: firmware) == 90464)
        await ftp.close()
    }

    @Test("Downloads a file whole, checked against SIZE")
    func download() async throws {
        let server = try await FakeFTPServer()
        defer { server.stop() }
        let ftp = client(server)
        let target = scratchFile()
        defer { try? FileManager.default.removeItem(at: target) }
        try await ftp.connect()
        try await ftp.changeDirectory("/BCDx36HP")
        #expect(try await ftp.download(firmware, to: target) == 90464)
        await ftp.close()
        #expect(try Data(contentsOf: target) == Data(repeating: 0x5A, count: 90464))
        #expect(server.commands.suffix(4) == ["SIZE \(firmware)", "EPSV", "RETR \(firmware)", "QUIT"])
    }

    @Test("A short download is refused and leaves no file behind")
    func shortDownload() async throws {
        var faults = FakeFTPServer.Faults()
        faults.shortenDownloadBy = 1
        let server = try await FakeFTPServer(faults: faults)
        defer { server.stop() }
        let ftp = client(server)
        let target = scratchFile()
        try await ftp.connect()
        try await ftp.changeDirectory("/BCDx36HP")
        await #expect(throws: FTPError.sizeMismatch(name: firmware, expected: 90464, received: 90463)) {
            try await ftp.download(firmware, to: target)
        }
        await ftp.close()
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
            .filter { $0.hasPrefix(target.lastPathComponent) }
        #expect(leftovers.isEmpty)
    }

    @Test("A server that stops answering times out")
    func timeout() async throws {
        var faults = FakeFTPServer.Faults()
        faults.silentOn = "TYPE I"
        let server = try await FakeFTPServer(faults: faults)
        defer { server.stop() }
        let started = ContinuousClock.now
        await #expect(throws: FTPError.timedOut("TYPE I")) {
            try await client(server, timeout: .milliseconds(300)).connect()
        }
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test("Cancelling a call stops it at once and closes the session")
    func cancel() async throws {
        var faults = FakeFTPServer.Faults()
        faults.delays = ["NLST": 2]
        let server = try await FakeFTPServer(faults: faults)
        defer { server.stop() }
        let ftp = client(server)
        try await ftp.connect()
        try await ftp.changeDirectory("/BCDx36HP")
        let listing = Task { try await ftp.nameList() }
        try await Task.sleep(for: .milliseconds(100))
        let started = ContinuousClock.now
        listing.cancel()
        await #expect(throws: CancellationError.self) { try await listing.value }
        #expect(ContinuousClock.now - started < .milliseconds(500))
        await #expect(throws: FTPError.notConnected) { try await ftp.size(of: firmware) }
    }

    @Test("A dropped control connection is reported as closed")
    func hangUp() async throws {
        var faults = FakeFTPServer.Faults()
        faults.hangUpOn = "CWD /BCDx36HP"
        let server = try await FakeFTPServer(faults: faults)
        defer { server.stop() }
        let ftp = client(server)
        try await ftp.connect()
        await #expect(throws: FTPError.connectionClosed) { try await ftp.changeDirectory("/BCDx36HP") }
        await ftp.close()
    }

    /// FTP answers in order, so most overlaps would survive by luck. This one does not: a SIZE sent
    /// while NLST's data is flowing would read NLST's `226` as its own answer.
    @Test("A call made during a transfer waits for the transfer to finish")
    func oneCommandAtATime() async throws {
        var faults = FakeFTPServer.Faults()
        faults.delays = ["NLST": 0.3]
        let server = try await FakeFTPServer(faults: faults)
        defer { server.stop() }
        let ftp = client(server)
        try await ftp.connect()
        try await ftp.changeDirectory("/BCDx36HP")
        async let names = ftp.nameList()
        try await Task.sleep(for: .milliseconds(50))
        async let size = ftp.size(of: firmware)
        #expect(try await names.count == 348)
        #expect(try await size == 90464)
        await ftp.close()
        #expect(server.commands.suffix(4) == ["EPSV", "NLST", "SIZE \(firmware)", "QUIT"])
    }
}

/// Against the real server. Runs only with MACSDS_LIVE_FTP=1 and the login in UNIDEN_FTP_USER /
/// UNIDEN_FTP_PASS (never committed). Read-only: lists, and downloads one 90 KB file to a temp file.
@Suite("FTP client against ftp.homepatrol.com (live)",
       .enabled(if: ProcessInfo.processInfo.environment["MACSDS_LIVE_FTP"] == "1"))
struct FTPLiveTests {
    @Test("The real server lists, sizes and serves the recorded file unchanged")
    func live() async throws {
        let environment = ProcessInfo.processInfo.environment
        let login = FTPLogin(user: try #require(environment["UNIDEN_FTP_USER"]),
                             password: try #require(environment["UNIDEN_FTP_PASS"]))
        let ftp = FTPClient(host: "ftp.homepatrol.com", login: login)
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("MacSDS-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: target) }
        try await ftp.connect()
        try await ftp.changeDirectory("/BCDx36HP")
        #expect(try await ftp.nameList().contains { $0.hasPrefix("MasterHpdb_") })
        #expect(try await ftp.list().contains { $0.name == "SDS-100-SUB_V1_03_15.firm" && $0.size == 90464 })
        #expect(try await ftp.download("SDS-100-SUB_V1_03_15.firm", to: target) == 90464)
        await ftp.close()
        let hash = SHA256.hash(data: try Data(contentsOf: target)).map { String(format: "%02x", $0) }.joined()
        #expect(hash == "c8fbee4370589ee801ee8bdf97f4476f7cf5d6362add850a13810b0750520909")
        try FirmwareStager.checkSubContainer(target)
    }
}
