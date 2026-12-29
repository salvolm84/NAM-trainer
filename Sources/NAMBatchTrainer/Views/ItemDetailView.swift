import Charts
import SwiftUI

struct ItemDetailView: View {
    let item: BatchItem

    var body: some View {
        VSplitView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if !item.issues.isEmpty { issues }
                stats
                ESRChartView(item: item)
                    .frame(minHeight: 220, maxHeight: .infinity)
                    .layoutPriority(1)
            }
            .padding(16)
            .frame(minHeight: 400, maxHeight: .infinity, alignment: .top)

            LogView(lines: item.log)
                .frame(minHeight: 120, idealHeight: 200)
        }
        .navigationTitle(item.name)
        .navigationSubtitle(item.url.deletingLastPathComponent().path)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.title2.weight(.semibold)).lineLimit(1)
                Text(item.info?.formatDescription ?? "—")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if item.outputExists {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.outputURL])
                } label: {
                    Label("Show .nam", systemImage: "folder")
                }
            }
        }
    }

    private var issues: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(item.issues, id: \.self) { issue in
                Label(issue.message, systemImage: issue.severity == .error ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(issue.severity == .error ? .red : .orange)
                    .font(.callout)
            }
        }
    }

    private var stats: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], alignment: .leading, spacing: 10) {
            StatTile(title: "Status", value: statusText, detail: etaText)
            StatTile(
                title: "Epoch",
                value: item.totalEpochs > 0 ? "\(item.epoch) / \(item.totalEpochs)" : "—",
                detail: item.status.isActive
                    ? (item.currentSeries.map { "\($0) · " } ?? "") + String(format: "%.0f%%", item.progress * 100)
                    : item.engineName
            )
            esrTile(A2Series.full)
            esrTile(A2Series.lite)
            StatTile(title: "Latency", value: item.latency.map { "\($0) smp" } ?? "—", detail: item.latency != nil ? "auto/selected" : nil)
        }
    }

    private func esrTile(_ series: String) -> some View {
        let best = item.bestESR[series]
        let latest = item.latestESR[series]
        return StatTile(
            title: "Best ESR · \(series)",
            value: best.map { String(format: "%.4f", $0) } ?? "—",
            detail: best.map { ESRQuality($0).label } ?? latest.map { String(format: "now %.4f", $0) },
            symbol: best.map { ESRQuality($0).symbol }
        )
    }

    private var statusText: String {
        switch item.status {
        case .pending: "Pending"
        case .checking: "Checking"
        case .training: "Training"
        case .exporting: "Exporting"
        case .done: "Done"
        case .stopped(let saved): saved ? "Stopped (saved)" : "Stopped"
        case .skipped: "Skipped"
        case .failed: "Failed"
        }
    }

    private var etaText: String? {
        if let eta = item.eta { return "≈ \(Self.format(eta)) left" }
        if let s = item.startedAt {
            let end = item.finishedAt ?? Date()
            return "took \(Self.format(end.timeIntervalSince(s)))"
        }
        return nil
    }

    static func format(_ t: TimeInterval) -> String {
        let s = Int(t)
        if s >= 3600 { return String(format: "%dh %02dm", s / 3600, (s % 3600) / 60) }
        if s >= 60 { return String(format: "%dm %02ds", s / 60, s % 60) }
        return "\(s)s"
    }
}

struct StatTile: View {
    var title: String
    var value: String
    var detail: String?
    var symbol: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.callout).foregroundStyle(.secondary) }
                Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1)
            }
            Text(detail ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
    }
}

// MARK: - ESR chart

extension Color {
    /// Categorical slots 1 and 2 of the validated reference palette, stepped per appearance.
    static let a2Full = Color.dynamic(light: 0x257DE0, dark: 0x338CED)
    static let a2Lite = Color.dynamic(light: 0xF47230, dark: 0xE76624)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

struct ESRChartView: View {
    let item: BatchItem
    @State private var hoverEpoch: Int?

    private static let ticks: [Double] = [0.0003, 0.001, 0.003, 0.01, 0.03, 0.1, 0.3, 1, 3, 10]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Validation ESR per epoch")
                .font(.headline)
            if item.points.isEmpty {
                placeholder
            } else {
                chart
            }
        }
    }

    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4))
            VStack(spacing: 6) {
                Image(systemName: "chart.xyaxis.line").font(.largeTitle).foregroundStyle(.tertiary)
                Text(item.status.isActive ? "Waiting for the first epoch…" : "The ESR graph appears here during training.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var domain: ClosedRange<Double> {
        let values = item.points.map(\.esr)
        let lo = min(values.min() ?? 0.01, 0.01) / 1.6
        let hi = max(values.max() ?? 0.035, 0.035) * 1.6
        return lo...hi
    }

    private var xDomain: ClosedRange<Int> {
        let maxEpoch = max(item.totalEpochs, item.points.map(\.epoch).max() ?? 1, 2)
        return 1...maxEpoch
    }

    private var chart: some View {
        let d = domain
        let lastPoints = Dictionary(grouping: item.points, by: \.series).compactMap { $0.value.last }
        return Chart {
            RuleMark(y: .value("ESR", 0.01))
                .foregroundStyle(Color.secondary.opacity(0.55))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .annotation(position: .top, alignment: .trailing, spacing: 2) {
                    Text("Great < 0.01").font(.caption2).foregroundStyle(.secondary)
                }
            RuleMark(y: .value("ESR", 0.035))
                .foregroundStyle(Color.secondary.opacity(0.55))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .annotation(position: .top, alignment: .trailing, spacing: 2) {
                    Text("Not bad < 0.035").font(.caption2).foregroundStyle(.secondary)
                }

            ForEach(item.points) { p in
                LineMark(
                    x: .value("Epoch", p.epoch),
                    y: .value("ESR", p.esr)
                )
                .foregroundStyle(by: .value("Model", p.series))
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }

            // Marker on the latest value of each series.
            ForEach(lastPoints) { p in
                PointMark(x: .value("Epoch", p.epoch), y: .value("ESR", p.esr))
                    .foregroundStyle(by: .value("Model", p.series))
                    .symbolSize(48)
            }

            if let e = hoverEpoch, let tip = tooltipValues(at: e) {
                RuleMark(x: .value("Epoch", tip.epoch))
                    .foregroundStyle(Color.secondary.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(
                        position: .top, spacing: 0,
                        overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                    ) {
                        tooltip(tip)
                    }
            }
        }
        .chartForegroundStyleScale([A2Series.full: Color.a2Full, A2Series.lite: Color.a2Lite])
        .chartYScale(domain: d, type: .log)
        .chartXScale(domain: xDomain)
        .chartYAxis {
            AxisMarks(position: .leading, values: Self.ticks.filter { d.contains($0) }) { value in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.18))
                AxisTick()
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text(Self.tickLabel(v)) }
                }
            }
        }
        .chartXAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.12))
                AxisTick()
                AxisValueLabel()
            }
        }
        .chartXAxisLabel("Epoch", alignment: .center)
        .chartYAxisLabel("ESR (log)")
        .chartLegend(position: .top, alignment: .leading)
        .chartXSelection(value: $hoverEpoch)
        .accessibilityLabel("Validation ESR per epoch")
        .accessibilityValue(accessibilitySummary)
    }

    private struct Tip {
        var epoch: Int
        var values: [(String, Double)]
    }

    private func tooltipValues(at epoch: Int) -> Tip? {
        let epochs = Set(item.points.map(\.epoch))
        guard let nearest = epochs.min(by: { abs($0 - epoch) < abs($1 - epoch) }) else { return nil }
        let vals = item.points.filter { $0.epoch == nearest }
            .sorted { $0.series < $1.series }
            .map { ($0.series, $0.esr) }
        return Tip(epoch: nearest, values: vals)
    }

    private func tooltip(_ tip: Tip) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Epoch \(tip.epoch)").font(.caption.weight(.semibold))
            ForEach(tip.values, id: \.0) { name, v in
                HStack(spacing: 6) {
                    Circle().fill(name == A2Series.full ? Color.a2Full : Color.a2Lite).frame(width: 7, height: 7)
                    Text(name).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(String(format: "%.5f", v)).monospacedDigit()
                }
                .font(.caption)
            }
        }
        .padding(8)
        .frame(minWidth: 150)
        .background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
    }

    private var accessibilitySummary: String {
        let parts = [A2Series.full, A2Series.lite].compactMap { s -> String? in
            guard let b = item.bestESR[s] else { return nil }
            return "\(s) best \(String(format: "%.4f", b))"
        }
        return "Epoch \(item.epoch) of \(item.totalEpochs). " + parts.joined(separator: ", ")
    }

    static func tickLabel(_ v: Double) -> String {
        if v >= 1 { return String(format: "%.0f", v) }
        if v >= 0.1 { return String(format: "%.1f", v) }
        if v >= 0.01 { return String(format: "%.2f", v) }
        if v >= 0.001 { return String(format: "%.3f", v) }
        return String(format: "%.4f", v)
    }
}

// MARK: - Log

struct LogView: View {
    let lines: [String]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Log").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(lines.isEmpty)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                            Text(line.isEmpty ? " " : line)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(line.hasPrefix("ERROR") ? .red : .primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(idx)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(8)
                }
                .onChange(of: lines.count) { _, count in
                    if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}
