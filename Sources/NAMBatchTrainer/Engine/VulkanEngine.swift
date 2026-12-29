import Foundation

/// TONE3000's nam-a2-vulkan-trainer (`nam-cpu-trainer`), bundled in Contents/Helpers.
enum VulkanEngine {
    /// The trainer executable: inside the .app, or vendor/ during development.
    static var executable: URL? {
        let fm = FileManager.default
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/nam-cpu-trainer")
        if fm.isExecutableFile(atPath: bundled.path) { return bundled }
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Engine
            .deletingLastPathComponent()  // NAMBatchTrainer
            .deletingLastPathComponent()  // Sources
            .deletingLastPathComponent()  // repo root
            .appendingPathComponent("vendor/nam-a2-vulkan-trainer/nam-cpu-trainer")
        return fm.isExecutableFile(atPath: dev.path) ? dev : nil
    }

    /// Saved CPU-vs-GPU timings (`--tune`), kept with the app's other support files.
    static var tuningFile: URL {
        PythonEnvironment.supportDirectory.appendingPathComponent("vulkan-tuning.json")
    }

    static func version() -> String? {
        guard let exe = executable else { return nil }
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--version"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return out.split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces)
    }

    static let channels = [3, 8]

    /// Share of the total training time each size takes (measured on Apple Silicon:
    /// ~0.31 s per Lite epoch vs ~2.04 s per Full epoch).
    static func timeShare(channels: Int) -> Double {
        switch channels {
        case 3: 0.13
        case 8: 0.87
        default: 0.5
        }
    }

    static func lossSpec(mrstftWeight: Double) -> String {
        mrstftWeight > 0 ? "mse:1,mrstft:\(mrstftWeight)" : "mse"
    }

    static func trainArguments(
        settings s: TrainingSettings, input: URL, output: URL,
        latency: Int, stopFile: URL, useTuningFile: Bool
    ) -> [String] {
        var a = [
            "-i", input.path,
            "-o", output.path,
            "-c", channels.map(String.init).joined(separator: ","),
            "-e", String(s.epochs),
            "--lr", String(s.learningRate),
            "--lr-decay", String(s.lrDecay),
            "-r", String(s.seed),
            "--delay", String(latency),
            "--loss", lossSpec(mrstftWeight: s.mrstftWeight),
            "--stop-file", stopFile.path,
        ]
        if s.usePatience { a += ["--patience", String(max(s.patienceEpochs, 1))] }
        if s.accelerator == .cpu {
            a.append("--cpu")
        } else if useTuningFile {
            a += ["--tuning-file", tuningFile.path]
        }
        func meta(_ key: String, _ value: String?) {
            if let value, !value.isEmpty { a += ["-m", "\(key)=\(value)"] }
        }
        meta("name", output.deletingPathExtension().lastPathComponent)
        meta("modeled_by", s.modeledBy)
        meta("gear_make", s.gearMake)
        meta("gear_model", s.gearModel)
        meta("gear_type", s.gearType.rawValue)
        meta("tone_type", s.toneType.rawValue)
        meta("input_level_dbu", s.inputLevelDBu.map { String($0) })
        meta("output_level_dbu", s.outputLevelDBu.map { String($0) })
        return a
    }

    static func tuneArguments() -> [String] {
        ["--tune", "-c", channels.map(String.init).joined(separator: ","), "--tuning-file", tuningFile.path]
    }

    // MARK: Output parsing

    enum Line {
        /// "=== 3 channels (model 1 of 2) ==="
        case size(channels: Int, index: Int, count: Int)
        /// "Epoch  12: 0.31s LR: 0.00374 MSE/MR-STFT: 0.0000175 ESR: 0.00048409 *"
        case epoch(Int, esr: Double, lr: Double?)
        /// "Training 983 batches of size 8192 (+6346) using GPU (Apple M4 Pro)"
        case device(String)
        /// "Wrote packed model (3, 8 channels) to /path/x.nam"
        case wrote(String)
    }

    nonisolated(unsafe) private static let sizeRegex = #/^=== (\d+) channels \(model (\d+) of (\d+)\) ===/#
    nonisolated(unsafe) private static let epochRegex =
        #/^Epoch\s+(\d+):.*?LR:\s*([0-9.eE+-]+).*?ESR:\s*([0-9.eE+-]+)/#
    nonisolated(unsafe) private static let deviceRegex = #/^Training .* using (.+)$/#
    nonisolated(unsafe) private static let wroteRegex = #/^Wrote .* to (.+\.nam)\s*$/#

    static func parse(_ raw: String) -> Line? {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if let m = line.firstMatch(of: epochRegex),
           let e = Int(m.1), let esr = Double(m.3) {
            return .epoch(e, esr: esr, lr: Double(m.2))
        }
        if let m = line.firstMatch(of: sizeRegex),
           let c = Int(m.1), let i = Int(m.2), let n = Int(m.3) {
            return .size(channels: c, index: i, count: n)
        }
        if let m = line.firstMatch(of: deviceRegex) { return .device(String(m.1)) }
        if let m = line.firstMatch(of: wroteRegex) { return .wrote(String(m.1)) }
        return nil
    }

    static func seriesName(channels: Int) -> String {
        switch channels {
        case 8: A2Series.full
        case 3: A2Series.lite
        default: "A2 \(channels) ch"
        }
    }
}
