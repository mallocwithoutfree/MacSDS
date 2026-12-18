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

    private(set) var phase: Phase = .off
    private(set) var statistics = NetworkAudioSession.Statistics()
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
            }
        }
        do {
            try await session.start()
        } catch {
            if self.session === session { phase = .failed("\(error)") }
        }
    }

    func stop() async {
        guard let session else { return }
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
