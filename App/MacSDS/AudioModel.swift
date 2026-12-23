import AppKit
import Foundation
import Observation
import SDSCore

/// SDS200 network audio, for the live screen. Separate from `ScannerModel`'s control connection:
/// starting, failing or stopping audio never touches control.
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
    private var watcher: Task<Void, Never>?
    private var poller: Task<Void, Never>?

    var isOn: Bool {
        switch phase {
        case .starting, .playing, .noPackets: true
        case .off, .failed: false
        }
    }

    func start(host: String) async {
        await stop()
        let session = NetworkAudioSession(host: host)
        self.session = session
        phase = .starting
        applyVolume()
        watcher = Task { [weak self] in
            for await state in session.states {
                guard let self, self.session === session else { return }
                switch state {
                case .playing: self.phase = .playing
                case .noPackets: self.phase = .noPackets
                case let .stopped(reason): self.phase = reason.map { .failed($0) } ?? .off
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
            if self.session === session { phase = .failed("\(error)") }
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

    func stop() async {
        guard let session else { return }
        if let finished = await session.stopRecording() {
            lastRecordingURL = finished
        }
        isRecording = false
        recordingURL = nil
        self.session = nil
        watcher?.cancel()
        poller?.cancel()
        await session.stop()
        phase = .off
    }

    private func applyVolume() {
        let level = Float(isMuted ? 0 : volume)
        if let session { Task { await session.setVolume(level) } }
    }
}
