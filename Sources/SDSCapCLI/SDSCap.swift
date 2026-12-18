import ArgumentParser
import Foundation
import SDSCore

/// Records scanner sessions for test fixtures. Read-only commands only.
@main
struct SDSCap: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sdscap",
        abstract: "Record SDS100/SDS200 sessions for MacSDS test fixtures.",
        version: SDSCore.version,
        subcommands: [Ports.self, Run.self])
}

struct Ports: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List serial ports; Uniden scanners are marked.")

    @Flag(help: "List every serial port, not only Uniden devices.") var all = false

    func run() {
        let ports = all ? SerialTransport.allPorts() : SerialTransport.scanners()
        if ports.isEmpty { print(all ? "No serial ports." : "No Uniden scanner on USB serial.") }
        for port in ports {
            let ids = port.vendorID.map { String(format: "%04x:%04x", $0, port.productID ?? 0) } ?? "-"
            let model = port.knownModel ?? (port.isUniden ? "Uniden (unknown product)" : "")
            print("\(port.path)\t\(ids)\t\(port.productName ?? "")\t\(model)")
        }
    }
}

/// Fixed, read-only command scripts. Nothing else can be sent.
enum Script: String, ExpressibleByArgument, CaseIterable {
    case identify, status, push, levels, favorites, departments

    var abstract: String {
        switch self {
        case .identify: "MDL, VER"
        case .status: "GSI (one status document)"
        case .push: "PSI,<interval> for --seconds, then PSI,0"
        case .levels: "VOL, SQL (reads only; undocumented, approved by the owner)"
        case .favorites: "GLT,FL (favorites lists)"
        case .departments: "GLT,DEPT,<--index> (departments of one system; index from GSI)"
        }
    }
}

struct Run: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run a read-only script against a scanner and record it.",
        discussion: "Scripts: " + Script.allCases.map { "\($0.rawValue) (\($0.abstract))" }.joined(separator: "; "))

    @Option(help: "Serial port, e.g. /dev/cu.usbmodem5101. Default: the only Uniden port found.")
    var usb: String?
    @Option(help: "SDS200 IP address or host name, to use Ethernet (UDP port 50536) instead of USB.")
    var host: String?
    @Option(help: "Script to run.") var script: Script
    @Option(help: "Capture file to write (JSON Lines).") var out: String
    @Option(help: "Text to replace with <redacted:N> in the file. Repeatable.") var redact: [String] = []
    @Option(help: "push: how long to collect, in seconds.") var seconds: Int = 5
    @Option(help: "push: interval in milliseconds.") var interval: Int = 500
    @Option(help: "departments: the system's Index, as GSI reports it.") var index: UInt32?
    @Flag(help: "Send without asking first.") var yes = false

    func validate() throws {
        if usb != nil, host != nil { throw ValidationError("Use --usb or --host, not both.") }
        if script == .departments, index == nil { throw ValidationError("departments needs --index.") }
    }

    func run() async throws {
        let link: any Transport
        if let host {
            link = UDPTransport(host: host)
            print("Network: \(link.endpoint)")
        } else {
            let port = try choosePort()
            link = SerialTransport(path: port.path, endpoint: "usb://" + (port.knownModel ?? port.productName ?? "unknown"))
            print("Port: \(port.path) (\(port.knownModel ?? port.productName ?? "unknown"))")
        }
        let commands = plannedCommands()
        print("Will send, in order: \(commands.joined(separator: ", "))")
        if !yes {
            print("Send? [y/N] ", terminator: "")
            guard readLine()?.lowercased() == "y" else { throw ExitCode(1) }
        }

        let url = URL(fileURLWithPath: out)
        let recorder = try RecordingTransport(link, recordingTo: url, redactions: redact)
        let activity = Activity()
        let reader = Task {
            for await event in recorder.events { await activity.note(event) }
        }
        try await recorder.open()

        switch script {
        case .identify, .status, .levels, .favorites, .departments:
            for command in commands { try await exchange(command, recorder, activity) }
        case .push:
            try await exchange("PSI,\(interval)", recorder, activity, quiet: .seconds(seconds), maximum: .seconds(seconds))
            try await exchange("PSI,0", recorder, activity)
        }

        await recorder.close()
        await reader.value
        print("Wrote \(url.path)")
    }

    private func plannedCommands() -> [String] {
        switch script {
        case .identify: ["MDL", "VER"]
        case .status: ["GSI"]
        case .push: ["PSI,\(interval)", "PSI,0"]
        case .levels: ["VOL", "SQL"]
        case .favorites: ["GLT,FL"]
        case .departments: ["GLT,DEPT,\(index ?? 0)"]
        }
    }

    private func choosePort() throws -> SerialTransport.Port {
        let scanners = SerialTransport.scanners()
        if let usb {
            return scanners.first { $0.path == usb } ?? SerialTransport.Port(path: usb)
        }
        guard scanners.count == 1 else {
            throw ValidationError(scanners.isEmpty
                ? "No Uniden scanner on USB serial. Is it in Serial Port mode?"
                : "Several scanners found; choose one with --usb.")
        }
        return scanners[0]
    }

    /// Sends one command, then collects until the line has been quiet for `quiet`, or `maximum`.
    private func exchange(_ command: String, _ transport: any Transport, _ activity: Activity,
                          quiet: Duration = .milliseconds(400), maximum: Duration = .seconds(5)) async throws {
        await activity.reset()
        print("> \(command)")
        try await transport.send(command)
        let clock = ContinuousClock(), start = clock.now
        while clock.now - start < maximum {
            try await Task.sleep(for: .milliseconds(50))
            if let last = await activity.lastLine, clock.now - last >= quiet { break }
            if await activity.disconnected { break }
        }
        if await activity.lastLine == nil { print("  (no reply)") }
    }
}

/// Prints what arrives and remembers when the last line came.
actor Activity {
    private(set) var lastLine: ContinuousClock.Instant?
    private(set) var disconnected = false

    func reset() { lastLine = nil }

    func note(_ event: TransportEvent) {
        switch event {
        case let .line(text, datagram):
            lastLine = ContinuousClock().now
            print(datagram.map { "<[\($0)] \(text)" } ?? "< \(text)")
        case let .lineOverflow(dropped): print("! dropped an over-long line (\(dropped) bytes)")
        case .connected: break
        case let .disconnected(reason):
            disconnected = true
            if let reason { print("! disconnected: \(reason)") }
        }
    }
}
