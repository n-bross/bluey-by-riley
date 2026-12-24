import AppKit
import Foundation

/// TypeWhisper (https://typewhisper.com) as a local transcription engine. Keramik talks to it through its
/// command line tool, which finds the running app's local API (port and token) by itself:
/// `typewhisper transcribe <file> --language de --json` → `{"text": …, "duration": …, "engine": …}`.
/// The app must be running; Keramik starts it in the background once if it isn't.
enum TypeWhisper {
    static let cliCandidates = [
        "/usr/local/bin/typewhisper",
        "/opt/homebrew/bin/typewhisper",
        "/Applications/TypeWhisper.app/Contents/MacOS/typewhisper-cli",
    ]
    static let appURL = URL(fileURLWithPath: "/Applications/TypeWhisper.app")

    static var cliPath: String? {
        cliCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var isInstalled: Bool { cliPath != nil }

    static var isAppRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.typewhisper.mac" }
    }

    struct Result: Decodable, Equatable {
        var text: String
        var duration: Double?
        var engine: String?
        var model: String?
        var processingTime: Double?

        enum CodingKeys: String, CodingKey {
            case text, duration, engine, model
            case processingTime = "processing_time"
        }
    }

    enum Failure: LocalizedError, Equatable {
        case notInstalled
        case notRunning(String)
        case failed(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .notInstalled:
                return "TypeWhisper ist nicht installiert (erwartet: /Applications/TypeWhisper.app mit dem Befehl „typewhisper“)."
            case .notRunning(let detail):
                return "TypeWhisper läuft nicht oder ist nicht erreichbar. Starte die App TypeWhisper. (\(detail))"
            case .failed(let detail):
                return "TypeWhisper konnte nicht transkribieren: \(detail)"
            case .timedOut:
                return "TypeWhisper hat nicht rechtzeitig geantwortet."
            }
        }
    }

    /// Parses the CLI's `--json` output. Empty text is a valid answer (silence).
    static func parse(_ data: Data) throws -> Result {
        do { return try JSONDecoder().decode(Result.self, from: data) } catch {
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw Failure.failed(text.isEmpty ? "Unlesbare Antwort." : String(text.prefix(200)))
        }
    }

    /// Classifies a failed CLI run: connection problems mean the app isn't running (worth starting it).
    static func failure(exitCode: Int32, stderr: String) -> Failure {
        let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = message.lowercased()
        let offline = ["not running", "could not connect", "connection refused", "no server", "läuft nicht",
                       "auto-detect", "server not found", "couldn't connect", "unreachable"]
        if offline.contains(where: lower.contains) { return .notRunning(String(message.prefix(160))) }
        return .failed(message.isEmpty ? "Exit-Code \(exitCode)" : String(message.prefix(240)))
    }

    /// Transcribes one audio file (m4a, wav, caf …). Starts TypeWhisper once if it isn't running.
    static func transcribe(fileURL: URL, language: String?, timeout: TimeInterval = 180) async throws -> Result {
        guard let cli = cliPath else { throw Failure.notInstalled }
        var args = ["transcribe", fileURL.path, "--json"]
        if let language, !language.isEmpty { args += ["--language", language] }
        do {
            return try parse(try await run(cli, args, timeout: timeout))
        } catch Failure.notRunning where !isAppRunning {
            await launchAndWait()
            return try parse(try await run(cli, args, timeout: timeout))
        }
    }

    /// `typewhisper status --json`: ready, plus the engine/model it will use.
    static func status() async -> (ready: Bool, detail: String) {
        guard let cli = cliPath else { return (false, Failure.notInstalled.localizedDescription) }
        do {
            let data = try await run(cli, ["status", "--json"], timeout: 5)
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let state = json["status"] as? String ?? "?"
            let model = json["model"] as? String ?? json["engine"] as? String ?? ""
            return (state == "ready", state == "ready" ? "Bereit · \(model)" : "Status: \(state) \(model)")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    /// Opens TypeWhisper in the background and gives its local API a moment to come up.
    static func launchAndWait() async {
        guard FileManager.default.fileExists(atPath: appURL.path) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        for _ in 0..<16 {
            try? await Task.sleep(for: .milliseconds(500))
            if await status().ready { return }
        }
    }

    /// Runs the CLI off the main thread and returns stdout. Non-zero exit → classified failure.
    /// Both pipes are drained while it runs, so a large answer can never block the process.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                do { try process.run() } catch {
                    continuation.resume(throwing: Failure.failed(error.localizedDescription))
                    return
                }
                var timedOut = false
                let watchdog = DispatchWorkItem {
                    if process.isRunning { timedOut = true; process.terminate() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
                var stderrData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    stderrData = err.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let stdout = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()
                watchdog.cancel()
                if timedOut { continuation.resume(throwing: Failure.timedOut); return }
                if process.terminationStatus == 0 {
                    continuation.resume(returning: stdout)
                } else {
                    let stderr = String(data: stderrData, encoding: .utf8) ?? ""
                    let text = stderr.isEmpty ? (String(data: stdout, encoding: .utf8) ?? "") : stderr
                    continuation.resume(throwing: failure(exitCode: process.terminationStatus, stderr: text))
                }
            }
        }
    }
}
