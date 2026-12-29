import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var showInspector = true

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            BatchListView()
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 520)
        } detail: {
            if let item = model.selectedItem {
                ItemDetailView(item: item)
            } else {
                ContentUnavailableView(
                    "No capture selected",
                    systemImage: "waveform",
                    description: Text("Add captures to the batch, then select one to see its ESR graph and log.")
                )
            }
        }
        .inspector(isPresented: $showInspector) {
            SettingsInspector()
                .inspectorColumnWidth(min: 340, ideal: 380, max: 500)
        }
        .toolbar { toolbar }
        .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar() }
        .sheet(isPresented: $model.showEngineSetup) {
            EngineSetupView()
                .environment(model)
        }
        .alert(
            "Some models already exist",
            isPresented: Binding(
                get: { model.overwriteConfirmation != nil },
                set: { if !$0 { model.overwriteConfirmation = nil } }
            ),
            presenting: model.overwriteConfirmation
        ) { _ in
            Button("Overwrite") { model.confirmOverwrite(true) }
            Button("Skip Existing") { model.confirmOverwrite(false) }
            Button("Cancel", role: .cancel) { model.overwriteConfirmation = nil }
        } message: { conflicts in
            let names = conflicts.prefix(6).map { $0.outputURL.lastPathComponent }.joined(separator: "\n")
            let more = conflicts.count > 6 ? "\n…and \(conflicts.count - 6) more" : ""
            Text("These .nam files are already next to their captures:\n\(names)\(more)")
        }
        .alert(
            "NAM Batch Trainer",
            isPresented: Binding(
                get: { model.alertMessage != nil },
                set: { if !$0 { model.alertMessage = nil } }
            )
        ) {
            Button("OK") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                model.openPanel()
            } label: {
                Label("Add Captures", systemImage: "plus")
            }
            .help("Add capture .wav files or folders (⌘O)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isRunning {
                Menu {
                    Button("Stop After Current File") { model.stop(.afterCurrent) }
                    Button("Stop Now, Save Best Model So Far") { model.stop(.saveBest) }
                    Button("Stop Now, Discard", role: .destructive) { model.stop(.discard) }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .help("Stop the batch")
            } else {
                Button {
                    model.start()
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
                .disabled(!model.canStart)
                .help(model.startBlocker ?? "Train every pending capture (⌘R)")
            }
            Button {
                showInspector.toggle()
            } label: {
                Label("Settings", systemImage: "sidebar.right")
            }
            .help("Show or hide the training settings")
        }
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            engineBadge
            Divider().frame(height: 14)
            if let blocker = model.startBlocker {
                Label(blocker, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            } else if model.isRunning, let item = model.currentItem {
                Label("Training \(item.name)", systemImage: "bolt.fill")
                    .foregroundStyle(.secondary)
            } else {
                Text("\(model.runnableItems.count) capture(s) ready")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            let done = model.items.filter { $0.status == .done }.count
            Text("\(done)/\(model.items.count) done")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    @ViewBuilder private var engineBadge: some View {
        switch model.engine {
        case .ready(let info):
            Label("NAM \(info.namVersion) · \(info.accelerator.uppercased())", systemImage: "cpu")
                .foregroundStyle(.secondary)
        case .checking, .unknown:
            Label("Checking engine…", systemImage: "hourglass").foregroundStyle(.secondary)
        case .installing:
            Label("Installing engine…", systemImage: "arrow.down.circle").foregroundStyle(.secondary)
        case .missing, .broken:
            Button {
                model.showEngineSetup = true
            } label: {
                Label("Engine not installed", systemImage: "exclamationmark.triangle.fill")
            }
            .buttonStyle(.link)
        }
    }
}
