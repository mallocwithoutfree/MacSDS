import Foundation

/// Remembers server listings for an hour, so checking for updates never hammers Uniden's server
/// (design: "Listings are cached for an hour; no polling"). In memory only: each app or CLI run
/// starts empty. Failed fetches are not remembered.
public actor ListingCache<Value: Sendable> {
    public static var defaultLifetime: TimeInterval { 3600 }

    private let lifetime: TimeInterval
    private let now: @Sendable () -> Date
    private var entries: [String: (value: Value, fetched: Date)] = [:]

    public init(lifetime: TimeInterval = ListingCache.defaultLifetime, now: @escaping @Sendable () -> Date = Date.init) {
        self.lifetime = lifetime
        self.now = now
    }

    /// The value cached under `key` if it is younger than the lifetime; otherwise `fetch`es, keeps and
    /// returns a new one.
    public func value(for key: String, fetch: () async throws -> Value) async throws -> Value {
        if let entry = entries[key], now().timeIntervalSince(entry.fetched) < lifetime {
            return entry.value
        }
        let value = try await fetch()
        entries[key] = (value, now())
        return value
    }
}
