import Foundation
import Synchronization
import Testing
@testable import SDSCard

@Suite("Listing cache")
struct ListingCacheTests {
    /// A clock the test moves by hand.
    final class Clock: Sendable {
        let now = Mutex(Date(timeIntervalSince1970: 1_797_400_000))
        func advance(_ seconds: TimeInterval) { now.withLock { $0 += seconds } }
    }

    /// Counts fetches and returns the count, so a test can tell a cached value from a new one.
    final class Fetches: Sendable {
        let count = Mutex(0)
        func fetch() -> [String] { ["listing \(count.withLock { $0 += 1; return $0 })"] }
    }

    struct Offline: Error {}

    @Test("Within an hour the server is not asked again; after an hour it is")
    func lifetime() async throws {
        let clock = Clock()
        let fetches = Fetches()
        let cache = ListingCache<[String]>(now: { clock.now.withLock { $0 } })
        #expect(try await cache.value(for: "/BCDx36HP") { fetches.fetch() } == ["listing 1"])
        clock.advance(3599)
        #expect(try await cache.value(for: "/BCDx36HP") { fetches.fetch() } == ["listing 1"])
        clock.advance(1)
        #expect(try await cache.value(for: "/BCDx36HP") { fetches.fetch() } == ["listing 2"])
    }

    @Test("Each directory is cached on its own")
    func perKey() async throws {
        let fetches = Fetches()
        let cache = ListingCache<[String]>()
        #expect(try await cache.value(for: "/BCDx36HP") { fetches.fetch() } == ["listing 1"])
        #expect(try await cache.value(for: "/BCDx36HP/archive") { fetches.fetch() } == ["listing 2"])
    }

    @Test("A failed fetch is not remembered")
    func failure() async throws {
        let fetches = Fetches()
        let cache = ListingCache<[String]>()
        await #expect(throws: Offline.self) { try await cache.value(for: "/BCDx36HP") { throw Offline() } }
        #expect(try await cache.value(for: "/BCDx36HP") { fetches.fetch() } == ["listing 1"])
    }
}
