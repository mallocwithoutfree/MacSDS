import SDSCard
import SwiftUI

/// Every card write passes through this sheet: what will change, then the user's go.
struct ConfirmWriteSheet: View {
    let model: CardModel
    let pending: CardModel.PendingWrite

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol)
                .font(.title2.bold())
            Text(summary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(changes.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(.callout, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .frame(maxHeight: 220)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))

            if let warning {
                Banner(tint: .orange, symbol: "exclamationmark.triangle.fill") {
                    Text(warning).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("The card is backed up and the backup verified before anything is written.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.cancel(pending) }
                    .keyboardShortcut(.cancelAction)
                Button(action: go) { Text(actionTitle) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 540)
    }

    private func go() {
        Task {
            switch pending {
            case let .database(prep): await model.applyDatabase(prep)
            case let .firmware(prep): await model.stageFirmware(prep)
            case let .restore(backup, _): await model.restore(backup)
            }
        }
    }

    private var title: String {
        switch pending {
        case .database: "Update the database"
        case .firmware: "Stage a firmware update"
        case .restore: "Restore a backup"
        }
    }

    private var symbol: String {
        switch pending {
        case .database: "cylinder.split.1x2"
        case .firmware: "cpu"
        case .restore: "clock.arrow.circlepath"
        }
    }

    private var summary: String {
        let current = model.card.map { CardModel.day($0.databaseDateModified) } ?? "?"
        switch pending {
        case let .database(prep):
            return "Database \(current) → \(CardModel.day(prep.result.dateModified)), from \(prep.master). In BCDx36HP/:"
        case let .firmware(prep):
            return prep.steps.joined(separator: ", ") + ". In BCDx36HP/:"
        case let .restore(backup, plan):
            return "Put the card back to the backup from \(CardModel.created(backup)): \(plan.write.count) files written, \(plan.delete.count) deleted, \(plan.unchanged) already match."
        }
    }

    private var changes: [String] {
        switch pending {
        case let .database(prep):
            var lines = prep.plan.changes
            if !prep.result.skipped.isEmpty {
                lines.append("(left out: \(prep.result.skipped.count) systems in places without state records)")
            }
            lines.append("Space: \(prep.plan.bytesNeeded / 1_000_000) MB needed while updating, \(prep.plan.bytesAvailable / 1_000_000) MB free.")
            return lines
        case let .firmware(prep):
            return prep.plan.changes
        case let .restore(_, plan):
            return plan.write.map { "write  \($0)" } + plan.delete.map { "delete \($0)" }
        }
    }

    private var warning: String? {
        switch pending {
        case .database: nil
        case .firmware:
            "Firmware changes the scanner itself, not just the card. Uniden's rollback files go back only to 1.21.00. Charge the battery first, and do not power the scanner off while it installs."
        case .restore:
            "Restoring replaces the card's settings and database with the backup's. Recordings and logs are not touched."
        }
    }

    private var actionTitle: String {
        switch pending {
        case .database: "Back Up and Update"
        case .firmware: "Back Up and Stage"
        case .restore: "Restore"
        }
    }
}

struct FinishedSheet: View {
    let model: CardModel
    let finished: CardModel.Finished

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(finished.title, systemImage: "checkmark.seal.fill")
                .font(.title2.bold())
                .foregroundStyle(.green)
            Text(finished.detail)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                if model.isVolume {
                    Button("Keep Mounted") { model.finished = nil }
                    Button("Eject Card") {
                        model.finished = nil
                        model.eject()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Done") { model.finished = nil }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}
