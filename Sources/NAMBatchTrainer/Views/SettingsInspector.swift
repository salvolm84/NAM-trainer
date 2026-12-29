import SwiftUI

struct SettingsInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            sweepSection
            engineSection(settings: $model.settings)
            trainingSection(settings: $model.settings)
            advancedSection(settings: $model.settings)
            metadataSection(settings: $model.settings)
            outputSection(settings: $model.settings)
            Section {
                HStack {
                    if model.settings.matchesTone3000Training {
                        Label("Matches TONE3000 defaults", systemImage: "checkmark.seal")
                            .foregroundStyle(.secondary)
                    } else {
                        Label("Custom training settings", systemImage: "slider.horizontal.3")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reset to TONE3000 Defaults") { model.settings.resetTrainingToTone3000() }
                        .disabled(model.settings.matchesTone3000Training && model.settings.accelerator == .auto)
                }
                .font(.callout)
            }
        }
        .formStyle(.grouped)
        .disabled(model.isRunning)
        .overlay(alignment: .top) {
            if model.isRunning {
                Text("Settings are locked while the batch runs")
                    .font(.caption)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(.regularMaterial))
                    .padding(.top, 6)
            }
        }
    }

    // MARK: Sweep

    private var sweepSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.sweepURL?.lastPathComponent ?? "No sweep selected")
                        .lineLimit(1).truncationMode(.middle)
                    if let info = model.sweepInfo {
                        Text(info.formatDescription).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Choose…") { model.chooseSweep() }
            }
            sweepStatus
        } header: {
            Text("Input sweep")
        } footer: {
            Text("The TONE3000 v3 sweep you played through your gear. NAM identifies it by its content, so the filename doesn't matter.")
        }
    }

    @ViewBuilder private var sweepStatus: some View {
        if model.sweepURL == nil {
            Label("Required before training", systemImage: "exclamationmark.circle")
                .foregroundStyle(.orange).font(.callout)
        } else if model.isProbingSweep {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Identifying sweep…").foregroundStyle(.secondary)
            }
            .font(.callout)
        } else if let probe = model.sweepProbe {
            if probe.recognized {
                Label(
                    "Recognised: NAM v\(probe.version ?? "?") sweep" + (probe.strongMatch ? " (exact match)" : " (content match)"),
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(.green).font(.callout)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Not a recognised NAM / TONE3000 sweep", systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                    if let m = probe.message, !m.isEmpty {
                        Text(m).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                    }
                }
                .font(.callout)
            }
        } else if !model.engine.isReady {
            Text("Will be checked once the training engine is ready.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Engine

    private func isVulkan(_ settings: Binding<TrainingSettings>) -> Bool {
        settings.wrappedValue.engine == .vulkan
    }

    private func engineSection(settings: Binding<TrainingSettings>) -> some View {
        Section {
            Picker("Trainer", selection: settings.engine) {
                ForEach(TrainingEngineKind.allCases) { Text($0.label).tag($0) }
            }
            switch settings.wrappedValue.engine {
            case .official:
                Label("neural-amp-modeler 0.13 · the trainer TONE3000 runs", systemImage: "checkmark.seal")
                    .font(.callout).foregroundStyle(.secondary)
            case .vulkan:
                if let v = model.vulkanVersion {
                    Label("nam-a2-vulkan-trainer \(v) · Apple GPU via Vulkan/Metal · about 2× faster", systemImage: "bolt.fill")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Label("Not bundled with this build: run scripts/build_vulkan_trainer.sh, then rebuild the app", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Engine")
        } footer: {
            if isVulkan(settings) {
                Text("TONE3000's open-source C++ trainer (GPL-3.0, by Mike Oliphant). It writes the same A2 file format, but it's an independent implementation, not the one TONE3000's website uses.")
            }
        }
    }

    // MARK: Training

    private func trainingSection(settings: Binding<TrainingSettings>) -> some View {
        Section {
            LabeledContent("Max epochs") {
                HStack(spacing: 6) {
                    TextField("", value: settings.epochs, format: .number)
                        .frame(width: 70)
                        .multilineTextAlignment(.trailing)
                    Stepper("", value: settings.epochs, in: 1...10_000, step: 50).labelsHidden()
                }
            }
            Toggle("Detect latency automatically", isOn: settings.autoLatency)
            if !settings.wrappedValue.autoLatency {
                LabeledContent("Latency (samples)") {
                    TextField("", value: settings.latencySamples, format: .number)
                        .frame(width: 80).multilineTextAlignment(.trailing)
                }
            }
            if isVulkan(settings) {
                Toggle(isOn: settings.usePatience) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Stop a size when ESR stops improving")
                        Text("Patience: epochs without a new best ESR, per size").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if settings.wrappedValue.usePatience {
                    LabeledContent("Patience (epochs)") {
                        TextField("", value: settings.patienceEpochs, format: .number.grouping(.never))
                            .frame(width: 80).multilineTextAlignment(.trailing)
                    }
                }
            } else {
                Toggle("Stop early when ESR is reached", isOn: settings.useThresholdESR)
                if settings.wrappedValue.useThresholdESR {
                    LabeledContent("Target ESR") {
                        TextField("", value: settings.thresholdESR, format: .number.precision(.significantDigits(1...6)))
                            .frame(width: 80).multilineTextAlignment(.trailing)
                    }
                }
            }
            Toggle(isOn: settings.ignoreChecks) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ignore data checks")
                    Text("Train even if the capture fails NAM's quality checks").font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Training")
        } footer: {
            Text(isVulkan(settings)
                 ? "Architecture: NAM A2. Each file gets one .nam containing A2 Lite (3 channels) and A2 Full (8 channels), trained one after the other. The best epoch of each is kept (best fit). NAM's data checks and latency calibration run first."
                 : "Architecture: NAM A2. Each file trains one model that contains both A2 Full (8 channels) and A2 Lite (3 channels), as TONE3000 does. The best epoch of each is kept (best fit).")
        }
    }

    private func advancedSection(settings: Binding<TrainingSettings>) -> some View {
        Section {
            numberRow("Batch size", settings.batchSize, help: "Training examples per optimiser step")
                .disabled(isVulkan(settings))
            numberRow("Samples per example (ny)", settings.ny, help: "Output samples per training example")
                .disabled(isVulkan(settings))
            numberRow("Random seed", settings.seed, help: nil)
            LabeledContent("Learning rate") {
                TextField("", value: settings.learningRate, format: .number.precision(.significantDigits(1...6)))
                    .frame(width: 90).multilineTextAlignment(.trailing)
            }
            LabeledContent("LR decay (γ per epoch)") {
                TextField("", value: settings.lrDecay, format: .number.precision(.significantDigits(1...6)))
                    .frame(width: 90).multilineTextAlignment(.trailing)
            }
            LabeledContent("Weight decay") {
                TextField("", value: settings.weightDecay, format: .number.notation(.scientific).precision(.significantDigits(1...4)))
                    .frame(width: 90).multilineTextAlignment(.trailing)
            }
            .disabled(isVulkan(settings))
            LabeledContent("MRSTFT loss weight") {
                TextField("", value: settings.mrstftWeight, format: .number.notation(.scientific).precision(.significantDigits(1...4)))
                    .frame(width: 90).multilineTextAlignment(.trailing)
            }
            Picker("Device", selection: settings.accelerator) {
                ForEach(Accelerator.allCases) { Text($0.label).tag($0) }
            }
        } header: {
            Text("Advanced")
        } footer: {
            if isVulkan(settings) {
                Text("The Vulkan engine always uses batch size 16 and 8192 samples per example (the official values) and has no weight decay; those rows are greyed out. MRSTFT weight 0 trains on pure MSE.")
            } else {
                Text("Defaults are the official A2 recipe: Adam lr 0.004, exponential decay 0.994, weight decay 3.17e-7, MSE + 0.0005 × multi-resolution STFT loss, output normalised to −18 dBFS RMS.")
            }
        }
    }

    private func numberRow(_ title: String, _ value: Binding<Int>, help: String?) -> some View {
        LabeledContent {
            TextField("", value: value, format: .number.grouping(.never))
                .frame(width: 90).multilineTextAlignment(.trailing)
        } label: {
            Text(title)
            if let help { Text(help) }
        }
    }

    // MARK: Metadata

    private func metadataSection(settings: Binding<TrainingSettings>) -> some View {
        Section {
            LabeledContent("Model name") {
                Text("Same as the .wav filename").foregroundStyle(.secondary)
            }
            TextField("Modeled by", text: settings.modeledBy)
            TextField("Gear make", text: settings.gearMake)
            TextField("Gear model", text: settings.gearModel)
            Picker("Gear type", selection: settings.gearType) {
                ForEach(GearType.allCases) { Text($0.label).tag($0) }
            }
            Picker("Tone type", selection: settings.toneType) {
                ForEach(ToneType.allCases) { Text($0.label).tag($0) }
            }
            LabeledContent("Input level (dBu)") {
                OptionalNumberField(prompt: "optional", value: settings.inputLevelDBu)
                    .frame(width: 80)
            }
            LabeledContent("Output level (dBu)") {
                OptionalNumberField(prompt: "optional", value: settings.outputLevelDBu)
                    .frame(width: 80)
            }
        } header: {
            Text("Metadata (written into every .nam)")
        }
    }

    // MARK: Output

    private func outputSection(settings: Binding<TrainingSettings>) -> some View {
        Section {
            LabeledContent("Saved as") {
                Text("<capture name>.nam, next to the .wav").foregroundStyle(.secondary)
            }
            Picker("If the .nam already exists", selection: settings.existingOutputPolicy) {
                ForEach(ExistingOutputPolicy.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Keep training files (checkpoints, logs)", isOn: settings.keepTrainingFiles)
        } header: {
            Text("Output")
        }
    }
}

/// Text field for an optional number. Empty = not set. Accepts "12.5" and "12,5"
/// regardless of the system's decimal separator.
struct OptionalNumberField: View {
    let prompt: String
    @Binding var value: Double?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, text: $text)
            .multilineTextAlignment(.trailing)
            .focused($focused)
            .onAppear { text = Self.format(value) }
            .onChange(of: text) { _, newText in
                let t = newText.trimmingCharacters(in: .whitespaces)
                if t.isEmpty {
                    value = nil
                } else if let d = Self.parse(t) {
                    value = d
                }
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { text = Self.format(value) }
            }
            .onChange(of: value) { _, v in
                if !focused { text = Self.format(v) }
            }
            .onSubmit { text = Self.format(value) }
    }

    static func parse(_ s: String) -> Double? {
        Double(s.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "+", with: ""))
    }

    static func format(_ v: Double?) -> String {
        guard let v else { return "" }
        return v.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
    }
}
