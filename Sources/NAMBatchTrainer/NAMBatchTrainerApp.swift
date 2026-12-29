import AppKit
import SwiftUI

@main
struct NAMBatchTrainerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("NAM Batch Trainer", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1180, minHeight: 720)
                .task {
                    appDelegate.openHandler = { [model] urls in model.addFiles(urls) }
                    model.checkEngine()
                }
        }
        .defaultSize(width: 1500, height: 940)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Captures…") { model.openPanel() }
                    .keyboardShortcut("o")
            }
            CommandMenu("Training") {
                Button("Start Batch") { model.start() }
                    .keyboardShortcut("r")
                    .disabled(!model.canStart)
                Divider()
                Button("Stop After Current File") { model.stop(.afterCurrent) }
                    .disabled(!model.isRunning)
                Button("Stop Now, Save Best Model") { model.stop(.saveBest) }
                    .keyboardShortcut(".")
                    .disabled(!model.isRunning)
                Button("Stop Now, Discard") { model.stop(.discard) }
                    .disabled(!model.isRunning)
                Divider()
                Button("Choose Input Sweep…") { model.chooseSweep() }
                    .disabled(model.isRunning)
                Button("Training Engine…") { model.showEngineSetup = true }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Files dropped on the Dock icon / "Open With" before the window is ready are queued.
    private var pendingURLs: [URL] = []
    var openHandler: (([URL]) -> Void)? {
        didSet {
            if let openHandler, !pendingURLs.isEmpty {
                openHandler(pendingURLs)
                pendingURLs = []
            }
        }
    }

    private func receive(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let openHandler { openHandler(urls) } else { pendingURLs += urls }
    }

    /// Launch-time opens (app not running yet) come through the normal AppKit path, so
    /// SwiftUI still creates the main window.
    func application(_ application: NSApplication, open urls: [URL]) {
        receive(urls)
    }

    /// Once running, files dropped on the Dock icon or sent with "Open With" arrive as an
    /// Apple Event. Handle it here so SwiftUI never sees it: SwiftUI would otherwise replace
    /// the main window, and the app would quit because its last window closed.
    private func installOpenDocumentsHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleOpenDocuments(_:withReply:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenDocuments)
        )
    }

    @objc private func handleOpenDocuments(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let direct = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        var urls: [URL] = []
        if direct.descriptorType == typeAEList {
            if direct.numberOfItems > 0 {
                for i in 1...direct.numberOfItems {  // Apple Event lists are 1-based
                    if let url = direct.atIndex(i)?.fileURLValue { urls.append(url) }
                }
            }
        } else if let url = direct.fileURLValue {
            urls.append(url)
        }
        receive(urls)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installOpenDocumentsHandler()
        // Needed when launched as a bare executable (swift run).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ProcessRegistry.shared.hasRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Training is in progress"
        alert.informativeText = "Quitting stops the current training. The model being trained is not saved."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessRegistry.shared.terminateAll()
    }
}
