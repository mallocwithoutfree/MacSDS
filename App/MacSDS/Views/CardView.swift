import SDSCard
import SwiftUI

struct CardView: View {
    @Bindable var model: CardModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let card = model.card {
                    CardHeader(model: model, card: card)
                    banners
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 16, alignment: .top),
                                        GridItem(.flexible(), spacing: 16, alignment: .top)],
                              alignment: .leading, spacing: 16) {
                        DatabasePanel(model: model, card: card)
                        FirmwarePanel(model: model, card: card)
                        FavoritesPanel(model: model)
                        BackupsPanel(model: model)
                    }
                    ActivityPanel(model: model)
                } else {
                    banners
                    EmptyStateView(symbol: "exclamationmark.triangle", title: "Not readable as a scanner card",
                                   message: model.loadError ?? "")
                        .frame(minHeight: 300)
                }
            }
            .padding(20)
        }
        .navigationTitle(model.card?.info.model ?? "Scanner card")
        .navigationSubtitle(model.isVolume ? "microSD card" : model.root.path)
        .toolbar {
            ToolbarItemGroup {
                Button { model.reload(); Task { await model.checkServer() } } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Read the card again and check Uniden's server")
                if model.isVolume {
                    Button { model.eject() } label: { Label("Eject", systemImage: "eject") }
                        .help("Eject the card")
                        .disabled(model.busy != nil)
                }
            }
        }
        .task {
            if case .notChecked = model.server { await model.checkServer() }
        }
        .sheet(item: $model.pending) { pending in
            ConfirmWriteSheet(model: model, pending: pending)
        }
        .sheet(item: $model.finished) { finished in
            FinishedSheet(model: model, finished: finished)
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil },
                                                           set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder private var banners: some View {
        if let busy = model.busy {
            Banner(tint: .accentColor, symbol: nil) {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(busy)
                }
            }
        }
        if let recovery = model.recovery {
            Banner(tint: .orange, symbol: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("An earlier database update was interrupted").bold()
                        Text("Recovering: \(CardModel.describe(recovery))").font(.callout)
                    }
                    Spacer()
                    Button("Recover") { Task { await model.recover() } }
                        .disabled(model.busy != nil)
                }
            }
        }
        if model.hasPlaceholderInfo {
            Banner(tint: .orange, symbol: "exclamationmark.triangle.fill") {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The scanner left placeholder values in scanner.inf").bold()
                    Text("Put the card in the scanner and boot it normally once; it writes the real serial number and SUB version back. Until then firmware cannot be staged.")
                        .font(.callout)
                }
            }
        }
    }
}

// MARK: Header

private struct CardHeader: View {
    let model: CardModel
    let card: ScannerCard

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [.accentColor.opacity(0.85), .accentColor.opacity(0.55)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: card.info.model == "SDS100" ? "flipphone" : "antenna.radiowaves.left.and.right")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 60, height: 60)

            VStack(alignment: .leading, spacing: 6) {
                Text("Uniden \(card.info.model)").font(.title2.bold())
                HStack(spacing: 8) {
                    Chip(label: "Firmware", value: card.info.firmwareVersion)
                    Chip(label: "SUB", value: card.info.subCPUVersion)
                    Chip(label: "Database", value: CardModel.day(card.databaseDateModified))
                    if let family = model.family {
                        Chip(label: "Family", value: family.name)
                    }
                }
            }
            Spacer()
        }
    }
}

private struct Chip: View {
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit().fontWeight(.medium)
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.6), in: Capsule())
    }
}

// MARK: Building blocks

struct Panel<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol)
                .font(.headline)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.5)))
    }
}

struct Banner<Content: View>: View {
    let tint: Color
    let symbol: String?
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(tint).font(.title3)
            }
            content
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }
}

struct StatusLine: View {
    enum Kind { case good, attention, neutral, problem }
    let kind: Kind
    let text: String

    var body: some View {
        Label {
            Text(text)
        } icon: {
            switch kind {
            case .good: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .attention: Image(systemName: "arrow.up.circle.fill").foregroundStyle(.orange)
            case .neutral: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
            case .problem: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        }
        .font(.callout)
    }
}
