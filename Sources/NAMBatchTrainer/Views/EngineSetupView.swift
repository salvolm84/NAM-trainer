import SwiftUI

struct EngineSetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "cpu")
                    .font(.system(size: 32))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Training engine").font(.title2.weight(.semibold))
                    Text("Trains locally with the open-source Neural Amp Modeler (\(PythonEnvironment.namPackageSpec)) and PyTorch on your Mac's GPU.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            stateView

            if !model.engine.isReady {
                Picker("Python used to create the environment", selection: $model.selectedBasePython) {
                    if model.basePythons.isEmpty {
                        Text("No Python 3.10+ found").tag(URL?.none)
                    }
                    ForEach(model.basePythons, id: \.url) { py in
                        Text("Python \(py.version) — \(py.url.path)").tag(Optional(py.url))
                    }
                }
                .disabled(model.engine == .installing)
                Text("Installs into \(PythonEnvironment.venvDirectory.path). It doesn't touch your system Python.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if !model.engineLog.isEmpty {
                LogView(lines: model.engineLog)
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
            }

            HStack {
                if model.engine.isReady {
                    Button("Reinstall…") { model.installEngine() }
                }
                Spacer()
                if !model.engine.isReady {
                    Button(model.engine == .installing ? "Installing…" : "Install Engine") {
                        model.installEngine()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.engine == .installing || model.engine == .checking || model.selectedBasePython == nil)
                }
                Button(model.engine.isReady ? "Done" : "Close") { dismiss() }
                    .keyboardShortcut(model.engine.isReady ? .defaultAction : .cancelAction)
                    .disabled(model.engine == .installing)
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    @ViewBuilder private var stateView: some View {
        switch model.engine {
        case .ready(let info):
            Label {
                Text("Ready: NAM \(info.namVersion) · PyTorch \(info.torchVersion) · Python \(info.pythonVersion) · \(info.accelerator == "mps" ? "Apple GPU (MPS)" : info.accelerator.uppercased())")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .checking, .unknown:
            HStack { ProgressView().controlSize(.small); Text("Checking…") }
        case .installing:
            HStack { ProgressView().controlSize(.small); Text("Installing. This can take a few minutes.") }
        case .missing:
            Label("Not installed yet. You need it once, about 1 GB of downloads.", systemImage: "arrow.down.circle")
        case .broken(let msg):
            VStack(alignment: .leading, spacing: 4) {
                Label("The engine is not working", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(msg).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(6)
            }
        }
    }
}
