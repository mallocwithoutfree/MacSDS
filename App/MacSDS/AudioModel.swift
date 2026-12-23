import AppKit
import Foundation
import Observation
import SDSCore

/// SDS200 network audio, for the live screen. Separate from `ScannerModel`'s control connection:
/// starting, failing or stopping audio never touches control.
///
/// Keeps a single RTSP TCP connection open for the duration of the scanner connection: clicking Stop
/// finalizes any active recording and silences local playback without closing port 554, because
/// SDS200 firmware 1.26.01 kills its RTSP server after the first TCP connection closes (even after
/// a bare `OPTIONS` and a 5-second wait, with FIN or RST). `shutdown()` sends `TEARDOWN` on
/// scanner disconnect or app quit.
@MainActor
@Observable
final class AudioModel {
    enum Phase: Equatable {
        case off
        case starting
        case playing
        case noPackets
        case failed(String)
    }

    static let recordingsFolderKey = "recordingsFolder"

    static var currentRecordingsFolder: URL {
        if let path = UserDefaults.standard.string(forKey: recordingsFolderKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return AudioRecorder.defaultRecordingsFolder()
    }

    static func chooseRecordingsFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose Recordings Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = currentRecordingsFolder
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        UserDefaults.standard.set(url.path, forKey: recordingsFolderKey)
        return url
    }

    static func revealFolder(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    private(set) var phase: Phase = .off
    private(set) var isStopping = false
    private(set) var isSessionKeptAlive = false
    private(set) var statistics = NetworkAudioSession.Statistics()
    private(set) var isRecording = false
    private(set) var recordingURL: URL?
    private(set) var lastRecordingURL: URL?
    private(set) var recordingDuration: TimeInterval = 0
    private(set) var recordingError: String?
    var volume: Double = UserDefaults.standard.object(forKey: "audioVolume") as? Double ?? 0.8 {
        didSet {
            UserDefaults.standard.set(volume, forKey: "audioVolume")
            applyVolume()
        }
    }
    var isMuted = false {
        didSet { applyVolume() }
    }

    private var session: NetworkAudioSession?
    private var sessionHost: String?
    private var stoppingTask: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var poller: Task<Void, Never>?

    var isOn: Bool {
        switch phase {
        case .starting, .playing, .noPackets: true
        case .off, .failed: false
        }
    }

    func start(host: String) async {
        // If we already have a live RTSP session for this host, resume playback locally instead
        // of closing and reopening port 554.
        if let session, sessionHost == host, isSessionKeptAlive {
            applyVolume()
            await session.resumePlayback()
            let state = await session.state
            switch state {
            case .noPackets: phase = .noPackets
            case .playing: phase = .playing
            default: phase = .playing
            }
            return
        }

        await shutdown()
        guard !isStopping, self.session == nil else { return }
        let session = NetworkAudioSession(host: host)
        self.session = session
        self.sessionHost = host
        self.isSessionKeptAlive = false
        phase = .starting
        applyVolume()
        watcher = Task { [weak self] in
            for await state in session.states {
                guard let self, self.session === session else { return }
                switch state {
                case .playing:
                    self.isSessionKeptAlive = true
                    if self.phase != .off { self.phase = .playing }
                case .noPackets:
                    self.isSessionKeptAlive = true
                    if self.phase != .off { self.phase = .noPackets }
                case let .stopped(reason):
                    self.isSessionKeptAlive = false
                    self.session = nil
                    self.sessionHost = nil
                    self.isRecording = false
                    self.recordingURL = nil
                    self.phase = reason.map { .failed(Self.describeFailure($0)) } ?? .off
                case .idle, .starting: break
                }
            }
        }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.session === session else { return }
                self.statistics = await session.statistics
                let active = await session.isRecording
                if self.isRecording && !active {
                    if let url = self.recordingURL, FileManager.default.fileExists(atPath: url.path) {
                        self.lastRecordingURL = url
                    }
                    self.recordingURL = nil
                }
                self.isRecording = active
                self.recordingDuration = await session.recordingDuration
                if let error = await session.recordingError {
                    self.recordingError = error
                }
            }
        }
        do {
            try await session.start()
        } catch {
            if self.session === session {
                self.session = nil
                self.sessionHost = nil
                self.isSessionKeptAlive = false
                phase = .failed(Self.describeFailure("\(error)"))
            }
        }
    }

    func startRecording() async {
        guard let session, isOn else { return }
        recordingError = nil
        let folder = Self.currentRecordingsFolder
        let url = AudioRecorder.makeRecordingURL(in: folder)
        do {
            try await session.startRecording(to: url)
            isRecording = true
            recordingURL = url
            recordingDuration = 0
        } catch {
            recordingError = "Could not start recording: \(error.localizedDescription)"
        }
    }

    func stopRecording() async {
        guard let session else { return }
        if let finished = await session.stopRecording() {
            lastRecordingURL = finished
        }
        isRecording = false
        recordingURL = nil
    }

    func revealLastRecording() {
        if let url = lastRecordingURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            Self.revealFolder(Self.currentRecordingsFolder)
        }
    }

    /// Stops recording and silences local playback without closing the scanner's RTSP socket.
    func stop() async {
        guard let session else { return }
        if isSessionKeptAlive {
            if let finished = await session.pausePlayback() {
                lastRecordingURL = finished
            }
            isRecording = false
            recordingURL = nil
            phase = .off
            return
        }
        await shutdown()
    }

    /// Tears down the RTSP session and closes TCP port 554. Called on scanner disconnect or app quit.
    func shutdown() async {
        if let existing = stoppingTask {
            await existing.value
            return
        }
        guard let session else { return }
        isStopping = true
        isSessionKeptAlive = false
        watcher?.cancel()
        poller?.cancel()
        self.session = nil
        self.sessionHost = nil
        let task = Task { @MainActor in
            if let finished = await session.stopRecording() {
                self.lastRecordingURL = finished
            }
            self.isRecording = false
            self.recordingURL = nil
            await session.stop()
            self.phase = .off
            self.isStopping = false
            self.stoppingTask = nil
        }
        stoppingTask = task
        await task.value
    }

    private func applyVolume() {
        let level = Float(isMuted ? 0 : volume)
        if let session { Task { await session.setVolume(level) } }
    }

    private static func describeFailure(_ raw: String) -> String {
        if raw.contains("Connection refused") || raw.contains("rawValue: 61") {
            return "The scanner's audio server refused the connection. On SDS200 firmware 1.26.01, port 554 stops accepting connections after the first RTSP socket closes — power-cycle the scanner to reset it."
        }
        return raw
    }
}
