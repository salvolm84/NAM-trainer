import Foundation

/// Every knob of the NAM A2 trainer.
///
/// Defaults reproduce the TONE3000 online trainer, which runs the official packed
/// A2 recipe of neural-amp-modeler 0.13 (`nam/train/_resources/config_model_packed.json`
/// + `nam.train.core.train`), with TONE3000's documented default of 400 max epochs.
struct TrainingSettings: Codable, Equatable {
    // MARK: Engine
    var engine: TrainingEngineKind = .official
    /// Vulkan engine only: stop a model size once its ESR hasn't improved for this many epochs.
    var usePatience: Bool = false
    var patienceEpochs: Int = 100

    // MARK: Training
    var epochs: Int = 400
    var autoLatency: Bool = true
    var latencySamples: Int = 0
    var useThresholdESR: Bool = false
    var thresholdESR: Double = 0.01
    var ignoreChecks: Bool = false

    // MARK: Advanced (official A2 recipe)
    var batchSize: Int = 16
    var ny: Int = 8192
    var seed: Int = 0
    var learningRate: Double = 0.004
    var lrDecay: Double = 0.994
    var weightDecay: Double = 3.17e-7
    var mrstftWeight: Double = 0.0005
    var accelerator: Accelerator = .auto

    // MARK: Metadata written into the .nam
    var modeledBy: String = ""
    var gearMake: String = ""
    var gearModel: String = ""
    var gearType: GearType = .unspecified
    var toneType: ToneType = .unspecified
    var inputLevelDBu: Double? = nil
    var outputLevelDBu: Double? = nil

    // MARK: Output
    var existingOutputPolicy: ExistingOutputPolicy = .ask
    var keepTrainingFiles: Bool = false

    static let tone3000Defaults = TrainingSettings()

    /// True when every training-relevant value matches the TONE3000 defaults.
    var matchesTone3000Training: Bool {
        let d = TrainingSettings.tone3000Defaults
        return engine == d.engine && epochs == d.epochs && autoLatency == d.autoLatency
            && useThresholdESR == d.useThresholdESR && ignoreChecks == d.ignoreChecks
            && batchSize == d.batchSize && ny == d.ny && seed == d.seed
            && learningRate == d.learningRate && lrDecay == d.lrDecay
            && weightDecay == d.weightDecay && mrstftWeight == d.mrstftWeight
    }

    /// Restore training values; keeps metadata and output preferences.
    mutating func resetTrainingToTone3000() {
        let d = TrainingSettings.tone3000Defaults
        engine = d.engine
        usePatience = d.usePatience
        patienceEpochs = d.patienceEpochs
        epochs = d.epochs
        autoLatency = d.autoLatency
        latencySamples = d.latencySamples
        useThresholdESR = d.useThresholdESR
        thresholdESR = d.thresholdESR
        ignoreChecks = d.ignoreChecks
        batchSize = d.batchSize
        ny = d.ny
        seed = d.seed
        learningRate = d.learningRate
        lrDecay = d.lrDecay
        weightDecay = d.weightDecay
        mrstftWeight = d.mrstftWeight
        accelerator = d.accelerator
    }

    init() {}

    /// Tolerant decoding: keys missing from older saved settings keep their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TrainingSettings()
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        engine = v(.engine, d.engine)
        usePatience = v(.usePatience, d.usePatience)
        patienceEpochs = v(.patienceEpochs, d.patienceEpochs)
        epochs = v(.epochs, d.epochs)
        autoLatency = v(.autoLatency, d.autoLatency)
        latencySamples = v(.latencySamples, d.latencySamples)
        useThresholdESR = v(.useThresholdESR, d.useThresholdESR)
        thresholdESR = v(.thresholdESR, d.thresholdESR)
        ignoreChecks = v(.ignoreChecks, d.ignoreChecks)
        batchSize = v(.batchSize, d.batchSize)
        ny = v(.ny, d.ny)
        seed = v(.seed, d.seed)
        learningRate = v(.learningRate, d.learningRate)
        lrDecay = v(.lrDecay, d.lrDecay)
        weightDecay = v(.weightDecay, d.weightDecay)
        mrstftWeight = v(.mrstftWeight, d.mrstftWeight)
        accelerator = v(.accelerator, d.accelerator)
        modeledBy = v(.modeledBy, d.modeledBy)
        gearMake = v(.gearMake, d.gearMake)
        gearModel = v(.gearModel, d.gearModel)
        gearType = v(.gearType, d.gearType)
        toneType = v(.toneType, d.toneType)
        inputLevelDBu = v(.inputLevelDBu, d.inputLevelDBu)
        outputLevelDBu = v(.outputLevelDBu, d.outputLevelDBu)
        existingOutputPolicy = v(.existingOutputPolicy, d.existingOutputPolicy)
        keepTrainingFiles = v(.keepTrainingFiles, d.keepTrainingFiles)
    }
}

enum TrainingEngineKind: String, Codable, CaseIterable, Identifiable {
    /// neural-amp-modeler (PyTorch). The trainer TONE3000 runs.
    case official
    /// TONE3000's nam-a2-vulkan-trainer (C++, Vulkan on Metal via MoltenVK).
    case vulkan
    var id: String { rawValue }
    var label: String {
        switch self {
        case .official: "Official (Python · PyTorch)"
        case .vulkan: "Fast (Vulkan · nam-a2-vulkan-trainer)"
        }
    }
}

enum Accelerator: String, Codable, CaseIterable, Identifiable {
    case auto, cpu
    var id: String { rawValue }
    var label: String { self == .auto ? "Auto (Apple GPU)" : "CPU only" }
}

enum ExistingOutputPolicy: String, Codable, CaseIterable, Identifiable {
    case ask, overwrite, skip
    var id: String { rawValue }
    var label: String {
        switch self {
        case .ask: "Ask before starting"
        case .overwrite: "Overwrite"
        case .skip: "Skip that file"
        }
    }
}

/// Mirrors nam.models.metadata.GearType
enum GearType: String, Codable, CaseIterable, Identifiable {
    case unspecified = ""
    case amp, pedal
    case pedalAmp = "pedal_amp"
    case ampCab = "amp_cab"
    case ampPedalCab = "amp_pedal_cab"
    case preamp, studio
    var id: String { rawValue }
    var label: String {
        switch self {
        case .unspecified: "—"
        case .amp: "Amp"
        case .pedal: "Pedal"
        case .pedalAmp: "Pedal + Amp"
        case .ampCab: "Amp + Cab"
        case .ampPedalCab: "Amp + Pedal + Cab"
        case .preamp: "Preamp"
        case .studio: "Studio"
        }
    }
}

/// Mirrors nam.models.metadata.ToneType
enum ToneType: String, Codable, CaseIterable, Identifiable {
    case unspecified = ""
    case clean, overdrive, crunch
    case hiGain = "hi_gain"
    case fuzz
    var id: String { rawValue }
    var label: String {
        switch self {
        case .unspecified: "—"
        case .clean: "Clean"
        case .overdrive: "Overdrive"
        case .crunch: "Crunch"
        case .hiGain: "Hi-Gain"
        case .fuzz: "Fuzz"
        }
    }
}

extension TrainingSettings {
    private static let defaultsKey = "TrainingSettings.v1"

    static func load() -> TrainingSettings {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let s = try? JSONDecoder().decode(TrainingSettings.self, from: data)
        else { return TrainingSettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    /// The job dictionary consumed by nam_worker.py ("train" mode).
    func workerJob(input: URL, output: URL, trainDir: URL) -> [String: Any] {
        func orNull(_ s: String) -> Any { s.isEmpty ? NSNull() : s }
        let metadata: [String: Any] = [
            "name": output.deletingPathExtension().lastPathComponent,
            "modeled_by": orNull(modeledBy),
            "gear_make": orNull(gearMake),
            "gear_model": orNull(gearModel),
            "gear_type": orNull(gearType.rawValue),
            "tone_type": orNull(toneType.rawValue),
            "input_level_dbu": inputLevelDBu.map { $0 as Any } ?? NSNull(),
            "output_level_dbu": outputLevelDBu.map { $0 as Any } ?? NSNull(),
        ]
        return [
            "mode": "train",
            "input_path": input.path,
            "output_path": output.path,
            "nam_output_dir": output.deletingLastPathComponent().path,
            "nam_basename": output.deletingPathExtension().lastPathComponent,
            "train_dir": trainDir.path,
            "epochs": epochs,
            "latency": autoLatency ? NSNull() : latencySamples as Any,
            "batch_size": batchSize,
            "ny": ny,
            "seed": seed,
            "lr": learningRate,
            "lr_decay": lrDecay,
            "weight_decay": weightDecay,
            "mrstft_weight": mrstftWeight,
            "threshold_esr": useThresholdESR ? thresholdESR as Any : NSNull(),
            "ignore_checks": ignoreChecks,
            "accelerator": accelerator.rawValue,
            "metadata": metadata,
        ]
    }
}
