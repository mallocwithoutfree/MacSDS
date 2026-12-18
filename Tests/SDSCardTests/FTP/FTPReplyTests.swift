import Testing
@testable import SDSCard

@Suite("FTP replies")
struct FTPReplyTests {
    let transcript = FTPTranscript.homepatrol

    @Test("Every line the real server sent groups into the replies it meant")
    func realSession() throws {
        var parser = FTPReplyParser()
        var replies: [FTPReply] = []
        for line in transcript.received(in: transcript.loggedIn) {
            if let reply = try parser.feed(line) { replies.append(reply) }
        }
        #expect(replies.map(\.code) == [
            220, 331, 230, 215, 211, 200, 257, 250,
            229, 150, 226,  // NLST
            229, 125, 226,  // LIST
            213, 213, 550, 550,
            229, 150, 226,  // RETR
            229, 550,  // RETR of a missing file
            227, 125, 226,  // PASV, NLST
            221,
        ])
        let feat = try #require(replies.first { $0.code == 211 })
        #expect(feat.lines.count == 12)
        #expect(feat.lines.contains(" SIZE"))
        #expect(replies.first { $0.code == 213 }?.text == "90464")
        #expect(parser.isIdle)
    }

    @Test("A continuation line with another code does not end a multi-line reply")
    func foreignCodeInsideMultiline() throws {
        var parser = FTPReplyParser()
        #expect(try parser.feed("211-Extended features supported:") == nil)
        #expect(try parser.feed("226 inside, not the end") == nil)
        let reply = try #require(try parser.feed("211 END"))
        #expect(reply.lines.count == 3)
        #expect(reply.code == 211)
    }

    @Test("A bare code with no text is a whole reply")
    func bareCode() throws {
        var parser = FTPReplyParser()
        #expect(try parser.feed("200")?.code == 200)
    }

    @Test("A first line without a three-digit code is refused", arguments: ["Hello", "22 short", "2200 long", "abc def"])
    func malformed(line: String) {
        var parser = FTPReplyParser()
        #expect(throws: FTPError.malformedReply(line)) { try parser.feed(line) }
    }
}
