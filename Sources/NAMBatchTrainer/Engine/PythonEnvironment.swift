import Foundation

/// The private Python environment that hosts neural-amp-modeler + PyTorch.
enum PythonEnvironment {
    /// neural-amp-modeler release that introduced NAM A2 (packed Full + Lite training).
    static let namPackageSpec = "neural-amp-modeler==0.13.0"

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NAMBatchTrainer", isDirectory: true)
    }

    static var venvDirectory: URL { supportDirectory.appendingPathComponent("venv", isDirectory: true) }
    static var venvPython: URL { venvDirectory.appendingPathComponent("bin/python3") }
    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: venvPython.path) }

    static var runsDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NAMBatchTrainer/runs", isDirectory: true)
    }

    /// nam_worker.py: inside the .app, or next to the sources during development.
    static var workerScript: URL? {
        if let url = Bundle.main.url(forResource: "nam_worker", withExtension: "py") { return url }
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Engine
            .deletingLastPathComponent()  // NAMBatchTrainer
            .appendingPathComponent("Resources/nam_worker.py")
        return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
    }

    /// Environment for child Python processes.
    static var processEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONNOUSERSITE"] = "1"
        env["MPLBACKEND"] = "Agg"
        env["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
        env["TQDM_DISABLE"] = "1"
        let extraPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = [env["PATH"], extraPath].compactMap { $0 }.joined(separator: ":")
        return env
    }

    struct BasePython: Hashable {
        var url: URL
        var version: String
    }

    /// Finds Python interpreters (>= 3.10) that can create the environment.
    static func findBasePythons() -> [BasePython] {
        var candidates: [String] = []
        for minor in stride(from: 14, through: 10, by: -1) {
            candidates += [
                "/opt/homebrew/bin/python3.\(minor)",
                "/usr/local/bin/python3.\(minor)",
                "/Library/Frameworks/Python.framework/Versions/3.\(minor)/bin/python3",
            ]
        }
        candidates += ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]

        var seen = Set<String>()
        var out: [BasePython] = []
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard !seen.contains(resolved) else { continue }
            seen.insert(resolved)
            guard let v = pythonVersion(at: path) else { continue }
            let parts = v.split(separator: ".").compactMap { Int($0) }
            guard parts.count >= 2, parts[0] == 3, parts[1] >= 10 else { continue }
            out.append(BasePython(url: URL(fileURLWithPath: path), version: v))
        }
        return out
    }

    static func pythonVersion(at path: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-c", "import sys; print('%d.%d.%d' % sys.version_info[:3])"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct EngineInfo: Equatable {
    var namVersion: String
    var torchVersion: String
    var pythonVersion: String
    var accelerator: String
}

enum EngineState: Equatable {
    case unknown
    case checking
    case missing
    case installing
    case ready(EngineInfo)
    case broken(String)

    var isReady: Bool { if case .ready = self { true } else { false } }
}

struct SweepProbe: Equatable {
    var recognized: Bool
    var version: String?
    var strongMatch: Bool
    var message: String?
}
