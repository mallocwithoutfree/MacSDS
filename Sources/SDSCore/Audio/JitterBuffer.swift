/// G.711 u-law to linear PCM (ITU-T G.711), as a 256-entry table.
public enum MuLaw {
    public static let table: [Int16] = (0...255).map { decode(UInt8($0)) }

    static func decode(_ value: UInt8) -> Int16 {
        let u = ~value
        let sign = u & 0x80
        let exponent = Int((u >> 4) & 0x07)
        let mantissa = Int(u & 0x0F)
        let magnitude = ((mantissa << 3) + 0x84) << exponent - 0x84
        return Int16(sign != 0 ? -magnitude : magnitude)
    }

    /// Decodes a payload to samples from -1 to 1.
    public static func samples(_ payload: [UInt8]) -> [Float] {
        payload.map { Float(table[Int($0)]) / 32768 }
    }
}

/// Smooths network arrival times: holds about `target` samples before playing, puts packets in
/// sequence order, fills a lost packet with silence, drops late and duplicate ones, and plays silence
/// (then buffers again) when it runs dry. Latency is bounded: past `maximum` samples the oldest are
/// dropped back down to `target`.
public struct JitterBuffer: Sendable {
    public struct Statistics: Sendable, Equatable {
        public init() {}
        public var packets = 0
        /// Packets never received; each was played as silence.
        public var lost = 0
        /// Packets that came after a later one had been played, or twice; dropped.
        public var late = 0
        /// Times playback ran dry and had to buffer again.
        public var underruns = 0
        /// Samples dropped because the buffer grew past its maximum.
        public var trimmed = 0
        /// Times the sequence jumped too far to fill (the stream restarted).
        public var resyncs = 0
    }

    public let target: Int
    public let maximum: Int
    /// Gaps longer than this many packets are treated as a restart, not filled with silence.
    public let maximumGap: Int
    public private(set) var statistics = Statistics()
    public private(set) var isPlaying = false

    private var ring: [Float]
    private var readIndex = 0
    private var count = 0
    private var expected: UInt16?

    /// - Parameters: sample counts at 8 kHz. Defaults: 160 ms before playing, at most 500 ms held.
    public init(target: Int = 1280, maximum: Int = 4000, maximumGap: Int = 25) {
        precondition(target > 0 && maximum > target)
        self.target = target
        self.maximum = maximum
        self.maximumGap = maximumGap
        ring = Array(repeating: 0, count: maximum + 8192)
    }

    public var bufferedSamples: Int { count }

    public mutating func push(sequence: UInt16, samples: [Float]) {
        if let expected {
            let delta = Int(Int16(bitPattern: sequence &- expected))
            if delta < 0 {
                statistics.late += 1
                return
            }
            if delta > maximumGap {
                statistics.resyncs += 1
            } else if delta > 0 {
                statistics.lost += delta
                for _ in 0..<delta { write(Array(repeating: 0, count: samples.count)) }
            }
        }
        expected = sequence &+ 1
        statistics.packets += 1
        write(samples)
        if count > maximum {
            let drop = count - target
            readIndex = (readIndex + drop) % ring.count
            count -= drop
            statistics.trimmed += drop
        }
    }

    /// Fills `output` with the next samples, or silence while buffering.
    public mutating func pull(into output: UnsafeMutableBufferPointer<Float>) {
        if !isPlaying {
            if count >= target { isPlaying = true } else {
                output.update(repeating: 0)
                return
            }
        }
        let available = min(output.count, count)
        for i in 0..<available {
            output[i] = ring[(readIndex + i) % ring.count]
        }
        readIndex = (readIndex + available) % ring.count
        count -= available
        if available < output.count {
            for i in available..<output.count { output[i] = 0 }
            isPlaying = false
            statistics.underruns += 1
        }
    }

    /// Convenience for tests.
    public mutating func pull(_ samples: Int) -> [Float] {
        var out = [Float](repeating: 0, count: samples)
        out.withUnsafeMutableBufferPointer { pull(into: $0) }
        return out
    }

    private mutating func write(_ samples: [Float]) {
        var room = ring.count - count
        var input = samples[...]
        if input.count > room {
            // Cannot happen with the trim above unless one packet exceeds the spare space; drop oldest.
            let drop = input.count - room
            readIndex = (readIndex + drop) % ring.count
            count -= drop
            statistics.trimmed += drop
            room += drop
        }
        var writeIndex = (readIndex + count) % ring.count
        while let sample = input.popFirst() {
            ring[writeIndex] = sample
            writeIndex = (writeIndex + 1) % ring.count
        }
        count += samples.count
    }
}
