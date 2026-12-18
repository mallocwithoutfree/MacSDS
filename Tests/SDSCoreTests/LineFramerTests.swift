import Testing
@testable import SDSCore

@Suite("Line framer")
struct LineFramerTests {
    @Test("A reply split across reads is joined")
    func splitReads() {
        var framer = LineFramer()
        #expect(framer.append(Array("MD".utf8)) == [])
        #expect(framer.pendingByteCount == 2)
        #expect(framer.append(Array("L,SDS100\r".utf8)) == [.line("MDL,SDS100")])
        #expect(framer.pendingByteCount == 0)
    }

    @Test("Several lines in one read come out in order, including an empty line")
    func joinedReads() {
        var framer = LineFramer()
        #expect(framer.append(Array("MDL,SDS100\r\rVER,Version 1.10.00\r".utf8))
            == [.line("MDL,SDS100"), .line(""), .line("VER,Version 1.10.00")])
    }

    @Test("A line feed is not a terminator: it is dropped and counted")
    func strayLineFeed() {
        var framer = LineFramer()
        #expect(framer.append(Array("A\r\nB\nC\r".utf8)) == [.line("A"), .line("BC")])
        #expect(framer.strayLineFeeds == 2)
    }

    @Test("An over-long line is dropped up to its CR and the next line still arrives")
    func overflow() {
        var framer = LineFramer(maximumLineLength: 4)
        #expect(framer.append(Array("ABCD\r".utf8)) == [.line("ABCD")])
        #expect(framer.append(Array("ABCDEFG".utf8)) == [])
        #expect(framer.append(Array("\rOK\r".utf8)) == [.overflow(discardedBytes: 8), .line("OK")])
    }

    @Test("Invalid UTF-8 is replaced, not fatal")
    func invalidUTF8() {
        var framer = LineFramer()
        #expect(framer.append([0x41, 0xFF, 0x42, 0x0D]) == [.line("A\u{FFFD}B")])
    }
}
