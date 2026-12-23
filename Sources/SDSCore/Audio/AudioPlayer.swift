import AVFoundation
import Synchronization

/// Plays 8 kHz mono u-law packets through the default output, via a jitter buffer.
///
/// The engine pulls samples on its render thread; packets are pushed from the RTP receiver's queue.
/// Both sides meet only in the lock-protected jitter buffer. Volume is applied here, in the app:
/// the SDS200's network stream does not follow the scanner's volume knob (measured 2026-12-16).
public final class AudioPlayer: @unchecked Sendable {
    // @unchecked: `engine` and `source` are touched only from start/stop; the buffer and gain are locked.
    public static let sampleRate = 8000.0

    /// What the render thread and the receiver share. A class, so the render block can hold it.
    private final class Shared: Sendable {
        let buffer: Mutex<JitterBuffer>
        let gain = Mutex<Float>(1)
        init(_ jitter: JitterBuffer) { buffer = Mutex(jitter) }
    }

    private let shared: Shared
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?

    public init(jitter: JitterBuffer = JitterBuffer()) {
        shared = Shared(jitter)
    }

    /// 0 (silent) to 1 (full scale) . Can be changed while playing.
    public var volume: Float {
        get { shared.gain.withLock { $0 } }
        set { shared.gain.withLock { $0 = max(0, min(newValue, 1)) } }
    }

    public var statistics: JitterBuffer.Statistics { shared.buffer.withLock { $0.statistics } }
    public var bufferedMilliseconds: Int { shared.buffer.withLock { $0.bufferedSamples } * 1000 / Int(Self.sampleRate) }
    public var isPlaying: Bool { shared.buffer.withLock { $0.isPlaying } }

    public func push(_ packet: RTPPacket) {
        guard packet.payloadType == 0 else { return }
        push(sequence: packet.sequence, samples: MuLaw.samples(packet.payload))
    }

    public func push(sequence: UInt16, samples: [Float]) {
        shared.buffer.withLock { $0.push(sequence: sequence, samples: samples) }
    }

    public func start() throws {
        guard source == nil else { return }
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 1)!
        let node = AVAudioSourceNode(format: format) { [shared] _, _, frameCount, audioBufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let first = buffers.first, let data = first.mData else { return noErr }
            let output = UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                                    count: Int(frameCount))
            shared.buffer.withLock { $0.pull(into: output) }
            let level = shared.gain.withLock { $0 }
            if level != 1 { for i in output.indices { output[i] *= level } }
            return noErr
        }
        engine.attach(node)
        source = node
        do {
            try engine.connectNode(node, to: engine.mainMixerNode, format: format)
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        engine.stop()
        if let source {
            engine.detach(source)
            self.source = nil
        }
    }
}
