import AVFoundation
import Foundation
import Synchronization

/// Records decoded 8 kHz mono PCM samples to an M4A (AAC) file on a private serial queue, so file
/// I/O never blocks the RTP receiver or audio render thread.
public final class AudioRecorder: @unchecked Sendable {
    // @unchecked: all AVAudioFile and sequence state is touched only on `queue`; `state` is locked.
    public static let sampleRate = AudioPlayer.sampleRate

    private struct State: Sendable {
        var fileURL: URL?
        var framesWritten: Int64 = 0
        var lastError: String?
    }

    private let queue = DispatchQueue(label: "MacSDS.AudioRecorder", qos: .utility)
    private let state = Mutex(State())
    private var file: AVAudioFile?
    private var format: AVAudioFormat?
    private var expectedSequence: UInt16?
    private let maximumGap = 25

    public init() {}

    public var isRecording: Bool { state.withLock { $0.fileURL != nil } }
    public var fileURL: URL? { state.withLock { $0.fileURL } }
    public var framesWritten: Int64 { state.withLock { $0.framesWritten } }
    public var duration: TimeInterval { Double(framesWritten) / Self.sampleRate }
    public var lastError: String? { state.withLock { $0.lastError } }

    /// The default folder for recordings: `~/Documents/MacSDS/Recordings`.
    public static func defaultRecordingsFolder() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
        return docs.appendingPathComponent("MacSDS/Recordings", isDirectory: true)
    }

    /// Generates a timestamped `.m4a` filename in `folder`.
    public static func makeRecordingURL(in folder: URL, date: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return folder.appendingPathComponent("MacSDS-\(formatter.string(from: date)).m4a")
    }

    /// Starts writing a new M4A/AAC file at `url`. Stops any active recording first.
    public func start(writingTo url: URL) throws {
        _ = stop()
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        guard let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                            sampleRate: Self.sampleRate,
                                            channels: 1,
                                            interleaved: false) else {
            throw NSError(domain: "MacSDS.AudioRecorder", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Could not create PCM audio format."])
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]

        let audioFile = try AVAudioFile(forWriting: url,
                                        settings: settings,
                                        commonFormat: .pcmFormatFloat32,
                                        interleaved: false)

        queue.sync {
            self.file = audioFile
            self.format = pcmFormat
            self.expectedSequence = nil
            self.state.withLock {
                $0.fileURL = url
                $0.framesWritten = 0
                $0.lastError = nil
            }
        }
    }

    /// Appends one decoded RTP packet's samples. Drops late/duplicate packets and fills small gaps
    /// with silence so elapsed time stays aligned with the stream.
    public func append(sequence: UInt16, samples: [Float]) {
        guard isRecording, !samples.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, self.file != nil else { return }
            if let expected = self.expectedSequence {
                let delta = Int(Int16(bitPattern: sequence &- expected))
                if delta < 0 { return }  // late or duplicate
                if delta > 0, delta <= self.maximumGap {
                    let silence = [Float](repeating: 0, count: samples.count)
                    for _ in 0..<delta { self.writeBuffer(silence) }
                }
            }
            self.expectedSequence = sequence &+ 1
            self.writeBuffer(samples)
        }
    }

    /// Stops recording, finalizes the M4A file, and returns its URL (or nil if not recording).
    /// Deletes the file and returns nil when no frames were written.
    @discardableResult
    public func stop() -> URL? {
        queue.sync {
            let (finished, frames) = state.withLock { current -> (URL?, Int64) in
                let url = current.fileURL
                let count = current.framesWritten
                current.fileURL = nil
                return (url, count)
            }
            file = nil
            format = nil
            expectedSequence = nil
            guard let finished else { return nil }
            if frames == 0 {
                try? FileManager.default.removeItem(at: finished)
                return nil
            }
            return finished
        }
    }

    private func writeBuffer(_ samples: [Float]) {
        guard let file, let format else { return }
        let count = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = count
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                channel.update(from: base, count: samples.count)
            }
        }
        do {
            try file.write(from: buffer)
            state.withLock { $0.framesWritten += Int64(samples.count) }
        } catch {
            state.withLock { $0.lastError = error.localizedDescription }
        }
    }
}
