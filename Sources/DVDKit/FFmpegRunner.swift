import Foundation

public final class CancelToken {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    public init() {}

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    public func cancel() {
        lock.lock()
        cancelled = true
        let p = process
        lock.unlock()
        p?.terminate()
    }

    fileprivate func attach(_ p: Process) {
        lock.lock()
        process = p
        let already = cancelled
        lock.unlock()
        if already { p.terminate() }
    }
}

public enum FFmpegTool {
    public static let overrideKey = "ffmpegPath"

    /// Finds ffmpeg or ffprobe: a user-chosen location first, then the usual install folders, then the login shell's PATH
    /// (a GUI app does not inherit the terminal's PATH).
    public static func locate(_ name: String = "ffmpeg") -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let custom = UserDefaults.standard.string(forKey: overrideKey), !custom.isEmpty {
            let folder = (custom as NSString).deletingLastPathComponent
            candidates.append(name == "ffmpeg" ? custom : (folder as NSString).appendingPathComponent(name))
        }
        candidates += ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"].map { "\($0)/\(name)" }
        if let hit = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) { return URL(fileURLWithPath: hit) }

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", "command -v \(name)"]
        let pipe = Pipe()
        shell.standardOutput = pipe
        shell.standardError = FileHandle.nullDevice
        guard (try? shell.run()) != nil else { return nil }
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        shell.waitUntilExit()
        let path = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return fm.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
    }
}

struct RunResult {
    var status: Int32
    var stdout: Data
    var stderr: String
}

/// Shared between the pipe handlers and the termination handler; every access holds `lock`.
private final class RunState: @unchecked Sendable {
    let lock = NSLock()
    var stdout = Data()
    var stderr = Data()
    var progressBuffer = ""
    var feedError: Error?
}

enum FFmpegRunner {
    /// Runs a tool to completion. `feed` writes to the tool's stdin on a background thread; `onProgress`
    /// receives the encoded time from ffmpeg's `-progress pipe:1` output. With `frameRate`, the time is the number of
    /// frames written divided by it instead of ffmpeg's `out_time`, which stands still while a sparse stream (a subtitle
    /// track with minutes between subtitles) holds the muxer back.
    static func run(_ executable: URL, _ arguments: [String],
                    feed: ((FileHandle) throws -> Void)? = nil,
                    onProgress: ((TimeInterval) -> Void)? = nil,
                    frameRate: Double? = nil,
                    cancel: CancelToken) async throws -> RunResult {
        signal(SIGPIPE, SIG_IGN)
        let state = RunState()

        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            process.standardInput = feed == nil ? FileHandle.nullDevice : stdin
            process.standardOutput = stdout
            process.standardError = stderr

            @Sendable func consume(stdout data: Data) {
                state.lock.lock()
                state.stdout.append(data)
                var report: TimeInterval?
                if onProgress != nil {
                    state.progressBuffer += String(decoding: data, as: UTF8.self)
                    while let newline = state.progressBuffer.firstIndex(of: "\n") {
                        let line = state.progressBuffer[..<newline]
                        state.progressBuffer.removeSubrange(...newline)
                        if let frameRate {
                            if line.hasPrefix("frame="), let n = Double(line.dropFirst(6)) { report = n / frameRate }
                        } else if line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) {
                            report = us / 1_000_000
                        }
                    }
                }
                state.lock.unlock()
                if let report { onProgress?(report) }
            }

            stdout.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil } else { consume(stdout: data) }
            }
            stderr.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return }
                state.lock.lock(); state.stderr.append(data); state.lock.unlock()
            }
            process.terminationHandler = { finished in
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                consume(stdout: stdout.fileHandleForReading.readDataToEndOfFile())
                let rest = stderr.fileHandleForReading.readDataToEndOfFile()
                state.lock.lock()
                state.stderr.append(rest)
                let result = RunResult(status: finished.terminationStatus, stdout: state.stdout,
                                       stderr: String(decoding: state.stderr, as: UTF8.self))
                let feedError = state.feedError
                state.lock.unlock()
                if let feedError { continuation.resume(throwing: feedError) } else { continuation.resume(returning: result) }
            }

            do { try process.run() } catch {
                continuation.resume(throwing: error)
                return
            }
            cancel.attach(process)

            if let feed {
                let writer = stdin.fileHandleForWriting
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try feed(writer) } catch {
                        state.lock.lock(); state.feedError = error; state.lock.unlock()
                        process.terminate()
                    }
                    try? writer.close()
                }
            }
        }
    }
}
