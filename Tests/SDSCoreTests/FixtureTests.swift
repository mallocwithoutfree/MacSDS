import Foundation
import Testing

@Suite("Fixtures")
struct FixtureTests {
    @Test("Every capture fixture exists and is non-empty", arguments: Fixtures.captures)
    func exists(path: String) throws {
        #expect(try !Fixtures.text(path).isEmpty)
    }
}
