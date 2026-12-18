import AppKit
import Observation
import SDSCard

/// A scanner card the app can show: a mounted volume with a `BCDx36HP` folder, or a folder the user
/// opened (a copy of a card).
struct CardEntry: Identifiable, Hashable {
    let url: URL
    let isVolume: Bool
    let title: String
    let subtitle: String
    var id: URL { url }
}

/// The scanner cards present: mounted volumes are found on their own (and on every mount and unmount);
/// folders are added with Open Card Folder.
@MainActor @Observable
final class CardLibrary {
    private(set) var volumes: [CardEntry] = []
    private(set) var folders: [CardEntry] = []
    var cards: [CardEntry] { volumes + folders }

    @ObservationIgnored private var models: [URL: CardModel] = [:]
    @ObservationIgnored private var watchers: [Task<Void, Never>] = []

    init() {
        refresh()
        // Development aid: `-OpenCardFolder PATH` opens a card copy at launch.
        if let path = UserDefaults.standard.string(forKey: "OpenCardFolder") {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            folders.append(Self.entry(url, isVolume: false, place: url.lastPathComponent))
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            watchers.append(Task { [weak self] in
                for await _ in center.notifications(named: name).map({ _ in () }) {
                    self?.refresh()
                }
            })
        }
    }

    /// The model for one card, kept while the app runs so its state survives switching cards.
    func model(for entry: CardEntry) -> CardModel {
        if let model = models[entry.url] { return model }
        let model = CardModel(root: entry.url, isVolume: entry.isVolume)
        models[entry.url] = model
        return model
    }

    func refresh() {
        let keys: [URLResourceKey] = [.volumeNameKey]
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                             options: [.skipHiddenVolumes]) ?? []
        volumes = mounted.compactMap { url in
            guard FileManager.default.fileExists(atPath: url.appendingPathComponent("\(ScannerCard.folderName)/scanner.inf").path) else {
                return nil
            }
            let name = (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? url.lastPathComponent
            return Self.entry(url, isVolume: true, place: "Card “\(name)”")
        }
        for url in models.keys where !cards.contains(where: { $0.url == url }) {
            models[url] = nil
        }
    }

    func openFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose a scanner card or a folder holding a copy of one (it contains BCDx36HP)."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.lastPathComponent == ScannerCard.folderName { url.deleteLastPathComponent() }
        guard !cards.contains(where: { $0.url == url }) else { return }
        folders.append(Self.entry(url, isVolume: false, place: url.lastPathComponent))
    }

    func closeFolder(_ entry: CardEntry) {
        folders.removeAll { $0.url == entry.url }
        models[entry.url] = nil
    }

    private static func entry(_ url: URL, isVolume: Bool, place: String) -> CardEntry {
        if let card = try? ScannerCard(at: url) {
            return CardEntry(url: url, isVolume: isVolume, title: card.info.model, subtitle: place)
        }
        return CardEntry(url: url, isVolume: isVolume, title: "Scanner card", subtitle: place)
    }
}
