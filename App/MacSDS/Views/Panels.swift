import SDSCard
import SwiftUI

// MARK: Database

struct DatabasePanel: View {
    let model: CardModel
    let card: ScannerCard

    var body: some View {
        Panel(title: "Database", symbol: "cylinder.split.1x2") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                InfoRow(label: "On the card", value: CardModel.day(card.databaseDateModified))
                switch model.server {
                case let .checked(listing):
                    InfoRow(label: "Newest", value: listing.master?.dateText ?? "none on the server")
                default:
                    InfoRow(label: "Newest", value: "—")
                }
            }
            serverStatus
            HStack {
                Button {
                    Task { await model.prepareDatabaseUpdate() }
                } label: {
                    Label("Update Database…", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.databaseUpdateAvailable || model.busy != nil || model.recovery != nil)
                Spacer()
            }
            Text("Favorites, avoids, settings and firmware are kept. A verified backup is made first.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var serverStatus: some View {
        switch model.server {
        case .notChecked, .checking:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Checking Uniden's server…").font(.callout) }
        case let .failed(message):
            StatusLine(kind: .problem, text: message)
        case .checked:
            if model.databaseUpdateAvailable {
                StatusLine(kind: .attention, text: "A newer database is available.")
            } else {
                StatusLine(kind: .good, text: "The newest on Uniden's server.")
            }
        }
    }
}

// MARK: Firmware

struct FirmwarePanel: View {
    let model: CardModel
    let card: ScannerCard
    @State private var choice: FirmwareFamily?

    var body: some View {
        Panel(title: "Firmware", symbol: "cpu") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    Text("Installed").font(.caption).foregroundStyle(.secondary)
                    Text("Newest").font(.caption).foregroundStyle(.secondary)
                }
                GridRow {
                    Text("MAIN").foregroundStyle(.secondary)
                    Text(card.info.firmwareVersion).monospacedDigit()
                    Text(newest(\.newestMain)).monospacedDigit()
                }
                GridRow {
                    Text("SUB").foregroundStyle(.secondary)
                    Text(card.info.subCPUVersion).monospacedDigit()
                    Text(newest(\.newestSub)).monospacedDigit()
                }
            }

            if let family = model.family {
                status(family)
                HStack {
                    Button {
                        Task { await model.prepareFirmware() }
                    } label: {
                        Label("Stage Update…", systemImage: "square.and.arrow.down.on.square")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(updates.isEmpty || model.busy != nil || model.hasPlaceholderInfo)
                    Spacer()
                }
                Text("Family \(family.description). Only images with a pinned hash are staged.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                confirmFamily
            }
        }
    }

    private var updates: [FirmwareImage] {
        if case let .checked(listing) = model.server { return listing.firmwareUpdates }
        return []
    }

    private func newest(_ path: KeyPath<CardModel.Listing, FirmwareImage?>) -> String {
        guard model.family != nil else { return "confirm family" }
        if case let .checked(listing) = model.server {
            return listing[keyPath: path].map { $0.version.description } ?? "none"
        }
        return "—"
    }

    @ViewBuilder private func status(_ family: FirmwareFamily) -> some View {
        switch model.server {
        case .notChecked, .checking:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Checking Uniden's server…").font(.callout) }
        case let .failed(message):
            StatusLine(kind: .problem, text: message)
        case .checked:
            if updates.isEmpty {
                StatusLine(kind: .good, text: "The newest on Uniden's server.")
            } else {
                StatusLine(kind: .attention, text: "Update available: " + updates.map { "\($0.kind == .main ? "MAIN" : "SUB") \($0.version)" }.joined(separator: " + "))
            }
        }
    }

    private var confirmFamily: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Which version of the \(card.info.model) is this? The card cannot tell, so confirm it once. US units have no letter after the model name on the label.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("Family", selection: $choice) {
                    Text("Choose…").tag(FirmwareFamily?.none)
                    ForEach(FirmwareFamily.candidates(forModel: card.info.model), id: \.self) { family in
                        Text("\(family.name) (\(family.region.rawValue))").tag(Optional(family))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
                Button("Confirm") { if let choice { model.confirm(choice) } }
                    .disabled(choice == nil || model.hasPlaceholderInfo)
            }
        }
    }
}

// MARK: Favorites

struct FavoritesPanel: View {
    let model: CardModel

    var body: some View {
        Panel(title: "Favorites", symbol: "star") {
            if let error = model.favoritesError {
                StatusLine(kind: .problem, text: error)
            } else if let catalog = model.favorites {
                if catalog.lists.isEmpty {
                    Text("No favorites lists on this card.").font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(catalog.lists, id: \.position) { list in
                            HStack(alignment: .firstTextBaseline) {
                                Image(systemName: list.monitor == "On" ? "star.fill" : "star")
                                    .foregroundStyle(list.monitor == "On" ? .yellow : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(list.name)
                                    if let problem = list.problem {
                                        Text(problem).font(.caption).foregroundStyle(.red)
                                    } else if let contents = list.contents {
                                        Text("\(contents.systems) systems · \(contents.departments) departments · \(contents.channels) channels")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if let key = list.quickKey, key != "Off" {
                                    Text("QK \(key)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if !catalog.unlistedFiles.isEmpty {
                    StatusLine(kind: .attention, text: "Files no list names: \(catalog.unlistedFiles.joined(separator: ", "))")
                }
            }
            Text("Read only. Favorites are never changed by a database or firmware update.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Backups

struct BackupsPanel: View {
    let model: CardModel

    var body: some View {
        Panel(title: "Backups", symbol: "clock.arrow.circlepath") {
            if model.backups.isEmpty {
                Text("No backups of this scanner yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.backups.prefix(6), id: \.folder) { backup in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(CardModel.created(backup))
                                Text("Firmware \(backup.info.firmwareVersion) · database \(CardModel.day(backup.info.databaseDateModified)) · \(backup.info.fileCount) files")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore…") { Task { await model.prepareRestore(backup) } }
                                .controlSize(.small)
                                .disabled(model.busy != nil)
                        }
                    }
                    if model.backups.count > 6 {
                        Text("and \(model.backups.count - 6) older").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Button { Task { await model.backUpNow() } } label: { Label("Back Up Now", systemImage: "externaldrive.badge.plus") }
                    .disabled(model.busy != nil)
                Button("Show in Finder") { model.revealBackups() }
                Spacer()
            }
        }
    }
}

// MARK: Activity

struct ActivityPanel: View {
    let model: CardModel

    var body: some View {
        if !model.log.isEmpty {
            Panel(title: "Activity", symbol: "list.bullet.rectangle") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.log) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(line.time, format: .dateTime.hour().minute().second())
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(line.text).font(.callout).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }
}
