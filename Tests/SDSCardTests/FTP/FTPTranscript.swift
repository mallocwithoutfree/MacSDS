import Foundation

/// Locates `Tests/Fixtures` from this source file, so tests need no bundled resources.
enum Fixtures {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // FTP
        .deletingLastPathComponent()  // SDSCardTests
        .deletingLastPathComponent()  // Tests
        .appendingPathComponent("Fixtures")

    static func url(_ path: String) -> URL { root.appendingPathComponent(path) }
}

/// The recorded sessions with Uniden's FTP server (`Tests/Fixtures/ftp/README.md`).
struct FTPTranscript {
    enum Event: Equatable {
        case sent(String)
        case received(String)
        /// A data-connection transfer: listing text, or a download's size.
        case data(command: String, text: String?, bytes: Int?)
    }

    /// One control connection, from open to close.
    let sessions: [[Event]]

    static let homepatrol = try! FTPTranscript(Fixtures.url("ftp/homepatrol-2026-12-16.jsonl"))
    /// The same sessions plus SIZE/MDTM/RETR of a MAIN image and a master database.
    static let downloads = try! FTPTranscript(Fixtures.url("ftp/homepatrol-2026-12-16-downloads.jsonl"))

    init(_ url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        var sessions: [[Event]] = []
        var current: [Event] = []
        for (index, line) in text.split(separator: "\n").enumerated() where index > 0 {
            let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            if let open = object["connection"] as? Bool {
                if open { current = [] } else { sessions.append(current) }
            } else if let direction = object["dir"] as? String, let text = object["line"] as? String {
                current.append(direction == "tx" ? .sent(text) : .received(text))
            } else if let command = object["data"] as? String {
                current.append(.data(command: command, text: object["text"] as? String, bytes: object["bytes"] as? Int))
            }
        }
        self.sessions = sessions
    }

    /// The session that logged in successfully.
    var loggedIn: [Event] { sessions[1] }

    func received(in session: [Event]) -> [String] {
        session.compactMap { if case let .received(line) = $0 { line } else { nil } }
    }

    /// The listing text the server sent for `command` (e.g. `LIST`).
    func listing(_ command: String) -> String? {
        for event in loggedIn {
            if case let .data(recorded, text, _) = event, recorded == command { return text }
        }
        return nil
    }

    /// The replies the server gave to `command`, in the logged-in session: every received line
    /// after it, up to the next sent command or transfer.
    func replyLines(to command: String, in session: [Event]? = nil) -> [String] {
        let events = session ?? loggedIn
        guard let start = events.firstIndex(of: .sent(command)) else { return [] }
        var lines: [String] = []
        for event in events[(start + 1)...] {
            switch event {
            case let .received(line): lines.append(line)
            case .data: continue
            case .sent: return lines
            }
        }
        return lines
    }
}
