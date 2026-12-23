import Foundation
import Observation
import SDSCore

/// One row of the activity log: a transmission heard on one channel.
struct Hit: Identifiable, Equatable {
    let id = UUID()
    var start: Date
    var end: Date
    var system: String
    var department: String
    var channel: String
    /// Talkgroup ID or frequency.
    var identifier: String
    var unit: String?

    var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// Where to reach a scanner.
enum ScannerEndpoint: Hashable, Identifiable {
    case usb(path: String, label: String)
    case network(host: String)

    var id: String { description }

    var description: String {
        switch self {
        case let .usb(path, _): "usb://" + (path as NSString).lastPathComponent
        case let .network(host): "udp://\(host)"
        }
    }

    var title: String {
        switch self {
        case let .usb(_, label): label
        case let .network(host): "SDS200 at \(host)"
        }
    }
}

/// The live connection to one scanner. Views observe it; all scanner I/O runs in `ScannerConnection`.
@MainActor
@Observable
final class ScannerModel {
    enum Phase: Equatable {
        case disconnected(reason: String?)
        case connecting(ScannerEndpoint)
        case connected
    }

    private(set) var phase: Phase = .disconnected(reason: nil)
    private(set) var endpoint: ScannerEndpoint?
    private(set) var modelName = ""
    private(set) var firmware = ""
    private(set) var status: ScannerStatus?
    private(set) var lastUpdate: Date?
    private(set) var hits: [Hit] = []
    private(set) var usbScanners: [SerialTransport.Port] = []
    /// The last command that failed, shown until the next one succeeds or it is dismissed.
    var errorMessage: String?
    /// True while a user action is on the wire.
    private(set) var isSending = false

    /// Volume and squelch as the sliders show them; follow the scanner unless the user is dragging.
    var volume: Double = 0
    var squelch: Double = 0
    var isAdjustingLevels = false

    var recentHosts: [String] {
        get { UserDefaults.standard.stringArray(forKey: "recentHosts") ?? [] }
        set { UserDefaults.standard.set(Array(newValue.prefix(5)), forKey: "recentHosts") }
    }

    /// SDS200 network audio. Independent of the control connection.
    let audio = AudioModel()

    private var connection: ScannerConnection?
    private var listener: Task<Void, Never>?
    /// Keeps the status pushes coming (the SDS100 stops them after about three minutes).
    private var pushKeeper = StatusPushKeeper()
    private var keepalive: Task<Void, Never>?
    private static let pushIntervalMS = 500
    private static let maximumHits = 1000

    init() {
        refreshPorts()
    }

    // MARK: Connecting

    func refreshPorts() {
        usbScanners = SerialTransport.scanners()
    }

    func label(for port: SerialTransport.Port) -> String {
        let device = (port.path as NSString).lastPathComponent
        return "\(port.knownModel ?? port.productName ?? "Uniden scanner") (\(device))"
    }

    func connect(_ endpoint: ScannerEndpoint) async {
        await disconnect()
        self.endpoint = endpoint
        phase = .connecting(endpoint)
        errorMessage = nil
        let transport: any Transport
        switch endpoint {
        case let .usb(path, _):
            transport = SerialTransport(path: path)
        case let .network(host):
            transport = UDPTransport(host: host)
            recentHosts = [host] + recentHosts.filter { $0 != host }
        }
        let connection = ScannerConnection(transport: transport)
        self.connection = connection
        do {
            try await connection.open()
            listen(to: connection)
            modelName = try await connection.model()
            firmware = try await connection.firmwareVersion()
            apply(try await connection.status())
            try await connection.startStatusPush(intervalMS: Self.pushIntervalMS)
            guard self.connection === connection else { return }
            // The SDS100 (USB) stops PSI pushes on its own after ~3 min; the SDS200 (UDP) does not
            // need periodic renewals while pushes are already flowing.
            let renewEvery: Duration?
            if case .usb = endpoint {
                renewEvery = .seconds(60)
            } else {
                renewEvery = nil
            }
            pushKeeper = StatusPushKeeper(renewEvery: renewEvery, quietLimit: .seconds(3))
            pushKeeper.requested(at: .now)
            keepPushesComing(from: connection)
            phase = .connected
        } catch {
            guard self.connection === connection else { return }
            await connection.close()
            self.connection = nil
            phase = .disconnected(reason: Self.describe(error, endpoint: endpoint))
        }
    }

    func disconnect() async {
        await audio.shutdown()
        keepalive?.cancel()
        keepalive = nil
        guard let connection else { return }
        self.connection = nil
        try? await connection.stopStatusPush()
        await connection.close()
        listener?.cancel()
        listener = nil
        closeOpenHit()
        phase = .disconnected(reason: nil)
    }

    private func listen(to connection: ScannerConnection) {
        listener?.cancel()
        listener = Task { [weak self] in
            for await event in connection.unsolicited {
                guard let self, self.connection === connection else { return }
                switch event {
                case let .document(reply) where reply.token == "PSI":
                    do {
                        let status = try ScannerStatus(reply)
                        self.pushKeeper.pushed(at: .now)
                        self.apply(status)
                    } catch {
                        self.errorMessage = "Could not parse status update: \(error)"
                    }
                case let .malformed(detail):
                    self.errorMessage = "Malformed scanner data: \(detail)"
                case let .disconnected(reason):
                    self.keepalive?.cancel()
                    self.keepalive = nil
                    self.connection = nil
                    self.closeOpenHit()
                    self.phase = .disconnected(reason: reason ?? "The connection was closed.")
                default:
                    break
                }
            }
        }
    }

    /// Asks for the pushes again on `pushKeeper`'s schedule, and when they stop.
    private func keepPushesComing(from connection: ScannerConnection) {
        keepalive?.cancel()
        keepalive = Task { [weak self] in
            var consecutiveFailures = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.connection === connection, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                guard let reason = self.pushKeeper.due(at: now) else { continue }
                self.pushKeeper.requested(at: now, for: reason)
                do {
                    try await connection.startStatusPush(intervalMS: Self.pushIntervalMS)
                    if consecutiveFailures > 0 {
                        consecutiveFailures = 0
                        if self.errorMessage?.hasPrefix("Status updates stalled:") == true {
                            self.errorMessage = nil
                        }
                    }
                } catch {
                    consecutiveFailures += 1
                    self.errorMessage = "Status updates stalled: \(error)"
                    // Back off when the scanner stops answering so we don't hammer a wedged port.
                    if consecutiveFailures >= 2 {
                        let backoff = min(30, 5 * consecutiveFailures)
                        try? await Task.sleep(for: .seconds(backoff))
                    }
                }
            }
        }
    }

    private static func describe(_ error: Error, endpoint: ScannerEndpoint) -> String {
        if case ScannerError.timeout = error, case .network = endpoint {
            return "No answer from \(endpoint.title). Check the address, the cable, and that the scanner is on. (The network protocol has no handshake: silence is the only sign.)"
        }
        if case ScannerError.timeout = error {
            return "The scanner did not answer. Is it finished booting, and in serial mode (not mass storage)?"
        }
        return "\(error)"
    }

    // MARK: Status

    private func apply(_ new: ScannerStatus) {
        status = new
        lastUpdate = Date()
        if !isAdjustingLevels {
            if let level = new.property.volume { volume = Double(level) }
            if let level = new.property.squelch { squelch = Double(level) }
        }
        log(new)
    }

    /// Builds the activity log: a hit starts when audio opens on a channel and ends when it closes or
    /// the channel changes.
    private func log(_ status: ScannerStatus) {
        let now = Date()
        guard status.property.isAudioOpen == true, let channel = status.channel else {
            closeOpenHit()
            return
        }
        let identifier = channel.talkgroup ?? channel.frequency ?? status.siteFrequency?.frequency ?? ""
        if var current = hits.first, current.end == .distantFuture,
           current.channel == channel.name, current.identifier == identifier,
           current.system == (status.system?.name ?? "") {
            if current.unit == nil { current.unit = status.unitID }
            hits[0] = current
            return
        }
        closeOpenHit()
        hits.insert(Hit(start: now, end: .distantFuture, system: status.system?.name ?? "",
                        department: status.department?.name ?? "", channel: channel.name,
                        identifier: identifier, unit: status.unitID), at: 0)
        if hits.count > Self.maximumHits { hits.removeLast(hits.count - Self.maximumHits) }
    }

    private func closeOpenHit() {
        guard let first = hits.first, first.end == .distantFuture else { return }
        hits[0].end = Date()
    }

    func clearLog() { hits.removeAll() }

    var csv: String {
        let formatter = ISO8601DateFormatter()
        func field(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["Start,End,Seconds,System,Department,Channel,ID,Unit"]
        for hit in hits.reversed() {
            let end = hit.end == .distantFuture ? Date() : hit.end
            lines.append([formatter.string(from: hit.start), formatter.string(from: end),
                          String(format: "%.1f", end.timeIntervalSince(hit.start)),
                          field(hit.system), field(hit.department), field(hit.channel), field(hit.identifier),
                          field(hit.unit ?? "")].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Actions

    enum Level { case system, department, channel }

    /// Hold or release. Hold uses `HLD` (documented); there is no documented release, so release
    /// presses the matching soft key, as the front panel does (and as sdsctl does).
    func toggleHold(_ level: Level) async {
        guard let status else { return }
        switch level {
        case .system:
            guard let system = status.system, let index = system.index else { return }
            await perform { system.isHeld ? try await $0.press(.system) : try await $0.hold(.system(index)) }
        case .department:
            guard let department = status.department, let index = department.index,
                  let systemIndex = status.system?.index else { return }
            await perform {
                department.isHeld ? try await $0.press(.department)
                    : try await $0.hold(.department(index, system: systemIndex))
            }
        case .channel:
            guard let channel = status.channel, let target = channel.target else { return }
            await perform { channel.isHeld ? try await $0.press(.channel) : try await $0.hold(target) }
        }
    }

    func avoid(_ level: Level, _ action: AvoidAction) async {
        guard let target = target(level) else { return }
        await perform { try await $0.avoid(target, action) }
    }

    func step(_ level: Level, forward: Bool) async {
        guard let target = target(level) else { return }
        await perform { forward ? try await $0.next(target) : try await $0.previous(target) }
    }

    func press(_ key: ScannerKey) async {
        await perform { try await $0.press(key) }
    }

    func commitVolume() async {
        let level = Int(volume.rounded())
        await perform { try await $0.setVolume(level) }
        isAdjustingLevels = false
    }

    func commitSquelch() async {
        let level = Int(squelch.rounded())
        await perform { try await $0.setSquelch(level) }
        isAdjustingLevels = false
    }

    func target(_ level: Level) -> ScannerTarget? {
        guard let status else { return nil }
        switch level {
        case .system: return status.system?.index.map { .system($0) }
        case .department:
            guard let index = status.department?.index, let system = status.system?.index else { return nil }
            return .department(index, system: system)
        case .channel: return status.channel?.target
        }
    }

    private func perform(_ action: @escaping (ScannerConnection) async throws -> Void) async {
        guard let connection else { return }
        isSending = true
        defer { isSending = false }
        do {
            try await action(connection)
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }
}
