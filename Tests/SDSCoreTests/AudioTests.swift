import AVFoundation
import Darwin
import Foundation
import Synchronization
import Testing
@testable import SDSCore

/// The recorded RTSP session from the test SDS200 (2026-12-15 night), as (direction, message) pairs.
enum RTSPSession {
    static let path = "rtsp/sds200-fw1.10.07-rtsp-session.txt"

    static func messages() throws -> [(fromScanner: Bool, text: String)] {
        let text = try Fixtures.text(path)
        var out: [(Bool, String)] = []
        for block in text.components(separatedBy: "---").dropFirst() {
            guard let newline = block.firstIndex(of: "\n") else { continue }
            let header = block[..<newline]
            out.append((header.contains("S->C"), String(block[block.index(after: newline)...])))
        }
        return out
    }

    static func responses() throws -> [String] { try messages().filter(\.fromScanner).map(\.text) }
    static func requests() throws -> [String] { try messages().filter { !$0.fromScanner }.map(\.text) }
}

/// Answers each RTSP request with the recorded response to the same method (CSeq rewritten).
final class RecordedRTSPServer: ByteStream, @unchecked Sendable {
    let incoming: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var requestLog: [String] = []
    private let answers: [String: String]
    private let override: [String: String]

    /// `override`: method -> full response text to send instead (CSeq still rewritten).
    init(override: [String: String] = [:]) throws {
        var answers: [String: String] = [:]
        let messages = try RTSPSession.messages()
        for (index, message) in messages.enumerated() where !message.fromScanner {
            let method = String(message.text.prefix(while: { $0 != " " }))
            if answers[method] == nil, index + 1 < messages.count, messages[index + 1].fromScanner {
                answers[method] = messages[index + 1].text
            }
        }
        self.answers = answers
        self.override = override
        (incoming, continuation) = AsyncStream.makeStream()
    }

    var requests: [String] { lock.withLock { requestLog } }

    func open() async throws {}

    func send(_ data: Data) async throws {
        let request = String(decoding: data, as: UTF8.self)
        lock.withLock { requestLog.append(request) }
        let method = String(request.prefix(while: { $0 != " " }))
        guard let cseq = request.components(separatedBy: "\r\n").first(where: { $0.hasPrefix("CSeq: ") })?.dropFirst(6),
              var answer = override[method] ?? answers[method]
        else { return }
        if answer.isEmpty { return }  // stay silent
        answer = answer.replacingOccurrences(of: #"(?m)^CSeq: \d+"#, with: "CSeq: \(cseq)", options: .regularExpression)
        continuation.yield(Data(answer.utf8))
    }

    func close() async { continuation.finish() }
}

@Suite("RTSP", .timeLimit(.minutes(1)))
struct RTSPTests {
    @Test("Every response in the recorded session parses, also when fed one byte at a time")
    func parseRecorded() throws {
        let responses = try RTSPSession.responses()
        #expect(responses.count == 24)
        var whole = RTSPResponseParser()
        let parsed = try whole.append(Data(responses.joined().utf8))
        #expect(parsed.count == 24)
        #expect(parsed.allSatisfy { $0.status == 200 })

        var trickle = RTSPResponseParser()
        var trickled: [RTSPResponse] = []
        for byte in Data(responses.joined().utf8) { trickled += try trickle.append(Data([byte])) }
        #expect(trickled == parsed)

        let describe = parsed[1]
        #expect(describe["content-base"] == "rtsp://192.168.3.1/au:scanner.au/")
        #expect(describe.body.contains("m=audio 0 RTP/AVP 0"))
        #expect(RTSPClient.control(in: describe.body) == "trackID=1")
        let setup = parsed[2]
        #expect(setup["Session"] == "2295310000")
        #expect(RTSPClient.parameter("server_port", in: setup["Transport"] ?? "") == "56004")
        #expect(RTSPClient.parameter("ssrc", in: setup["Transport"] ?? "") == "794435802")
    }

    @Test("Header names match without case (Uniden's docs spell it Cseq)")
    func headerCase() throws {
        var parser = RTSPResponseParser()
        let response = try parser.append(Data("RTSP/1.0 200 OK\r\nCseq: 7\r\n\r\n".utf8)).first
        #expect(response?["CSeq"] == "7")
    }

    @Test("A session against the recorded replies sends what the scanner expects")
    func session() async throws {
        let server = try RecordedRTSPServer()
        let client = RTSPClient(host: "192.168.3.1", stream: server)
        try await client.start(clientPort: 40000)
        #expect(await client.session == "2295310000")
        #expect(await client.serverPort == 56004)
        #expect(await client.ssrc == 794_435_802)
        try await client.keepAlive()
        await client.stop()

        let lines = server.requests.map { $0.components(separatedBy: "\r\n") }
        #expect(lines.map { $0[0] } == [
            "OPTIONS rtsp://192.168.3.1/au:scanner.au RTSP/1.0",
            "DESCRIBE rtsp://192.168.3.1/au:scanner.au RTSP/1.0",
            "SETUP rtsp://192.168.3.1/au:scanner.au/trackID=1 RTSP/1.0",
            "PLAY rtsp://192.168.3.1/au:scanner.au/ RTSP/1.0",
            "GET_PARAMETER rtsp://192.168.3.1/au:scanner.au/ RTSP/1.0",
            "TEARDOWN rtsp://192.168.3.1/au:scanner.au/ RTSP/1.0",
        ])
        #expect(lines[1].contains("Accept: application/sdp"))
        #expect(lines[2].contains("Transport: RTP/AVP;unicast;client_port=40000"))
        #expect(!lines[2].contains { $0.hasPrefix("Session:") })
        for request in lines[3...] { #expect(request.contains("Session: 2295310000")) }
        #expect(lines.map { $0[1] } == (1...6).map { "CSeq: \($0)" })
    }

    @Test("A refusal is reported with its status")
    func refusal() async throws {
        let server = try RecordedRTSPServer(override: [
            "SETUP": "RTSP/1.0 461 Unsupported Transport\r\nCSeq: 0\r\nContent-Length: 0\r\n\r\n",
        ])
        let client = RTSPClient(host: "192.168.3.1", stream: server)
        await #expect(throws: RTSPError.status(method: "SETUP", code: 461, reason: "Unsupported Transport")) {
            try await client.start(clientPort: 40000)
        }
    }

    @Test("Silence from the server times out")
    func silent() async throws {
        let server = try RecordedRTSPServer(override: ["DESCRIBE": ""])
        let client = RTSPClient(host: "192.168.3.1", stream: server, timeout: .milliseconds(150))
        await #expect(throws: RTSPError.timeout(method: "DESCRIBE")) { try await client.start(clientPort: 40000) }
    }
}

@Suite("RTP, mu-law and the jitter buffer")
struct RTPTests {
    /// The first packet header of the 2026-12-16 recording, with 320 bytes of u-law silence.
    static let recordedHeader: [UInt8] = [0x80, 0x00, 0x8B, 0xCD, 0x6A, 0x1E, 0xF8, 0x1B, 0x26, 0x1E, 0x52, 0x5F]

    @Test("A recorded packet header parses")
    func parse() throws {
        let packet = try #require(RTPPacket(Self.recordedHeader + Array(repeating: 0xFF, count: 320)))
        #expect(packet.payloadType == 0)
        #expect(!packet.marker)
        #expect(packet.sequence == 0x8BCD)
        #expect(packet.timestamp == 0x6A1E_F81B)
        #expect(packet.ssrc == 639_521_375)
        #expect(packet.payload.count == 320)
    }

    @Test("CSRCs, extension and padding are skipped; bad packets are refused")
    func headerVariants() throws {
        var bytes: [UInt8] = [0xB1, 0x80, 0, 1, 0, 0, 0, 0, 0, 0, 0, 9]  // padding, extension, 1 CSRC, marker
        bytes += [1, 2, 3, 4]                // CSRC
        bytes += [0xBE, 0xDE, 0, 1, 9, 9, 9, 9]  // extension, one word
        bytes += [0x11, 0x22, 0, 2]          // payload 0x11 0x22, then 2 bytes of padding
        let packet = try #require(RTPPacket(bytes))
        #expect(packet.marker)
        #expect(packet.payload == [0x11, 0x22])
        #expect(RTPPacket([0x40] + Array(repeating: 0, count: 20)) == nil)  // version 1
        #expect(RTPPacket([0x80, 0, 0]) == nil)
    }

    @Test("Mu-law decodes to the G.711 values")
    func muLaw() {
        #expect(MuLaw.table[0xFF] == 0)
        #expect(MuLaw.table[0x7F] == 0)
        #expect(MuLaw.table[0x00] == -32124)
        #expect(MuLaw.table[0x80] == 32124)
        #expect(MuLaw.table[0xFE] == 8)
        // Within each half, larger codes are quieter.
        for code in 0x80..<0xFF { #expect(MuLaw.table[code] > MuLaw.table[code + 1]) }
    }

    private func packet(_ value: Float) -> [Float] { Array(repeating: value, count: 320) }

    @Test("Buffers to the target before playing, then plays in order")
    func prebuffer() {
        var jitter = JitterBuffer(target: 1280, maximum: 4000)
        for seq in 0..<3 { jitter.push(sequence: UInt16(seq), samples: packet(Float(seq + 1))) }
        #expect(jitter.pull(320).allSatisfy { $0 == 0 })
        #expect(!jitter.isPlaying)
        jitter.push(sequence: 3, samples: packet(4))
        #expect(jitter.pull(320) == packet(1))
        #expect(jitter.isPlaying)
        #expect(jitter.pull(320) == packet(2))
    }

    @Test("A lost packet becomes silence; a late or duplicate one is dropped")
    func lossAndLate() {
        var jitter = JitterBuffer(target: 320, maximum: 4000)
        jitter.push(sequence: 10, samples: packet(1))
        jitter.push(sequence: 12, samples: packet(3))
        jitter.push(sequence: 11, samples: packet(2))  // late
        jitter.push(sequence: 12, samples: packet(3))  // duplicate
        #expect(jitter.statistics.lost == 1)
        #expect(jitter.statistics.late == 2)
        #expect(jitter.pull(320) == packet(1))
        #expect(jitter.pull(320) == packet(0))
        #expect(jitter.pull(320) == packet(3))
    }

    @Test("Running dry plays silence and buffers again")
    func underrun() {
        var jitter = JitterBuffer(target: 320, maximum: 4000)
        jitter.push(sequence: 0, samples: packet(1))
        _ = jitter.pull(320)
        let dry = jitter.pull(100)
        #expect(dry.allSatisfy { $0 == 0 })
        #expect(jitter.statistics.underruns == 1)
        #expect(!jitter.isPlaying)
    }

    @Test("The buffer never holds more than its maximum")
    func trim() {
        var jitter = JitterBuffer(target: 640, maximum: 1600)
        for seq in 0..<10 { jitter.push(sequence: UInt16(seq), samples: packet(Float(seq))) }
        #expect(jitter.bufferedSamples <= 1600)
        #expect(jitter.statistics.trimmed > 0)
        #expect(jitter.pull(320) != packet(0))  // the oldest went
    }

    @Test("Sequence numbers wrap without counting a loss; a big jump resyncs")
    func wrapAndJump() {
        var jitter = JitterBuffer(target: 320, maximum: 4000)
        jitter.push(sequence: 65534, samples: packet(1))
        jitter.push(sequence: 65535, samples: packet(1))
        jitter.push(sequence: 0, samples: packet(1))
        jitter.push(sequence: 1, samples: packet(1))
        #expect(jitter.statistics.lost == 0 && jitter.statistics.late == 0)
        jitter.push(sequence: 5000, samples: packet(1))
        #expect(jitter.statistics.resyncs == 1)
        #expect(jitter.statistics.lost == 0)
    }

    @Test("The receiver gets packets on its port over loopback and ignores other sources", .timeLimit(.minutes(1)))
    func receiver() async throws {
        let got = Mutex<[UInt16]>([])
        let receiver = RTPReceiver(source: "127.0.0.1") { packet in got.withLock { $0.append(packet.sequence) } }
        let port = try receiver.open()
        defer { receiver.close() }
        #expect(port > 0)

        let sender = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        defer { close(sender) }
        var to = sockaddr_in()
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = port.bigEndian
        to.sin_addr.s_addr = inet_addr("127.0.0.1")
        for seq in 0..<5 {
            var bytes = Self.recordedHeader + Array(repeating: 0xFF, count: 320)
            bytes[2] = 0
            bytes[3] = UInt8(seq)
            _ = withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(sender, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        _ = withUnsafePointer(to: &to) {  // not RTP
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(sender, [UInt8](repeating: 0, count: 4), 4, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        for _ in 0..<100 where got.withLock({ $0.count }) < 5 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(got.withLock { $0 } == [0, 1, 2, 3, 4])
        #expect(receiver.statistics.notRTP == 1)

        // A receiver expecting another address drops them.
        let picky = RTPReceiver(source: "192.0.2.1") { _ in Issue.record("packet from the wrong source") }
        let pickyPort = try picky.open()
        defer { picky.close() }
        to.sin_port = pickyPort.bigEndian
        var bytes = Self.recordedHeader + [0xFF]
        _ = withUnsafePointer(to: &to) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(sender, &bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(picky.statistics.wrongSource == 1)
    }

    /// A 5-minute recording (local only, `LocalData/audio`): every packet parses and the jitter
    /// buffer sees no loss. Skipped where the recording is absent.
    @Test("The recorded RTP stream: 7,499 packets, nothing lost", .enabled(if: RTPTests.recording != nil))
    func recordedStream() throws {
        let url = try #require(Self.recording)
        var jitter = JitterBuffer()
        var count = 0
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let hex = object["hex"] as? String else { continue }
            var bytes: [UInt8] = []
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                bytes.append(UInt8(hex[index..<next], radix: 16)!)
                index = next
            }
            let packet = try #require(RTPPacket(bytes))
            #expect(packet.payloadType == 0 && packet.payload.count == 320)
            jitter.push(sequence: packet.sequence, samples: MuLaw.samples(packet.payload))
            _ = jitter.pull(320)
            count += 1
        }
        #expect(count == 7499)
        #expect(jitter.statistics.lost == 0 && jitter.statistics.late == 0 && jitter.statistics.resyncs == 0)
    }

    static let recording: URL? = {
        let url = Fixtures.root.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LocalData/audio/sds200-2026-12-16-home/rtp.jsonl")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }()
}

@Suite("AudioRecorder", .timeLimit(.minutes(1)))
struct AudioRecorderTests {
    @Test("Records 8 kHz mono samples to a readable M4A file")
    func writesM4A() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacSDS-AudioRecorderTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let url = AudioRecorder.makeRecordingURL(in: tempDir)
        #expect(url.pathExtension == "m4a")
        #expect(url.lastPathComponent.hasPrefix("MacSDS-"))

        let recorder = AudioRecorder()
        #expect(!recorder.isRecording)
        try recorder.start(writingTo: url)
        #expect(recorder.isRecording)

        // 10 packets of 320 samples (40 ms each = 0.4 s total) of a 1 kHz tone
        let sampleRate = AudioRecorder.sampleRate
        let tone: [Float] = (0..<320).map { Float(sin(2.0 * .pi * 1000.0 * Double($0) / sampleRate)) * 0.5 }
        for seq in 0..<10 {
            recorder.append(sequence: UInt16(seq), samples: tone)
        }

        let finished = recorder.stop()
        #expect(finished == url)
        #expect(!recorder.isRecording)
        #expect(recorder.lastError == nil)
        #expect(recorder.framesWritten == 3200)
        #expect(recorder.stop() == nil)

        let file = try AVAudioFile(forReading: url)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.length >= 3200)
    }

    @Test("Skips late/duplicate packets and fills small gaps with silence")
    func gapFillAndDedupe() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacSDS-AudioRecorderGapTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let url = AudioRecorder.makeRecordingURL(in: tempDir)
        let recorder = AudioRecorder()
        try recorder.start(writingTo: url)

        let packet = [Float](repeating: 0.1, count: 320)
        recorder.append(sequence: 10, samples: packet)  // 320
        recorder.append(sequence: 12, samples: packet)  // +320 silence + 320 = 960
        recorder.append(sequence: 11, samples: packet)  // late, dropped
        recorder.append(sequence: 12, samples: packet)  // duplicate, dropped
        recorder.stop()

        #expect(recorder.lastError == nil)
        #expect(recorder.framesWritten == 960)
    }

    @Test("Deletes empty recording file when no audio frames were written")
    func deletesEmptyFile() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacSDS-AudioRecorderEmptyTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let url = AudioRecorder.makeRecordingURL(in: tempDir)
        let recorder = AudioRecorder()
        try recorder.start(writingTo: url)
        #expect(FileManager.default.fileExists(atPath: url.path))

        let finished = recorder.stop()
        #expect(finished == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
