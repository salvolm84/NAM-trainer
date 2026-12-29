import SwiftUI
import UniformTypeIdentifiers

struct BatchListView: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTargeted = false

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            ForEach(model.items) { item in
                BatchRow(item: item, isCurrent: item.id == model.currentItemID)
                    .tag(item.id)
                    .contextMenu { contextMenu(for: item) }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.items.isEmpty {
                DropHint(isTargeted: isDropTargeted)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if isDropTargeted && !model.items.isEmpty {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.addFiles(urls)
            return !urls.isEmpty
        } isTargeted: { isDropTargeted = $0 }
        .onDeleteCommand {
            if let s = model.selection { model.remove([s]) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button {
                    model.openPanel()
                } label: {
                    Label("Add…", systemImage: "plus")
                }
                Spacer()
                Button("Clear Finished") { model.clearFinished() }
                    .disabled(!model.items.contains { $0.status == .done })
            }
            .buttonStyle(.borderless)
            .padding(8)
            .background(.bar)
        }
        .navigationTitle("Batch")
    }

    @ViewBuilder
    private func contextMenu(for item: BatchItem) -> some View {
        Button("Show Capture in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([item.url])
        }
        if item.outputExists {
            Button("Show .nam in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.outputURL])
            }
        }
        Divider()
        if item.status.isFinished {
            Button("Train Again") { model.retrain(item) }
        }
        Button("Remove from Batch", role: .destructive) { model.remove([item.id]) }
            .disabled(item.status.isActive)
    }
}

private struct DropHint: View {
    var isTargeted: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(isTargeted ? Color.accentColor : .secondary)
            Text("Drop captures here")
                .font(.title3.weight(.semibold))
            Text("Drag .wav files or whole folders, or click + to browse.\nRe-amps of the TONE3000 v3 sweep · 48 kHz · 24-bit · mono")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.secondary.opacity(0.35))
                .padding(12)
        }
    }
}

struct BatchRow: View {
    let item: BatchItem
    var isCurrent: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            StatusIcon(status: item.status, hasError: item.hasBlockingIssue)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                subtitle
                if item.status.isActive {
                    ProgressView(value: item.progress)
                        .controlSize(.small)
                }
            }
            Spacer(minLength: 0)
            if let full = item.bestESR[A2Series.full], item.status == .done || item.status == .stopped(saved: true) {
                ESRBadge(esr: full)
            }
        }
        .padding(.vertical, 3)
        .help(item.url.path)
    }

    @ViewBuilder private var subtitle: some View {
        Group {
            switch item.status {
            case .pending:
                if let issue = item.issues.first {
                    Label(issue.message, systemImage: issue.severity == .error ? "xmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(issue.severity == .error ? .red : .orange)
                } else if item.outputExists {
                    Text("\(item.info?.formatDescription ?? "") · .nam exists")
                } else {
                    Text(item.info?.formatDescription ?? item.url.deletingLastPathComponent().path)
                }
            case .checking:
                Text("Checking data & latency…")
            case .training:
                let series = item.currentSeries ?? A2Series.full
                let esr = item.latestESR[series].map { String(format: " · ESR %.4f", $0) } ?? ""
                let size = item.currentSeries.map { "\($0) · " } ?? ""
                Text("\(size)Epoch \(item.epoch)/\(item.totalEpochs)\(esr)")
                    .monospacedDigit()
            case .exporting:
                Text("Exporting .nam…")
            case .done:
                Text("Saved \(item.outputURL.lastPathComponent)")
            case .stopped(let saved):
                Text(saved ? "Stopped · best model saved" : "Stopped · nothing saved")
            case .skipped(let why):
                Text("Skipped: \(why)")
            case .failed(let why):
                Text(why).foregroundStyle(.red)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(2)
    }
}

struct StatusIcon: View {
    var status: ItemStatus
    var hasError: Bool

    var body: some View {
        switch status {
        case .pending:
            Image(systemName: hasError ? "exclamationmark.triangle.fill" : "circle.dashed")
                .foregroundStyle(hasError ? .orange : .secondary)
        case .checking, .exporting:
            ProgressView().controlSize(.small)
        case .training:
            Image(systemName: "waveform.path.ecg")
                .foregroundStyle(Color.accentColor)
                .symbolEffect(.pulse)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .stopped:
            Image(systemName: "stop.circle.fill").foregroundStyle(.secondary)
        case .skipped:
            Image(systemName: "forward.circle").foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }
}

/// ESR value with NAM's quality verdict (icon + text, never color alone).
struct ESRBadge: View {
    var esr: Double

    var body: some View {
        let q = ESRQuality(esr)
        HStack(spacing: 3) {
            Image(systemName: q.symbol)
            Text(String(format: "%.4f", esr)).monospacedDigit()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.primary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(.quaternary))
        .help("A2 Full ESR \(String(format: "%.5f", esr)): \(q.label)")
    }
}
