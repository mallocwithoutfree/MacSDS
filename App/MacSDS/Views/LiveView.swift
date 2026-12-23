import AppKit
import SDSCore
import SwiftUI
import UniformTypeIdentifiers

struct LiveView: View {
    @Bindable var model: ScannerModel

    var body: some View {
        switch model.phase {
        case .connected:
            ConnectedView(model: model)
        case let .connecting(endpoint):
            VStack(spacing: 12) {
                ProgressView()
                Text("Connecting to \(endpoint.title)…").foregroundStyle(.secondary)
                Button("Cancel") { Task { await model.disconnect() } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .disconnected(reason):
            ConnectView(model: model, reason: reason)
        }
    }
}

// MARK: - Connect

private struct ConnectView: View {
    @Bindable var model: ScannerModel
    let reason: String?
    @State private var host = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Connect to a scanner").font(.largeTitle.weight(.semibold))
                if let reason {
                    Banner(tint: .orange, symbol: "exclamationmark.triangle.fill") { Text(reason) }
                }
                Panel(title: "USB", symbol: "cable.connector") {
                    if model.usbScanners.isEmpty {
                        Text("No Uniden scanner on USB. Plug in the scanner and let it finish booting. If it asks for a USB mode, choose Serial, not Mass Storage.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.usbScanners, id: \.path) { port in
                        HStack {
                            Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(Color.accentColor)
                            Text(model.label(for: port))
                            Spacer()
                            Button("Connect") {
                                Task { await model.connect(.usb(path: port.path, label: model.label(for: port))) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    Button("Look Again", systemImage: "arrow.clockwise") { model.refreshPorts() }
                }
                Panel(title: "SDS200 on the network", symbol: "network") {
                    HStack {
                        TextField("Scanner address, e.g. 192.168.1.50", text: $host)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(connectToHost)
                        Button("Connect", action: connectToHost)
                            .buttonStyle(.borderedProminent)
                            .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if !model.recentHosts.isEmpty {
                        HStack {
                            Text("Recent:").foregroundStyle(.secondary)
                            ForEach(model.recentHosts, id: \.self) { recent in
                                Button(recent) { Task { await model.connect(.network(host: recent)) } }
                                    .buttonStyle(.link)
                            }
                        }
                    }
                    Text("The address is under Menu › Settings › Network on the scanner. The network control protocol has no password: use it on your home network only.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            model.refreshPorts()
            if host.isEmpty { host = model.recentHosts.first ?? "" }
        }
        .task {
            // Notice a scanner plugged in while this screen is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                model.refreshPorts()
            }
        }
    }

    private func connectToHost() {
        let address = host.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty else { return }
        Task { await model.connect(.network(host: address)) }
    }
}

// MARK: - Connected

private struct ConnectedView: View {
    @Bindable var model: ScannerModel
    @State private var showKeys = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let error = model.errorMessage {
                        Banner(tint: .red, symbol: "exclamationmark.octagon.fill") {
                            Text(error)
                            Spacer()
                            Button("Dismiss") { model.errorMessage = nil }.buttonStyle(.link)
                        }
                    }
                    DisplayView(status: model.status, lastUpdate: model.lastUpdate)
                    if case let .network(host) = model.endpoint {
                        ListenPanel(audio: model.audio, host: host)
                    }
                    Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                        GridRow {
                            ControlsPanel(model: model)
                            LevelsPanel(model: model)
                        }
                    }
                    DisclosureGroup("Front panel keys", isExpanded: $showKeys) {
                        KeypadView(model: model).padding(.top, 8)
                    }
                    .padding(16)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding(20)
            }
            Divider()
            ActivityLogView(model: model)
                .frame(minHeight: 180, idealHeight: 240)
        }
        .toolbar {
            ToolbarItem {
                Button("Disconnect", systemImage: "xmark.circle") { Task { await model.disconnect() } }
                    .help("Close the connection to the scanner")
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(LinearGradient(colors: [.teal, .blue], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(model.modelName).font(.title.weight(.semibold))
                Text("Firmware \(model.firmware) · \(model.endpoint?.description ?? "")")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.isSending { ProgressView().controlSize(.small) }
        }
    }
}

/// The scanner's display, mirrored from status pushes.
private struct DisplayView: View {
    let status: ScannerStatus?
    let lastUpdate: Date?

    private var isOpen: Bool { status?.property.isAudioOpen == true }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let staleSeconds = lastUpdate.map { max(0, Int(context.date.timeIntervalSince($0))) } ?? 0
            let isStale = lastUpdate != nil && staleSeconds >= 3

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(status?.mode ?? "—").font(.caption.weight(.semibold)).textCase(.uppercase)
                    if let list = status?.monitorList?.name { Text("· \(list)").font(.caption) }
                    Spacer()
                    if isStale {
                        Text("STALE · \(staleSeconds)s")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.orange, in: Capsule())
                            .foregroundStyle(Color.black)
                    }
                    SignalBars(level: status?.property.signal ?? 0)
                    if let rssi = status?.property.rssi { Text("\(rssi) dBm").font(.caption.monospacedDigit()) }
                    Text(isOpen ? "RX" : "IDLE")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(isOpen ? Color.green : Color.white.opacity(0.15), in: Capsule())
                        .foregroundStyle(isOpen ? Color.black : Color.white.opacity(0.7))
                }
                .foregroundStyle(.white.opacity(0.75))

                lineView(status?.system?.name, label: "System", held: status?.system?.isHeld, avoid: status?.system?.avoid)
                lineView(status?.department?.name, label: "Department", held: status?.department?.isHeld,
                         avoid: status?.department?.avoid)
                HStack(alignment: .firstTextBaseline) {
                    Text(status?.channel?.name ?? "Scanning…")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(isOpen ? Color.green : .white)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    if status?.channel?.isHeld == true { Tag(text: "HOLD", color: .yellow) }
                    if let avoid = status?.channel?.avoid, avoid != .off { Tag(text: "AVOID", color: .red) }
                }
                HStack(spacing: 18) {
                    if let id = status?.channel?.talkgroup { Text(id) }
                    if let frequency = status?.channel?.frequency ?? status?.siteFrequency?.frequency { Text(frequency) }
                    if let tone = status?.siteFrequency?.subAudio, tone != "None" { Text(tone) }
                    if let service = status?.channel?.serviceType { Text(service) }
                    if let unit = status?.unitID, isOpen { Text(unit) }
                    Spacer()
                    if let site = status?.site?.name { Text(site).lineLimit(1) }
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.white.opacity(0.8))
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(colors: [Color(white: 0.13), Color(white: 0.07)], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isStale ? Color.orange.opacity(0.7) : (isOpen ? Color.green.opacity(0.6) : Color.white.opacity(0.1)),
                              lineWidth: (isStale || isOpen) ? 2 : 1))
            .animation(.easeOut(duration: 0.2), value: isOpen)
        }
    }

    @ViewBuilder
    private func lineView(_ text: String?, label: String, held: Bool?, avoid: ScannerStatus.AvoidState?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.45))
                .frame(width: 86, alignment: .leading)
            Text(text ?? "—").font(.title3.weight(.medium)).foregroundStyle(.white).lineLimit(1)
            if held == true { Tag(text: "HOLD", color: .yellow) }
            if let avoid, avoid != .off { Tag(text: "AVOID", color: .red) }
        }
    }
}

private struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text).font(.caption2.weight(.bold))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color, in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(.black)
    }
}

private struct SignalBars: View {
    let level: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...5, id: \.self) { bar in
                RoundedRectangle(cornerRadius: 1)
                    .fill(bar <= level ? Color.green : Color.white.opacity(0.2))
                    .frame(width: 4, height: CGFloat(4 + bar * 3))
            }
        }
    }
}

private struct ControlsPanel: View {
    let model: ScannerModel

    var body: some View {
        Panel(title: "Hold and avoid", symbol: "hand.raised") {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                row("System", .system, held: model.status?.system?.isHeld, avoid: model.status?.system?.avoid)
                row("Department", .department, held: model.status?.department?.isHeld,
                    avoid: model.status?.department?.avoid)
                row("Channel", .channel, held: model.status?.channel?.isHeld, avoid: model.status?.channel?.avoid)
            }
        }
        .disabled(model.isSending)
    }

    @ViewBuilder
    private func row(_ title: String, _ level: ScannerModel.Level, held: Bool?, avoid: ScannerStatus.AvoidState?) -> some View {
        let available = model.target(level) != nil
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Button { Task { await model.step(level, forward: false) } } label: { Image(systemName: "chevron.left") }
                .help("Previous \(title.lowercased())")
            Button(held == true ? "Release" : "Hold") { Task { await model.toggleHold(level) } }
                .buttonStyle(.borderedProminent)
                .tint(held == true ? .yellow : .accentColor)
                .frame(minWidth: 80)
            Button { Task { await model.step(level, forward: true) } } label: { Image(systemName: "chevron.right") }
                .help("Next \(title.lowercased())")
            Menu(avoid == nil || avoid == .off ? "Avoid" : "Avoided") {
                Button("Avoid Until Power Off") { Task { await model.avoid(level, .temporary) } }
                Button("Avoid Permanently") { Task { await model.avoid(level, .permanent) } }
                Divider()
                Button("Stop Avoiding") { Task { await model.avoid(level, .stop) } }
                    .disabled(avoid == nil || avoid == .off)
            }
            .fixedSize()
        }
        .disabled(!available)
    }
}

private struct LevelsPanel: View {
    @Bindable var model: ScannerModel

    var body: some View {
        Panel(title: "Scanner speaker", symbol: "speaker.wave.2") {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
                GridRow {
                    Text("Volume").foregroundStyle(.secondary)
                    Slider(value: $model.volume, in: 0...29, step: 1) { editing in
                        if editing { model.isAdjustingLevels = true } else { Task { await model.commitVolume() } }
                    }
                    Text("\(Int(model.volume))").monospacedDigit().frame(width: 24, alignment: .trailing)
                }
                GridRow {
                    Text("Squelch").foregroundStyle(.secondary)
                    Slider(value: $model.squelch, in: 0...19, step: 1) { editing in
                        if editing { model.isAdjustingLevels = true } else { Task { await model.commitSquelch() } }
                    }
                    Text("\(Int(model.squelch))").monospacedDigit().frame(width: 24, alignment: .trailing)
                }
            }
            Text("These set the scanner's own speaker. SDS200 network audio is not affected by the volume knob.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(minWidth: 280)
    }
}

private struct KeypadView: View {
    let model: ScannerModel

    private let rows: [[(String, ScannerKey)]] = [
        [("System", .system), ("Dept", .department), ("Channel", .channel), ("Menu", .menu), ("Func", .function)],
        [("1", .digit1), ("2", .digit2), ("3", .digit3), ("Avoid", .avoid), ("Replay", .replay)],
        [("4", .digit4), ("5", .digit5), ("6", .digit6), ("Zip", .zip), ("Range", .range)],
        [("7", .digit7), ("8", .digit8), ("9", .digit9), ("Light", .backlight), ("◀︎ Knob", .knobLeft)],
        [(". / No", .dot), ("0", .digit0), ("E / Yes", .enter), ("Push", .knobPush), ("Knob ▶︎", .knobRight)],
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row], id: \.0) { title, key in
                            Button(title) { Task { await model.press(key) } }
                                .frame(maxWidth: .infinity)
                                .controlSize(.large)
                        }
                    }
                }
            }
            .frame(maxWidth: 520)
            Text("One press each (`KEY,…,P`). Key codes are from Uniden's SDS100 table; the SDS200 is not listed there, so check a key there before relying on it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(model.isSending)
    }
}

private struct ActivityLogView: View {
    let model: ScannerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Activity", systemImage: "list.bullet.rectangle").font(.headline)
                Text("\(model.hits.count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Export CSV…", action: export).disabled(model.hits.isEmpty)
                Button("Clear") { model.clearLog() }.disabled(model.hits.isEmpty)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            Table(model.hits) {
                TableColumn("Time") { hit in Text(hit.start, format: .dateTime.hour().minute().second()) }
                    .width(min: 70, ideal: 80)
                TableColumn("System", value: \.system)
                TableColumn("Department", value: \.department)
                TableColumn("Channel", value: \.channel)
                TableColumn("ID") { hit in Text(hit.identifier).monospacedDigit() }.width(min: 80, ideal: 110)
                TableColumn("Unit") { hit in Text(hit.unit ?? "") }.width(min: 60, ideal: 90)
                TableColumn("Length") { hit in
                    if hit.end == .distantFuture {
                        Text("live").foregroundStyle(.green)
                    } else {
                        Text(String(format: "%.0f s", hit.duration)).monospacedDigit()
                    }
                }
                .width(min: 50, ideal: 60)
            }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "MacSDS activity.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? model.csv.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// SDS200 network audio: Listen, volume and mute, and how the stream is doing.
private struct ListenPanel: View {
    @Bindable var audio: AudioModel
    let host: String

    var body: some View {
        Panel(title: "Listen on this Mac", symbol: "headphones") {
            HStack(spacing: 14) {
                Button {
                    Task { audio.isOn ? await audio.stop() : await audio.start(host: host) }
                } label: {
                    Label(audio.isStopping ? "Stopping…" : (audio.isOn ? "Stop" : "Listen"),
                          systemImage: audio.isOn ? "stop.fill" : "play.fill")
                        .frame(minWidth: 88)
                }
                .buttonStyle(.borderedProminent)
                .tint(audio.isOn ? .red : .accentColor)
                .controlSize(.large)
                .disabled(audio.isStopping)

                Button { audio.isMuted.toggle() } label: {
                    Image(systemName: audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 20)
                }
                .help(audio.isMuted ? "Unmute" : "Mute")
                Slider(value: $audio.volume, in: 0...1)
                    .frame(maxWidth: 260)
                    .disabled(audio.isMuted)

                Divider().frame(height: 22)

                Button {
                    Task { audio.isRecording ? await audio.stopRecording() : await audio.startRecording() }
                } label: {
                    Label(audio.isRecording ? "Stop Rec" : "Record",
                          systemImage: audio.isRecording ? "stop.circle.fill" : "record.circle")
                        .frame(minWidth: 88)
                }
                .buttonStyle(.bordered)
                .tint(audio.isRecording ? .red : .primary)
                .disabled(!audio.isOn)
                .help(audio.isOn ? (audio.isRecording ? "Stop recording and save M4A file" : "Record audio to an M4A file") : "Start listening to record audio")

                Menu {
                    Button("Reveal Recordings Folder") { AudioModel.revealFolder(AudioModel.currentRecordingsFolder) }
                    Button("Choose Recordings Folder…") { _ = AudioModel.chooseRecordingsFolder() }
                } label: {
                    Image(systemName: "folder")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Recordings folder")

                Spacer()
                status
            }
            if audio.isRecording {
                HStack(spacing: 6) {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    Text("Recording \(formattedDuration(audio.recordingDuration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.red)
                    if let name = audio.recordingURL?.lastPathComponent {
                        Text("· \(name)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if let last = audio.lastRecordingURL {
                HStack(spacing: 6) {
                    Text("Saved \(last.lastPathComponent)").font(.caption).foregroundStyle(.secondary)
                    Button("Reveal in Finder") { audio.revealLastRecording() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            if let error = audio.recordingError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if case .noPackets = audio.phase {
                Text("The scanner accepted the audio session but no sound packets are arriving. The Mac's firewall is the usual cause: allow incoming connections for MacSDS in System Settings › Network › Firewall.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if case let .failed(why) = audio.phase {
                Text(why).font(.caption).foregroundStyle(.red)
            } else if !audio.isOn, audio.isSessionKeptAlive {
                Text("Audio connection kept open to avoid an SDS200 firmware 1.26.01 reconnect bug; Listen resumes instantly.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        let stats = audio.statistics
        switch audio.phase {
        case .off, .failed:
            Text("Off").foregroundStyle(.secondary)
        case .starting:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Starting…") }
        case .playing, .noPackets:
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(stats.bufferedMilliseconds) ms buffered").monospacedDigit()
                Text("\(stats.packetsReceived) packets · \(stats.jitter.lost) lost · \(stats.jitter.underruns) gaps")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}
