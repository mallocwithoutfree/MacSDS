// MacSDS: control Uniden SDS100/SDS200 scanners from macOS. GPL-3.0-or-later.

import SwiftUI

@main
struct MacSDSApp: App {
    @State private var library = CardLibrary()
    @State private var scanner = ScannerModel()

    var body: some Scene {
        WindowGroup("MacSDS") {
            ContentView()
                .environment(library)
                .environment(scanner)
                .frame(minWidth: 900, minHeight: 620)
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
