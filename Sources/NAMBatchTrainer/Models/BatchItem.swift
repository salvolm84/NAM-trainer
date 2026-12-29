import AVFoundation
import Foundation
import Observation

struct WavInfo: Equatable {
    var sampleRate: Double
    var channels: Int
    var bitDepth: Int?
    var isFloat: Bool
    var frames: Int64

    var duration: TimeInterval { sampleRate > 0 ? Double(frames) / sampleRate : 0 }

    static func read(_ url: URL) throws -> WavInfo {
        let file = try AVAudioFile(forReading: url)
        let settings = file.fileFormat.settings
        let bits = settings[AVLinearPCMBitDepthKey] as? Int
        let isFloat = (settings[AVLinearPCMIsFloatKey] as? Bool) ?? false
        return WavInfo(
            sampleRate: file.fileFormat.sampleRate,
            channels: Int(file.fileFormat.channelCount),
            bitDepth: bits,
            isFloat: isFloat,
            frames: file.length
        )
    }

    var formatDescription: String {
        let khz = sampleRate / 1000
        let rate = khz == khz.rounded() ? String(format: "%.0f kHz", khz) : String(format: "%.1f kHz", khz)
        let depth = bitDepth.map { "\($0)-bit\(isFloat ? " float" : "")" } ?? "?-bit"
        let ch = channels == 1 ? "mono" : "\(channels) ch"
        return "\(rate) · \(depth) · \(ch) · \(Self.formatDuration(duration))"
    }

    static func formatDuration(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct FileIssue: Hashable {
    enum Severity { case warning, error }
    var severity: Severity
    var message: String
}

struct ESRPoint: Identifiable, Hashable {
    var id: String { "\(series)-\(epoch)" }
    var epoch: Int
    var series: String
    var esr: Double
}

enum ItemStatus: Equatable {
    case pending
    case checking
    case training
    case exporting
    case done
    case stopped(saved: Bool)
    case skipped(String)
    case failed(String)

    var isActive: Bool {
        switch self {
        case .checking, .training, .exporting: true
        default: false
        }
    }

    var isFinished: Bool {
        switch self {
        case .done, .stopped, .skipped, .failed: true
        default: false
        }
    }
}

/// Maps NAM's packed-submodel names to TONE3000's product names.
enum A2Series {
    static let full = "A2 Full"
    static let lite = "A2 Lite"

    static func displayName(for submodel: String) -> String {
        switch submodel {
        case "channels_8": full
        case "channels_3": lite
        default: submodel
        }
    }
}

@Observable
final class BatchItem: Identifiable {
    let id = UUID()
    let url: URL
    var info: WavInfo?
    var issues: [FileIssue] = []

    var status: ItemStatus = .pending
    var points: [ESRPoint] = []
    var epoch = 0
    var totalEpochs = 0
    var batch = 0
    var batchesPerEpoch = 0
    var latency: Int?
    var bestESR: [String: Double] = [:]
    var log: [String] = []
    var startedAt: Date?
    var finishedAt: Date?
    var epochTimes: [Date] = []
    /// When the optimiser started (after checks), for the ETA.
    var trainStartedAt: Date?
    /// Vulkan engine: the size being trained now (it trains Lite, then Full).
    var currentSeries: String?
    /// Vulkan engine: progress weighted by each size's share of the training time.
    var progressOverride: Double?
    var engineName: String?

    init(url: URL) {
        self.url = url
    }

    var name: String { url.deletingPathExtension().lastPathComponent }
    var outputURL: URL { url.deletingPathExtension().appendingPathExtension("nam") }
    var outputExists: Bool { FileManager.default.fileExists(atPath: outputURL.path) }
    var hasBlockingIssue: Bool { issues.contains { $0.severity == .error } }

    var progress: Double {
        if let progressOverride { return progressOverride }
        guard totalEpochs > 0 else { return 0 }
        let inEpoch = batchesPerEpoch > 0 ? Double(batch) / Double(batchesPerEpoch) : 0
        return min(1, (Double(max(epoch - 1, 0)) + inEpoch) / Double(totalEpochs))
    }

    var latestESR: [String: Double] {
        var out: [String: Double] = [:]
        for p in points where p.epoch == epoch { out[p.series] = p.esr }
        return out
    }

    /// Estimated remaining time, from the training progress so far.
    var eta: TimeInterval? {
        guard status == .training, let t0 = trainStartedAt else { return nil }
        let p = progress
        guard p > 0.01, p < 1 else { return nil }
        return Date().timeIntervalSince(t0) * (1 - p) / p
    }

    func resetForRun() {
        status = .pending
        points = []
        epoch = 0
        totalEpochs = 0
        batch = 0
        batchesPerEpoch = 0
        latency = nil
        bestESR = [:]
        log = []
        startedAt = nil
        finishedAt = nil
        epochTimes = []
        trainStartedAt = nil
        currentSeries = nil
        progressOverride = nil
        engineName = nil
    }

    func appendLog(_ line: String) {
        log.append(line)
        if log.count > 4000 { log.removeFirst(log.count - 4000) }
    }

    /// Validates the capture against NAM's requirements and the selected sweep.
    func inspect(sweep: WavInfo?) {
        issues = []
        do {
            let i = try WavInfo.read(url)
            info = i
            if i.sampleRate != 48_000 {
                issues.append(.init(severity: .error, message: "Sample rate is \(Int(i.sampleRate)) Hz; NAM A2 needs 48 kHz."))
            }
            if i.channels != 1 {
                issues.append(.init(severity: .error, message: "File has \(i.channels) channels; export the capture as mono."))
            }
            if i.bitDepth != 24 || i.isFloat {
                issues.append(.init(severity: .warning, message: "Expected 24-bit PCM (found \(i.bitDepth.map(String.init) ?? "?")-bit\(i.isFloat ? " float" : ""))."))
            }
            if let sweep, sweep.sampleRate == i.sampleRate {
                let delta = Double(i.frames - sweep.frames) / i.sampleRate
                if delta < 0 {
                    issues.append(.init(severity: .error, message: String(format: "Capture is %.2f s shorter than the sweep. It must be the same length.", -delta)))
                } else if delta > 1 {
                    issues.append(.init(severity: .error, message: String(format: "Capture is %.2f s longer than the sweep (max 1 s).", delta)))
                }
            }
        } catch {
            info = nil
            issues.append(.init(severity: .error, message: "Can't read audio: \(error.localizedDescription)"))
        }
    }
}
