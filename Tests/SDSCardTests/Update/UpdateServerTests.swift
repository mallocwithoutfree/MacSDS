import CryptoKit
import Foundation
import Testing
@testable import SDSCard

@Suite("Update server: listing and downloads, against the recorded Uniden server", .serialized)
struct UpdateServerTests {
    let main = "SDS-100_V1_26_01.bin"
    let mainSize = 2_162_688

    func open(_ fake: FakeFTPServer) async throws -> UpdateServer {
        try await UpdateServer.open(FTPClient(host: "127.0.0.1", port: fake.port,
                                              login: FTPLogin(user: "uniden", password: FakeFTPServer.password),
                                              timeout: .seconds(5)))
    }

    func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacSDS-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test("Lists the update folder: newest master and newest MAIN for a family")
    func listing() async throws {
        let fake = try await FakeFTPServer(.downloads)
        defer { fake.stop() }
        let server = try await open(fake)
        let names = try await server.names()
        await server.close()
        #expect(MasterFile.newest(among: names)?.fileName == "MasterHpdb_12_13_2026.gz")
        #expect(FirmwareImage.newest(.main, for: FirmwareFamily.named("SDS-100")!, among: names)?.fileName == main)
        #expect(fake.commands.prefix(5) == ["USER uniden", "PASS \(FakeFTPServer.password)", "TYPE I", "CWD /BCDx36HP", "EPSV"])
    }

    @Test("Fetch downloads a file that is not here yet, size checked against the server")
    func fetchNew() async throws {
        let fake = try await FakeFTPServer(.downloads)
        defer { fake.stop() }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await open(fake)
        let fetched = try await server.fetch(main, into: folder)
        await server.close()
        #expect(fetched.url == folder.appendingPathComponent(main))
        #expect(fetched.size == Int64(mainSize))
        #expect(try Data(contentsOf: fetched.url).count == mainSize)
        #expect(fake.commands.contains("RETR \(main)"))
    }

    @Test("Fetch keeps a local copy of the server's size: no second download")
    func fetchReuses() async throws {
        let fake = try await FakeFTPServer(.downloads)
        defer { fake.stop() }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(repeating: 1, count: mainSize).write(to: folder.appendingPathComponent(main))
        let server = try await open(fake)
        let fetched = try await server.fetch(main, into: folder)
        await server.close()
        #expect(fetched.size == Int64(mainSize))
        #expect(!fake.commands.contains("RETR \(main)"))
    }

    @Test("Fetch replaces a local copy whose size differs from the server's")
    func fetchReplaces() async throws {
        let fake = try await FakeFTPServer(.downloads)
        defer { fake.stop() }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(repeating: 1, count: 100).write(to: folder.appendingPathComponent(main))
        let server = try await open(fake)
        let fetched = try await server.fetch(main, into: folder)
        await server.close()
        #expect(try Data(contentsOf: fetched.url).count == mainSize)
        #expect(fake.commands.contains("RETR \(main)"))
    }

    @Test("A pinned download whose bytes differ is removed and refused")
    func fetchPinned() async throws {
        let fake = try await FakeFTPServer(.downloads)  // serves filler, so the real pin cannot match
        defer { fake.stop() }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await open(fake)
        await #expect(throws: FirmwareError.self) {
            try await server.fetch(main, into: folder, pin: PinnedFirmware.images[main])
        }
        await server.close()
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(main).path))
    }

    @Test("A cached copy of the right size but other bytes is downloaded again (review finding 8)")
    func fetchCachedWrongBytes() async throws {
        let fake = try await FakeFTPServer(.downloads)
        defer { fake.stop() }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let filler = Data(repeating: 0x5A, count: mainSize)  // what the fake serves
        let pin = PinnedImage(size: Int64(mainSize), sha256: SHA256.hash(data: filler).map { String(format: "%02x", $0) }.joined())
        try Data(repeating: 1, count: mainSize).write(to: folder.appendingPathComponent(main))
        let server = try await open(fake)
        let fetched = try await server.fetch(main, into: folder, pin: pin)
        await server.close()
        #expect(try Data(contentsOf: fetched.url) == filler)
        #expect(fake.commands.contains("RETR \(main)"))
    }

    @Test("A master download that does not read as a master is refused and removed")
    func masterMustRead() async throws {
        let fake = try await FakeFTPServer(.downloads)  // serves filler bytes, not gzip
        defer { fake.stop() }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await open(fake)
        let name = "MasterHpdb_12_13_2026.gz"
        await #expect(throws: UpdateError.self) { try await server.fetchMaster(MasterFile(fileName: name)!, into: folder) }
        await server.close()
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path))
    }

    @Test("The real master reads as a master", .enabled(if: LocalMaster.available), .timeLimit(.minutes(2)))
    func realMasterReads() throws {
        let summary = try UpdateServer.checkMaster(LocalMaster.files.last!)
        #expect(summary.recordCount > 500_000)
    }
}

@Suite("Where the Uniden FTP login comes from")
struct UpdateLoginTests {
    @Test("Environment first")
    func environment() throws {
        let login = try UpdateLogin.resolve(environment: ["UNIDEN_FTP_USER": "u", "UNIDEN_FTP_PASS": "p"]) { nil }
        #expect(login == FTPLogin(user: "u", password: "p"))
    }

    @Test("Then the Keychain")
    func keychain() throws {
        let login = try UpdateLogin.resolve(environment: [:]) { FTPLogin(user: "k", password: "q") }
        #expect(login == FTPLogin(user: "k", password: "q"))
    }

    @Test("Half an environment login is an error, not a fallback")
    func halfEnvironment() {
        #expect(throws: UpdateError.noLogin) {
            try UpdateLogin.resolve(environment: ["UNIDEN_FTP_USER": "u"]) { FTPLogin(user: "k", password: "q") }
        }
    }

    @Test("Neither: an error that says how to store it")
    func none() {
        #expect(throws: UpdateError.noLogin) { try UpdateLogin.resolve(environment: [:]) { nil } }
        #expect(UpdateError.noLogin.description.contains("security add-generic-password"))
    }
}
