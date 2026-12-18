import SwiftUI

enum SidebarItem: Hashable {
    case card(URL)
    case live
}

struct ContentView: View {
    @Environment(CardLibrary.self) private var library
    @Environment(ScannerModel.self) private var scanner
    @State private var selection: SidebarItem?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Scanner cards") {
                    if library.cards.isEmpty {
                        Text("Insert a scanner's microSD card, or choose File › Open Card Folder.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    }
                    ForEach(library.cards) { entry in
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.title)
                                Text(entry.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: entry.isVolume ? "sdcard.fill" : "folder.fill")
                                .foregroundStyle(entry.isVolume ? Color.accentColor : .secondary)
                        }
                        .tag(SidebarItem.card(entry.url))
                        .contextMenu {
                            if !entry.isVolume {
                                Button("Close") { library.closeFolder(entry) }
                            }
                        }
                    }
                }
                Section("Scanner") {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Live control")
                            if scanner.phase == .connected {
                                Text("\(scanner.modelName) · \(scanner.endpoint?.description ?? "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(scanner.phase == .connected ? Color.green : .secondary)
                    }
                    .tag(SidebarItem.live)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
            .toolbar {
                ToolbarItem {
                    Button { library.openFolder() } label: { Label("Open Card Folder", systemImage: "folder.badge.plus") }
                        .help("Open a folder holding a copy of a scanner card")
                }
            }
        } detail: {
            switch selection {
            case let .card(url):
                if let entry = library.cards.first(where: { $0.url == url }) {
                    CardView(model: library.model(for: entry))
                        .id(url)
                } else {
                    EmptyStateView(symbol: "sdcard", title: "Card removed", message: "Insert it again, or choose another card.")
                }
            case .live:
                LiveView(model: scanner)
            case nil:
                EmptyStateView(symbol: "sdcard", title: "No card selected",
                               message: "Insert a scanner's microSD card (or put the scanner in USB mass-storage mode), then pick it on the left.")
            }
        }
        .onAppear(perform: selectFirstCard)
        .onChange(of: library.cards) { selectFirstCard() }
    }

    private func selectFirstCard() {
        if case let .card(url) = selection, library.cards.contains(where: { $0.url == url }) { return }
        if selection == .live { return }
        selection = library.cards.first.map { .card($0.url) }
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message).frame(maxWidth: 420)
        }
    }
}
