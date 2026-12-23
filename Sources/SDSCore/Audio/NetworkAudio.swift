import Foundation

/// SDS200 network audio: RTSP control, RTP receive, and playback, kept apart from the control
/// connection. Nothing here touches `ScannerConnection`, so an audio failure never affects control.
public actor NetworkAudioSession {
    public enum State: Sendable, Equatable {
        case idle
        case starting
        case playing
        /// RTSP is fine but no RTP has arrived for a while: usually the Mac's firewall or the network.
        case noPackets
        case stopped(reason: String?)
    }

    public struct Statistics: Sendable, Equatable {
        public var jitter = JitterBuffer.Statistics()
        public var bufferedMilliseconds = 0
        public var packetsReceived = 0
        public var ignored = 0
        public var lastPacket: Date?

        public init() {}

        init(jitter: JitterBuffer.Statistics, bufferedMilliseconds: Int, packetsReceived: Int, ignored: Int,
             lastPacket: Date?) {
            self.jitter = jitter
            self.bufferedMilliseconds = bufferedMilliseconds
            self.packetsReceived = packetsReceived
            self.ignored = ignored
            self.lastPacket = lastPacket
        }
    }

    public nonisolated let host: String
    public private(set) var state = State.idle
    /// State changes. One consumer. Finishes after `.stopped`.
    public nonisolated let states: AsyncStream<State>
    private let stateContinuation: AsyncStream<State>.Continuation

    private let player = AudioPlayer()
    private let recorder = AudioRecorder()
    private var receiver: RTPReceiver?
    private var rtsp: RTSPClient?
    private var keepAlive: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var desiredVolume: Float = 1.0
    private var isListening = false
    /// How long without RTP counts as "no packets".
    private let silenceLimit: Duration = .seconds(3)
    private let keepAliveInterval: Duration = .seconds(15)

    public init(host: String) {
        self.host = host
        (states, stateContinuation) = AsyncStream.makeStream()
    }

    public var volume: Float {
        get { desiredVolume }
    }

    public func setVolume(_ volume: Float) {
        desiredVolume = max(0, min(volume, 1))
        player.volume = isListening ? desiredVolume : 0
    }

    /// Silences speaker playback and stops any active recording while keeping the RTSP TCP
    /// connection open. Avoids closing and reopening port 554 (which kills the RTSP server on
    /// SDS200 firmware 1.26.01).
    @discardableResult
    public func pausePlayback() -> URL? {
        isListening = false
        player.volume = 0
        return recorder.stop()
    }

    /// Un-silences speaker playback on the already-open RTSP session.
    public func resumePlayback() {
        isListening = true
        player.volume = desiredVolume
    }

    public var statistics: Statistics {
        let counters = receiver?.statistics ?? RTPReceiver.Counters()
        return Statistics(jitter: player.statistics, bufferedMilliseconds: player.bufferedMilliseconds,
                          packetsReceived: counters.packets, ignored: counters.notRTP + counters.wrongSource,
                          lastPacket: counters.lastPacket)
    }

    public var isRecording: Bool { recorder.isRecording }
    public var recordingURL: URL? { recorder.fileURL }
    public var recordingDuration: TimeInterval { recorder.duration }
    public var recordingError: String? { recorder.lastError }

    public func startRecording(to url: URL) throws {
        try recorder.start(writingTo: url)
    }

    @discardableResult
    public func stopRecording() -> URL? {
        recorder.stop()
    }

    public func start() async throws {
        guard state == .idle else { return }
        set(.starting)
        isListening = true
        player.volume = desiredVolume
        let player = self.player
        let recorder = self.recorder
        let receiver = RTPReceiver(source: host) { packet in
            guard packet.payloadType == 0 else { return }
            let samples = MuLaw.samples(packet.payload)
            player.push(sequence: packet.sequence, samples: samples)
            recorder.append(sequence: packet.sequence, samples: samples)
        }
        self.receiver = receiver
        do {
            let port = try receiver.open()
            try player.start()
            let rtsp = RTSPClient(host: host)
            self.rtsp = rtsp
            try await rtsp.start(clientPort: port)
        } catch {
            await shutDown(reason: "\(error)")
            throw error
        }
        set(.playing)
        keepAlive = Task { [weak self, keepAliveInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: keepAliveInterval)
                guard !Task.isCancelled, let self else { return }
                await self.sendKeepAlive()
            }
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                await self.checkPackets()
            }
        }
    }

    public func stop() async {
        await shutDown(reason: nil)
    }

    private func sendKeepAlive() async {
        guard let rtsp else { return }
        do {
            try await rtsp.keepAlive()
        } catch {
            await shutDown(reason: "\(error)")
        }
    }

    private var started = ContinuousClock.now

    private func checkPackets() {
        guard state == .playing || state == .noPackets else { return }
        let last = receiver?.statistics.lastPacket
        let silent: Bool
        if let last {
            silent = Date().timeIntervalSince(last) > Double(silenceLimit.components.seconds)
        } else {
            silent = ContinuousClock.now - started > silenceLimit
        }
        if silent, state == .playing { set(.noPackets) }
        if !silent, state == .noPackets { set(.playing) }
    }

    private func shutDown(reason: String?) async {
        if case .stopped = state { return }
        keepAlive?.cancel()
        watchdog?.cancel()
        isListening = false
        player.volume = 0
        _ = recorder.stop()
        await rtsp?.stop()
        rtsp = nil
        receiver?.close()
        player.stop()
        set(.stopped(reason: reason))
        stateContinuation.finish()
    }

    private func set(_ new: State) {
        if new == .starting { started = .now }
        state = new
        stateContinuation.yield(new)
    }
}
