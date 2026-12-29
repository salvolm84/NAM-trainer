import Foundation

/// Runs a child process, delivering its merged stdout/stderr line by line on the
/// main thread, in order.
final class StreamingProcess: @unchecked Sendable {
    private let process = Process()
    private let pipe = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private let onLine: @MainActor (String) -> Void

    init(
        executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        onLine: @escaping @MainActor (String) -> Void
    ) {
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        self.onLine = onLine
    }

    var isRunning: Bool { process.isRunning }

    /// Starts the process and waits for it to exit. Returns the exit status.
    func run() async throws -> Int32 {
        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.consume(data)
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int32, Error>) in
            process.terminationHandler = { [weak self] p in
                let status = p.terminationStatus
                guard let self else {
                    DispatchQueue.main.async { cont.resume(returning: status) }
                    return
                }
                reader.readabilityHandler = nil
                let rest = (try? reader.readToEnd()) ?? Data()
                self.consume(rest)
                self.flushRemainder()
                // Resume on the main queue *after* all queued lines are delivered.
                DispatchQueue.main.async { cont.resume(returning: status) }
            }
            do {
                try process.run()
                ProcessRegistry.shared.add(process)
            } catch {
                reader.readabilityHandler = nil
                cont.resume(throwing: error)
            }
        }
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    func interrupt() {
        if process.isRunning { process.interrupt() }
    }

    private func consume(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [String] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            lines.append(Self.decode(lineData))
        }
        lock.unlock()
        deliver(lines)
    }

    private func flushRemainder() {
        lock.lock()
        let rest = buffer
        buffer.removeAll()
        lock.unlock()
        if !rest.isEmpty { deliver([Self.decode(rest)]) }
    }

    private func deliver(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        let handler = onLine
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                for l in lines { handler(l) }
            }
        }
    }

    private static func decode(_ data: Data) -> String {
        var s = String(decoding: data, as: UTF8.self)
        if s.hasSuffix("\r") { s.removeLast() }
        // Lightning/tqdm use carriage returns for in-place updates; keep the last one.
        if let r = s.lastIndex(of: "\r") { s = String(s[s.index(after: r)...]) }
        return s
    }
}

/// Keeps track of spawned children so they can be killed when the app quits.
final class ProcessRegistry: @unchecked Sendable {
    static let shared = ProcessRegistry()
    private let lock = NSLock()
    private var processes: [Process] = []

    func add(_ p: Process) {
        lock.lock()
        processes.removeAll { !$0.isRunning }
        processes.append(p)
        lock.unlock()
    }

    var hasRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return processes.contains { $0.isRunning }
    }

    func terminateAll() {
        lock.lock()
        let ps = processes
        lock.unlock()
        for p in ps where p.isRunning { p.terminate() }
    }
}
