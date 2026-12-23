// MacSDS: control Uniden SDS100/SDS200 scanners from macOS. GPL-3.0-or-later.

import AppKit
import SwiftUI

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var scanner: ScannerModel?
    private var isTerminating = false
    private var repliedToTerminate = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating, let scanner else { return .terminateNow }
        isTerminating = true
        // Give active recording finalization, RTSP TEARDOWN and PSI,0 a brief window to finish.
        Task { @MainActor in
            await scanner.disconnect()
            self.finishTermination(sender)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            self.finishTermination(sender)
        }
        return .terminateLater
    }

    private func finishTermination(_ sender: NSApplication) {
        guard !repliedToTerminate else { return }
        repliedToTerminate = true
        sender.reply(toApplicationShouldTerminate: true)
    }
}

@main
struct MacSDSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var library = CardLibrary()
    @State private var scanner = ScannerModel()

    var body: some Scene {
        WindowGroup("MacSDS") {
            ContentView()
                .environment(library)
                .environment(scanner)
                .frame(minWidth: 900, minHeight: 620)
                .onAppear { appDelegate.scanner = scanner }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Open Card Folder…") { library.openFolder() }
                    .keyboardShortcut("o")
            }
        }

        Settings {
            SettingsView()
        }
    }
}
