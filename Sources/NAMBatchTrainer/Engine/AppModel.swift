import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

enum StopKind {
    /// Let the current file finish, then stop the batch.
    case afterCurrent
    /// Stop now and export the best model found so far.
    case saveBest
    /// Stop now and write nothing.
    case discard
}

@MainActor
@Observable
final class AppModel {
    // MARK: Batch
    var items: [BatchItem] = []
    var selection: BatchItem.ID?
    private(set) var currentItemID: BatchItem.ID?
    private(set) var isRunning = false
    private(set) var stopAfterCurrent = false

    // MARK: Settings
    var settings = TrainingSettings.load() {
        didSet { if settings != oldValue { settings.save() } }
    }

    // MARK: Input sweep (TONE3000 / NAM v3 sweep)
    private(set) var sweepURL: URL?
    private(set) var sweepInfo: WavInfo?
    private(set) var sweepProbe: SweepProbe?
    private(set) var isProbingSweep = false

    // MARK: Engine
    private(set) var engine: EngineState = .unknown
    private(set) var engineLog: [String] = []
    private(set) var basePythons: [PythonEnvironment.BasePython] = []
    var selectedBasePython: URL?
    private(set) var vulkanVersion: String?
    var showEngineSetup = false

    // MARK: Alerts
    var overwriteConfirmation: [BatchItem]?
    var alertMessage: String?

    private var currentProcess: StreamingProcess?
    private var currentTrainDir: URL?
    private var discardRequested = false
    private var saveStopRequested = false
    private var activity: NSObjectProtocol?

    private static let sweepPathKey = "SweepPath"

    init() {
        if let path = UserDefaults.standard.string(forKey: Self.sweepPathKey),
           FileManager.default.fileExists(atPath: path) {
            sweepURL = URL(fileURLWithPath: path)
            sweepInfo = try? WavInfo.read(URL(fileURLWithPath: path))
        }
        Self.removeStaleRuns()
    }

    /// Deletes scratch folders of runs that were interrupted (e.g. by quitting),
    /// except those the user asked to keep.
    private static func removeStaleRuns() {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: PythonEnvironment.runsDirectory, includingPropertiesForKeys: nil
        ) else { return }
        for dir in dirs where !fm.fileExists(atPath: dir.appendingPathComponent("KEEP").path) {
            try? fm.removeItem(at: dir)
        }
    }

    var selectedItem: BatchItem? { items.first { $0.id == selection } }
    var currentItem: BatchItem? { items.first { $0.id == currentItemID } }

    var runnableItems: [BatchItem] { items.filter { !$0.status.isActive && $0.status != .done } }

    var canStart: Bool {
        !isRunning && engine.isReady && sweepProbe?.recognized == true && !runnableItems.isEmpty
            && (settings.engine == .official || VulkanEngine.executable != nil)
    }

    /// Why Start is disabled, for the toolbar tooltip / status bar.
    var startBlocker: String? {
        if isRunning { return nil }
        if !engine.isReady { return "Install the training engine first." }
        if settings.engine == .vulkan && VulkanEngine.executable == nil {
            return "The Vulkan engine isn't bundled with this build (see README)."
        }
        if sweepURL == nil { return "Choose the TONE3000 v3 input sweep in Settings." }
        if isProbingSweep { return "Checking the input sweep…" }
        if sweepProbe?.recognized != true { return "The input sweep is not a recognised NAM/TONE3000 v3 sweep." }
        if runnableItems.isEmpty { return "Add captures (.wav) to the batch." }
        return nil
    }

    // MARK: - Adding files

    func addFiles(_ urls: [URL]) {
        var existing = Set(items.map { $0.url.standardizedFileURL.path })
        if let sweepURL { existing.insert(sweepURL.standardizedFileURL.path) }
        var newURLs: [URL] = []
        for url in urls {
            for wav in Self.wavFiles(at: url) {
                let key = wav.standardizedFileURL.path
                if existing.insert(key).inserted { newURLs.append(wav) }
            }
        }
        newURLs.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let newItems = newURLs.map(BatchItem.init(url:))
        for item in newItems { item.inspect(sweep: sweepInfo) }
        items.append(contentsOf: newItems)
        if selection == nil { selection = newItems.first?.id }
        updateDockBadge()
    }

    private static func wavFiles(at url: URL) -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue {
            return url.pathExtension.lowercased() == "wav" ? [url] : []
        }
        guard let e = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var out: [URL] = []
        for case let f as URL in e where f.pathExtension.lowercased() == "wav" {
            out.append(f)
        }
        return out
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.title = "Add captures"
        panel.message = "Choose capture .wav files or folders (48 kHz · 24-bit · mono)"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.wav, .folder]
        if panel.runModal() == .OK { addFiles(panel.urls) }
    }

    func remove(_ ids: Set<BatchItem.ID>) {
        items.removeAll { ids.contains($0.id) && !$0.status.isActive }
        if let s = selection, !items.contains(where: { $0.id == s }) { selection = items.first?.id }
        updateDockBadge()
    }

    func clearFinished() {
        items.removeAll { item in
            switch item.status {
            case .done, .skipped: true
            default: false
            }
        }
        if let s = selection, !items.contains(where: { $0.id == s }) { selection = items.first?.id }
        updateDockBadge()
    }

    func retrain(_ item: BatchItem) {
        guard !item.status.isActive else { return }
        item.resetForRun()
        item.inspect(sweep: sweepInfo)
        updateDockBadge()
    }

    // MARK: - Sweep

    func chooseSweep() {
        let panel = NSOpenPanel()
        panel.title = "Choose the input sweep"
        panel.message = "Select the TONE3000 / NAM v3 sweep you re-amped (e.g. T3K-sweep-v3.wav or input.wav)"
        panel.allowedContentTypes = [.wav]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { setSweep(url) }
    }

    func setSweep(_ url: URL) {
        sweepURL = url
        UserDefaults.standard.set(url.path, forKey: Self.sweepPathKey)
        sweepInfo = try? WavInfo.read(url)
        sweepProbe = nil
        items.removeAll { $0.url.standardizedFileURL == url.standardizedFileURL && !$0.status.isActive }
        for item in items where !item.status.isActive { item.inspect(sweep: sweepInfo) }
        probeSweep()
    }

    func probeSweep() {
        guard let sweepURL, engine.isReady else { return }
        isProbingSweep = true
        Task {
            var probe: SweepProbe?
            var log: [String] = []
            _ = await runWorker(job: ["mode": "probe", "input_path": sweepURL.path]) { event in
                if event["type"] as? String == "probe" {
                    probe = SweepProbe(
                        recognized: event["recognized"] as? Bool ?? false,
                        version: event["version"] as? String,
                        strongMatch: event["strong_match"] as? Bool ?? false,
                        message: event["message"] as? String
                    )
                }
            } onLog: { log.append($0) }
            isProbingSweep = false
            sweepProbe = probe ?? SweepProbe(
                recognized: false, version: nil, strongMatch: false,
                message: log.suffix(5).joined(separator: "\n")
            )
        }
    }

    // MARK: - Engine

    func checkEngine() {
        Task.detached {
            let v = VulkanEngine.version()
            await MainActor.run { self.vulkanVersion = v }
        }
        basePythons = PythonEnvironment.findBasePythons()
        if selectedBasePython == nil { selectedBasePython = basePythons.first?.url }
        guard PythonEnvironment.isInstalled else {
            engine = .missing
            showEngineSetup = true
            return
        }
        engine = .checking
        Task {
            var info: EngineInfo?
            var log: [String] = []
            let code = await runWorker(job: ["mode": "env"]) { event in
                if event["type"] as? String == "env" {
                    info = EngineInfo(
                        namVersion: event["nam_version"] as? String ?? "?",
                        torchVersion: event["torch_version"] as? String ?? "?",
                        pythonVersion: event["python_version"] as? String ?? "?",
                        accelerator: event["accelerator"] as? String ?? "?"
                    )
                }
            } onLog: { log.append($0) }
            if let info, code == 0 {
                engine = .ready(info)
                if sweepURL != nil, sweepProbe == nil { probeSweep() }
            } else {
                engine = .broken(log.suffix(8).joined(separator: "\n"))
                showEngineSetup = true
            }
        }
    }

    func installEngine() {
        guard let base = selectedBasePython else {
            alertMessage = "No Python 3.10+ found. Install Python from python.org or with Homebrew (brew install python@3.13), then try again."
            return
        }
        engine = .installing
        engineLog = []
        Task {
            let env = PythonEnvironment.processEnvironment
            let fm = FileManager.default
            try? fm.createDirectory(at: PythonEnvironment.supportDirectory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: PythonEnvironment.venvDirectory.path) {
                engineLog.append("Removing previous environment…")
                try? fm.removeItem(at: PythonEnvironment.venvDirectory)
            }
            let venvPy = PythonEnvironment.venvPython.path
            let steps: [(String, URL, [String])] = [
                ("Creating virtual environment", base, ["-m", "venv", PythonEnvironment.venvDirectory.path]),
                ("Upgrading pip", URL(fileURLWithPath: venvPy), ["-m", "pip", "install", "--upgrade", "pip"]),
                ("Installing \(PythonEnvironment.namPackageSpec) + PyTorch (≈1 GB download)",
                 URL(fileURLWithPath: venvPy),
                 ["-m", "pip", "install", "--progress-bar", "off", PythonEnvironment.namPackageSpec]),
            ]
            for (title, exe, args) in steps {
                engineLog.append("▸ \(title)…")
                let p = StreamingProcess(executable: exe, arguments: args, environment: env) { [weak self] line in
                    self?.engineLog.append(line)
                }
                let code = (try? await p.run()) ?? -1
                if code != 0 {
                    engineLog.append("✗ \(title) failed (exit code \(code)).")
                    engine = .broken("\(title) failed. See the log above.")
                    return
                }
            }
            engineLog.append("✓ Training engine installed.")
            checkEngine()
        }
    }

    // MARK: - Worker plumbing

    /// Runs nam_worker.py with a job; delivers parsed events and raw log lines.
    @discardableResult
    private func runWorker(
        job: [String: Any],
        process holder: ((StreamingProcess) -> Void)? = nil,
        onEvent: @escaping @MainActor ([String: Any]) -> Void,
        onLog: @escaping @MainActor (String) -> Void
    ) async -> Int32 {
        guard let script = PythonEnvironment.workerScript else {
            onLog("nam_worker.py not found in the app bundle.")
            return -1
        }
        let jobURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nam-job-\(UUID().uuidString).json")
        do {
            let data = try JSONSerialization.data(withJSONObject: job, options: [.prettyPrinted])
            try data.write(to: jobURL)
        } catch {
            onLog("Could not write job file: \(error.localizedDescription)")
            return -1
        }
        defer { try? FileManager.default.removeItem(at: jobURL) }

        let p = StreamingProcess(
            executable: PythonEnvironment.venvPython,
            arguments: ["-u", script.path, jobURL.path],
            environment: PythonEnvironment.processEnvironment
        ) { line in
            if line.hasPrefix("@@NAM "),
               let data = line.dropFirst(6).data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                onEvent(obj)
            } else {
                onLog(line)
            }
        }
        holder?(p)
        do {
            return try await p.run()
        } catch {
            onLog("Failed to launch Python: \(error.localizedDescription)")
            return -1
        }
    }

    // MARK: - Running the batch

    func start() {
        guard canStart else { return }
        let queue = runnableItems
        let conflicts = queue.filter { $0.outputExists && !$0.hasBlockingIssue }
        switch settings.existingOutputPolicy {
        case .ask where !conflicts.isEmpty:
            overwriteConfirmation = conflicts
        case .ask, .overwrite:
            beginRun(queue, overwrite: true)
        case .skip:
            beginRun(queue, overwrite: false)
        }
    }

    func confirmOverwrite(_ overwrite: Bool) {
        overwriteConfirmation = nil
        beginRun(runnableItems, overwrite: overwrite)
    }

    private func beginRun(_ queue: [BatchItem], overwrite: Bool) {
        guard !isRunning, let sweepURL else { return }
        isRunning = true
        stopAfterCurrent = false
        for item in queue {
            item.resetForRun()
            item.inspect(sweep: sweepInfo)
        }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Training NAM models"
        )
        updateDockBadge()

        Task {
            for item in queue {
                if stopAfterCurrent { break }
                guard items.contains(where: { $0.id == item.id }) else { continue }
                if let issue = item.issues.first(where: { $0.severity == .error }) {
                    item.status = .skipped(issue.message)
                    continue
                }
                if item.outputExists && !overwrite {
                    item.status = .skipped("\(item.outputURL.lastPathComponent) already exists.")
                    continue
                }
                await train(item, sweep: sweepURL, settings: settings)
                updateDockBadge()
            }
            currentItemID = nil
            isRunning = false
            stopAfterCurrent = false
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            updateDockBadge()
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    func stop(_ kind: StopKind) {
        guard isRunning else { return }
        stopAfterCurrent = true
        switch kind {
        case .afterCurrent:
            break
        case .saveBest:
            if currentItem?.status == .training, let dir = currentTrainDir {
                saveStopRequested = true
                FileManager.default.createFile(atPath: dir.appendingPathComponent("STOP").path, contents: nil)
            } else {
                discardRequested = true
                currentProcess?.terminate()
            }
        case .discard:
            discardRequested = true
            currentProcess?.terminate()
        }
    }

    private func train(_ item: BatchItem, sweep: URL, settings: TrainingSettings) async {
        let previous = currentItemID
        currentItemID = item.id
        if selection == nil || selection == previous { selection = item.id }

        let trainDir = PythonEnvironment.runsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: trainDir, withIntermediateDirectories: true)
        currentTrainDir = trainDir
        discardRequested = false
        saveStopRequested = false

        item.status = .checking
        item.startedAt = Date()
        item.engineName = settings.engine.label
        item.appendLog("Training \(item.url.path)")
        item.appendLog("Sweep: \(sweep.path)")
        item.appendLog("Engine: \(settings.engine.label)")

        switch settings.engine {
        case .official: await trainOfficial(item, sweep: sweep, settings: settings, trainDir: trainDir)
        case .vulkan: await trainVulkan(item, sweep: sweep, settings: settings, trainDir: trainDir)
        }
        currentProcess = nil
        currentTrainDir = nil
        item.finishedAt = Date()

        if settings.keepTrainingFiles {
            FileManager.default.createFile(atPath: trainDir.appendingPathComponent("KEEP").path, contents: nil)
            item.appendLog("Training files kept in \(trainDir.path)")
        } else {
            try? FileManager.default.removeItem(at: trainDir)
        }
    }

    /// neural-amp-modeler via nam_worker.py ("train" mode).
    private func trainOfficial(_ item: BatchItem, sweep: URL, settings: TrainingSettings, trainDir: URL) async {
        var errorMessage: String?
        var doneEvent: [String: Any]?
        let job = settings.workerJob(input: sweep, output: item.url, trainDir: trainDir)

        let code = await runWorker(job: job, process: { [weak self] p in self?.currentProcess = p }) { event in
            Self.apply(event: event, to: item, errorMessage: &errorMessage, done: &doneEvent)
        } onLog: { line in
            item.appendLog(line)
        }

        if let doneEvent {
            let stopped = doneEvent["stopped"] as? Bool ?? false
            item.status = stopped ? .stopped(saved: true) : .done
            item.appendLog("Saved \(item.outputURL.path)")
        } else if discardRequested {
            item.status = .stopped(saved: false)
        } else if let errorMessage {
            item.status = .failed(errorMessage)
        } else {
            item.status = .failed("The trainer exited unexpectedly (code \(code)). See the log.")
        }
    }

    /// TONE3000's nam-a2-vulkan-trainer. NAM's own data checks and latency calibration run
    /// first (nam_worker.py "check" mode), so both engines align and validate captures alike.
    private func trainVulkan(_ item: BatchItem, sweep: URL, settings: TrainingSettings, trainDir: URL) async {
        guard let exe = VulkanEngine.executable else {
            item.status = .failed("The Vulkan engine isn't bundled with this build.")
            return
        }

        // 1. NAM's checks + latency.
        var checkError: String?
        var latency: Int?
        let checkJob: [String: Any] = [
            "mode": "check",
            "input_path": sweep.path,
            "output_path": item.url.path,
            "latency": settings.autoLatency ? NSNull() : settings.latencySamples as Any,
            "ignore_checks": settings.ignoreChecks,
        ]
        let checkCode = await runWorker(job: checkJob, process: { [weak self] p in self?.currentProcess = p }) { event in
            func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
            switch event["type"] as? String {
            case "latency":
                if let l = num(event["latency"]) { item.latency = Int(l) }
                item.appendLog("Latency: \(item.latency.map(String.init) ?? "?") samples (NAM calibration)")
            case "checks":
                let passed = event["passed"] as? Bool ?? false
                let rep = num(event["replicate_esr"]).map { String(format: " (replicate ESR %.6f)", $0) } ?? ""
                item.appendLog((passed ? "Data checks passed" : "Data checks FAILED") + rep + ".")
            case "check_done":
                latency = num(event["latency"]).map { Int($0) }
            case "error":
                checkError = event["message"] as? String
                item.appendLog("ERROR: \(checkError ?? "")")
            default:
                break
            }
        } onLog: { item.appendLog($0) }

        if discardRequested { item.status = .stopped(saved: false); return }
        guard checkCode == 0, let latency else {
            item.status = .failed(checkError ?? "NAM's data checks could not run (code \(checkCode)). See the log.")
            return
        }

        // 2. First run only: time CPU vs GPU per model size.
        var useTuning = FileManager.default.fileExists(atPath: VulkanEngine.tuningFile.path)
        if settings.accelerator == .auto && !useTuning {
            item.appendLog("Measuring GPU vs CPU speed for this Mac (first run only, about 30 s)…")
            let tune = StreamingProcess(
                executable: exe, arguments: VulkanEngine.tuneArguments(),
                environment: PythonEnvironment.processEnvironment
            ) { item.appendLog($0) }
            currentProcess = tune
            let tuneCode = (try? await tune.run()) ?? -1
            if discardRequested { item.status = .stopped(saved: false); return }
            useTuning = tuneCode == 0 && FileManager.default.fileExists(atPath: VulkanEngine.tuningFile.path)
            if !useTuning { item.appendLog("Tuning failed; using the default device choice.") }
        }
        if saveStopRequested {  // Stop pressed before training began: nothing to save.
            item.status = .stopped(saved: false)
            return
        }

        // 3. Train.
        let stopFile = trainDir.appendingPathComponent("STOP")
        try? FileManager.default.removeItem(at: stopFile)
        let args = VulkanEngine.trainArguments(
            settings: settings, input: sweep, output: item.url,
            latency: latency, stopFile: stopFile, useTuningFile: useTuning
        )
        item.appendLog("$ nam-cpu-trainer " + args.joined(separator: " "))
        item.status = .training
        item.totalEpochs = settings.epochs
        item.epoch = 0
        item.trainStartedAt = Date()
        item.progressOverride = 0

        var completedShare = 0.0
        var currentShare = 0.0
        var sizesSeen = 0
        var sizesTotal = VulkanEngine.channels.count
        var wrotePath: String?
        let epochs = max(settings.epochs, 1)

        let p = StreamingProcess(
            executable: exe, arguments: args, environment: PythonEnvironment.processEnvironment
        ) { line in
            item.appendLog(line)
            switch VulkanEngine.parse(line) {
            case .size(let channels, let index, let count):
                completedShare += currentShare
                currentShare = VulkanEngine.timeShare(channels: channels)
                sizesSeen = index
                sizesTotal = count
                item.currentSeries = VulkanEngine.seriesName(channels: channels)
                item.epoch = 0
                item.progressOverride = completedShare
            case .epoch(let e, let esr, _):
                let series = item.currentSeries ?? A2Series.full
                item.epoch = e
                if esr > 0 {
                    item.points.append(ESRPoint(epoch: e, series: series, esr: esr))
                    item.bestESR[series] = min(item.bestESR[series] ?? .infinity, esr)
                }
                item.progressOverride = min(1, completedShare + currentShare * Double(e) / Double(epochs))
            case .device:
                break
            case .wrote(let path):
                wrotePath = path
                item.status = .exporting
            case nil:
                break
            }
        }
        currentProcess = p
        let code = (try? await p.run()) ?? -1

        if code == 0, wrotePath != nil {
            item.progressOverride = 1
            if saveStopRequested {
                item.status = .stopped(saved: true)
                if sizesSeen < sizesTotal {
                    item.appendLog("Stopped during \(item.currentSeries ?? "the first size"): the .nam contains only the sizes trained so far.")
                }
            } else {
                item.status = .done
            }
            item.currentSeries = nil
            item.appendLog("Saved \(item.outputURL.path)")
        } else if discardRequested {
            item.status = .stopped(saved: false)
        } else {
            let tail = item.log.suffix(6).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.last
            item.status = .failed(tail ?? "The Vulkan trainer exited with code \(code). See the log.")
        }
    }

    private static func apply(
        event: [String: Any], to item: BatchItem,
        errorMessage: inout String?, done: inout [String: Any]?
    ) {
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        switch event["type"] as? String {
        case "phase":
            switch event["phase"] as? String {
            case "checking": item.status = .checking
            case "exporting": item.status = .exporting
            default: break
            }
        case "latency":
            if let l = num(event["latency"]) { item.latency = Int(l) }
            item.appendLog("Latency: \(item.latency.map(String.init) ?? "?") samples")
        case "checks":
            let passed = event["passed"] as? Bool ?? false
            item.appendLog(passed ? "Data checks passed." : "Data checks FAILED.")
        case "config":
            if let data = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]) {
                item.appendLog("Config: " + String(decoding: data, as: UTF8.self))
            }
        case "train_start":
            item.status = .training
            item.totalEpochs = Int(num(event["epochs"]) ?? 0)
            item.batchesPerEpoch = Int(num(event["batches_per_epoch"]) ?? 0)
            item.epoch = 1
            item.epochTimes = [Date()]
            item.trainStartedAt = Date()
            item.appendLog("Training on \(event["device"] as? String ?? "?")")
        case "batch":
            item.epoch = Int(num(event["epoch"]) ?? Double(item.epoch))
            item.batch = Int(num(event["batch"]) ?? 0)
            if let n = num(event["batches"]) { item.batchesPerEpoch = Int(n) }
        case "epoch":
            let e = Int(num(event["epoch"]) ?? 0)
            item.epoch = e
            item.batch = item.batchesPerEpoch
            item.epochTimes.append(Date())
            if let esr = event["esr"] as? [String: Any] {
                for (k, v) in esr {
                    guard let value = num(v), value > 0 else { continue }
                    let series = A2Series.displayName(for: k)
                    item.points.append(ESRPoint(epoch: e, series: series, esr: value))
                    item.bestESR[series] = min(item.bestESR[series] ?? .infinity, value)
                }
            }
        case "done":
            done = event
            if let best = event["best"] as? [String: Any] {
                for (k, v) in best {
                    if let d = v as? [String: Any], let esr = num(d["esr"]) {
                        item.bestESR[A2Series.displayName(for: k)] = esr
                    }
                }
            }
        case "error":
            errorMessage = event["message"] as? String ?? "Unknown error"
            item.appendLog("ERROR: \(errorMessage ?? "")")
        default:
            break
        }
    }

    private func updateDockBadge() {
        let remaining = items.filter { $0.status == .pending || $0.status.isActive }.count
        NSApp?.dockTile.badgeLabel = isRunning && remaining > 0 ? "\(remaining)" : nil
    }
}

extension ESRQuality {
    init(_ esr: Double) {
        switch esr {
        case ..<0.01: self = .great
        case ..<0.035: self = .notBad
        case ..<0.1: self = .mightBeOK
        case ..<0.3: self = .poor
        default: self = .wrong
        }
    }
}

/// NAM's ESR verdicts (nam.train.core._esr_comment / TONE3000 ESR guide).
enum ESRQuality {
    case great, notBad, mightBeOK, poor, wrong

    var label: String {
        switch self {
        case .great: "Great"
        case .notBad: "Not bad"
        case .mightBeOK: "Might sound OK"
        case .poor: "Probably won't sound great"
        case .wrong: "Something went wrong"
        }
    }

    var symbol: String {
        switch self {
        case .great: "checkmark.seal.fill"
        case .notBad: "checkmark.circle.fill"
        case .mightBeOK: "exclamationmark.circle.fill"
        case .poor: "exclamationmark.triangle.fill"
        case .wrong: "xmark.octagon.fill"
        }
    }
}
