import AppKit
import Darwin
import Foundation

/// Runs a tool with `Process`, draining stdout and stderr concurrently so large outputs
/// (simctl's JSON can be hundreds of kilobytes) never fill the pipe and deadlock.
nonisolated struct ProcessCommandRunner: CommandRunning {
    /// Terminates the tool when the waiting task is cancelled (a scan the user cancelled)
    /// instead of letting it run on to its timeout. Throws `CancellationError` then.
    var stopsWhenCancelled = false
    /// A malformed or noisy tool must not grow the app without bound.
    var maximumOutputBytes = 16 * 1_024 * 1_024
    /// Keeps only the output lines containing this text, as they arrive, so a tool that prints
    /// megabytes to find a few lines never fills memory. The limit above then covers what's kept.
    var keepsLinesContaining: String?
    /// Below `.default`, the tool gives way to whatever the user is doing.
    var qualityOfService: QualityOfService = .default
    /// Told each time the reader goes to sleep waiting for the tool. For tests.
    var onWait: (@Sendable () -> Void)?

    func run(_ command: ToolCommand, timeout: TimeInterval) async throws -> CommandOutput {
        let running = RunningProcess()
        let stopsWhenCancelled = stopsWhenCancelled
        return try await withTaskCancellationHandler {
            try await launch(command, timeout: timeout, running: running)
        } onCancel: {
            if stopsWhenCancelled { running.stop() }
        }
    }

    private func launch(_ command: ToolCommand, timeout: TimeInterval, running: RunningProcess) async throws -> CommandOutput {
        let outputLimit = max(1, maximumOutputBytes)
        let lineText = keepsLinesContaining
        let qualityOfService = qualityOfService
        let onWait = onWait
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                func execute() throws -> CommandOutput {
                    guard timeout.isFinite, timeout > 0 else { throw CommandError.timedOut }
                    let process = Process()
                    let deadline = DispatchTime.now() + timeout
                    process.executableURL = command.executable
                    process.arguments = command.arguments
                    process.qualityOfService = qualityOfService
                    if !command.environment.isEmpty {
                        process.environment = ProcessInfo.processInfo.environment
                            .merging(command.environment) { _, new in new }
                    }
                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    process.standardOutput = outPipe
                    process.standardError = errPipe
                    process.standardInput = FileHandle.nullDevice
                    let finished = DispatchSemaphore(value: 0)
                    process.terminationHandler = { _ in finished.signal() }
                    defer {
                        // No readDataToEndOfFile workers remain blocked on inherited pipes.
                        try? outPipe.fileHandleForReading.close()
                        try? errPipe.fileHandleForReading.close()
                        try? outPipe.fileHandleForWriting.close()
                        try? errPipe.fileHandleForWriting.close()
                        if process.isRunning {
                            process.terminate()
                            if finished.wait(timeout: .now() + .milliseconds(200)) == .timedOut,
                               process.isRunning {
                                // This is only the child we launched, and only after SIGTERM failed.
                                kill(process.processIdentifier, SIGKILL)
                                _ = finished.wait(timeout: .now() + .seconds(1))
                            }
                        }
                    }
                    guard !running.wasStopped else { throw CancellationError() }
                    do { try process.run() }
                    catch { throw CommandError.launchFailed(error.localizedDescription) }
                    running.started(process)
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForWriting.close()
                    return try Self.collect(
                        process: process, stdout: outPipe.fileHandleForReading.fileDescriptor,
                        stderr: errPipe.fileHandleForReading.fileDescriptor, deadline: deadline,
                        finished: finished, running: running, outputLimit: outputLimit,
                        filter: lineText.flatMap(LineFilter.init), onWait: onWait
                    )
                }
                // Finish closing pipes and reaping the child before callers can launch another.
                continuation.resume(with: Result { try execute() })
            }
        }
    }

    /// One bounded reader owns both nonblocking descriptors. Closing them on return
    /// releases all reader resources even if a grandchild keeps its pipe ends open.
    ///
    /// While the tool's output is open, the reader sleeps until output arrives, the output closes,
    /// the run is stopped or the deadline passes. It used to wake every 100 ms to look for a stop:
    /// 9,000 wakeups for a password prompt left open 15 minutes, and 10 a second for any tool.
    private static func collect(
        process: Process, stdout: Int32, stderr: Int32, deadline: DispatchTime,
        finished: DispatchSemaphore, running: RunningProcess, outputLimit: Int, filter: LineFilter?,
        onWait: (@Sendable () -> Void)? = nil
    ) throws -> CommandOutput {
        var filter = filter
        for descriptor in [stdout, stderr] {
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
                throw CommandError.outputReadFailed(errno)
            }
        }
        // The tool's two outputs, then the pipe `RunningProcess.stop()` writes to, so a stop
        // wakes the reader at once even when a grandchild keeps the outputs open. `poll` skips a
        // negative descriptor.
        let outputs = 0..<2
        var streams = [pollfd(fd: stdout, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: stderr, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: running.wakeDescriptor, events: Int16(POLLIN), revents: 0)]
        // Without that pipe (no descriptor was free), look for a stop every 100 ms as before.
        let longestWait: UInt64 = running.wakeDescriptor >= 0 ? UInt64(Int32.max) : 100
        var output = [Data(), Data()]
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            if running.wasStopped { throw CancellationError() }
            let outputsClosed = outputs.allSatisfy { streams[$0].fd < 0 }
            if outputsClosed, !process.isRunning { break }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw CommandError.timedOut }
            let remaining = max((deadline.uptimeNanoseconds - now) / 1_000_000, 1)
            onWait?()
            if outputsClosed {
                // Closed its output but not exited yet: a moment, as it exits.
                _ = finished.wait(timeout: .now() + .milliseconds(Int(min(remaining, 100))))
                continue
            }
            let ready = poll(&streams, nfds_t(streams.count), Int32(min(remaining, longestWait)))
            if ready < 0 {
                if errno == EINTR { continue }
                throw CommandError.outputReadFailed(errno)
            }
            // Only `stop()` writes to it, and the check at the top then ends the run. Emptied
            // anyway, so it can never keep the reader awake.
            if streams[2].revents != 0, !running.wasStopped { running.drainWakeups() }
            for index in outputs where streams[index].fd >= 0 && streams[index].revents != 0 {
                let count = buffer.withUnsafeMutableBytes { bytes in
                    Darwin.read(streams[index].fd, bytes.baseAddress!, bytes.count)
                }
                if count > 0 {
                    if index == 0, filter != nil {
                        filter?.append(buffer.prefix(count))
                        guard (filter?.count ?? 0) <= outputLimit - output[1].count else {
                            throw CommandError.outputLimitExceeded
                        }
                    } else {
                        guard count <= outputLimit - output[0].count - output[1].count - (filter?.count ?? 0) else {
                            throw CommandError.outputLimitExceeded
                        }
                        output[index].append(contentsOf: buffer.prefix(count))
                    }
                } else if count == 0 {
                    streams[index].fd = -1
                } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                    throw CommandError.outputReadFailed(errno)
                }
            }
        }
        if var filter { output[0] = filter.finish() }
        return CommandOutput(status: process.terminationStatus,
                             stdout: String(decoding: output[0], as: UTF8.self),
                             stderr: String(decoding: output[1], as: UTF8.self))
    }

    /// Keeps the lines that contain some text. Holds those and the line still arriving.
    struct LineFilter {
        private static let newline = UInt8(ascii: "\n")
        private let text: Data
        private var kept = Data()
        private var partial = Data()

        /// nil for empty text, which every line would contain.
        init?(_ text: String) {
            guard !text.isEmpty else { return nil }
            self.text = Data(text.utf8)
        }

        /// How many bytes it's holding.
        var count: Int { kept.count + partial.count }

        mutating func append(_ bytes: some Collection<UInt8>) {
            partial.append(contentsOf: bytes)
            guard let end = partial.lastIndex(of: Self.newline) else { return }
            var lines = partial[...end]
            while let match = lines.range(of: text) {
                let start = lines[..<match.lowerBound].lastIndex(of: Self.newline).map { $0 + 1 } ?? lines.startIndex
                let stop = lines[match.upperBound...].firstIndex(of: Self.newline).map { $0 + 1 } ?? lines.endIndex
                kept.append(lines[start..<stop])
                lines = lines[stop...]
            }
            partial = Data(partial[(end + 1)...])
        }

        /// Everything kept, including a last line with no newline after it.
        mutating func finish() -> Data {
            if !partial.isEmpty { append(CollectionOfOne(Self.newline)) }
            return kept
        }
    }

    /// The launched tool, so cancellation (from another thread) can stop it. Lock-protected.
    nonisolated private final class RunningProcess: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        /// The read end of a pipe `stop()` writes to, which the reader waits on with the tool's
        /// output. -1 when no pipe could be made. Both ends close when this object goes, so they
        /// stay open for as long as anything can call `stop()`.
        let wakeDescriptor: Int32
        private let wakeWriter: Int32

        init() {
            var ends: [Int32] = [-1, -1]
            if Darwin.pipe(&ends) == 0 {
                for end in ends {
                    _ = fcntl(end, F_SETFL, fcntl(end, F_GETFL) | O_NONBLOCK)
                    _ = fcntl(end, F_SETFD, FD_CLOEXEC)
                }
            } else {
                ends = [-1, -1]
            }
            wakeDescriptor = ends[0]
            wakeWriter = ends[1]
        }

        deinit {
            if wakeDescriptor >= 0 { Darwin.close(wakeDescriptor) }
            if wakeWriter >= 0 { Darwin.close(wakeWriter) }
        }

        /// Records the launched tool, stopping it at once if cancellation came first.
        func started(_ process: Process) {
            lock.withLock {
                self.process = process
                if cancelled { terminate() }
            }
        }

        func stop() {
            lock.withLock {
                cancelled = true
                terminate()
                guard wakeWriter >= 0 else { return }
                var byte: UInt8 = 1
                _ = Darwin.write(wakeWriter, &byte, 1)
            }
        }

        /// Empties the wake pipe.
        func drainWakeups() {
            guard wakeDescriptor >= 0 else { return }
            var bytes = [UInt8](repeating: 0, count: 16)
            while Darwin.read(wakeDescriptor, &bytes, 16) > 0 {}
        }

        /// True when the tool was terminated because of cancellation.
        var wasStopped: Bool { lock.withLock { cancelled } }

        private func terminate() {
            guard let process, process.isRunning else { return }
            process.terminate()
        }
    }
}

// MARK: - Running processes


/// Reads the process list with `ps` and running apps from `NSWorkspace`.
nonisolated struct LiveProcessInspector: ProcessInspecting {
    var runner: any CommandRunning = ProcessCommandRunner()

    func snapshot() async -> ProcessSnapshot {
        let ps = URL(fileURLWithPath: "/bin/ps")
        let names = try? await runner.run(ToolCommand(executable: ps, arguments: ["-axo", "comm="]), timeout: 10)
        let lines = try? await runner.run(ToolCommand(executable: ps, arguments: ["-axww", "-o", "args="]), timeout: 10)
        // Only what AppKit has to answer on the main thread is read there.
        let apps = await MainActor.run {
            NSWorkspace.shared.runningApplications.compactMap { app -> RunningApp? in
                guard !app.isTerminated, let id = app.bundleIdentifier else { return nil }
                return RunningApp(identifier: id, name: app.localizedName, bundleURL: app.bundleURL)
            }
        }
        return await Self.snapshot(names: names?.succeeded == true ? names?.stdout : nil,
                                   commandLines: lines?.succeeded == true ? lines?.stdout : nil, apps: apps)
    }

    /// A running app as AppKit reports it, before its path is resolved.
    nonisolated struct RunningApp: Sendable {
        let identifier: String
        let name: String?
        let bundleURL: URL?
    }

    /// Splits `ps`'s output and resolves each app's location, off the caller's actor: resolving
    /// links reads every folder in each path, for a few hundred running apps, and this runs
    /// whenever an app opens or quits while a review is showing.
    @concurrent
    static func snapshot(names: String?, commandLines: String?, apps: [RunningApp]) async -> ProcessSnapshot {
        var snapshot = ProcessSnapshot(executableListAvailable: false, commandLinesAvailable: false)
        if let names {
            snapshot.executableListAvailable = true
            snapshot.executableNames = Set(
                names
                    .split(separator: "\n")
                    .map { URL(fileURLWithPath: $0.trimmingCharacters(in: .whitespaces)).lastPathComponent }
            )
        }
        if let commandLines {
            snapshot.commandLinesAvailable = true
            snapshot.commandLines = commandLines.split(separator: "\n").map(String.init)
        }
        for app in apps {
            let id = app.identifier.lowercased()
            snapshot.runningAppBundleIDs.insert(id)
            if snapshot.runningAppNames[id] == nil { snapshot.runningAppNames[id] = app.name ?? id }
            // A missing path must keep the identifier blocked, even if another copy has a path.
            snapshot.runningAppPaths[id, default: []].insert(app.bundleURL?.resolvingSymlinksInPath().path ?? "")
        }
        return snapshot
    }
}

// MARK: - Free space


/// Reads `volumeAvailableCapacityForImportantUsage` — the figure Finder and Storage settings
/// use. `du`-style sums double-count APFS clones (simulators especially), so the cleaner
/// reports the change in this number as the real amount freed.
nonisolated struct VolumeSpaceMeter: SpaceMeasuring {
    let volumeURL: URL

    func availableBytes() -> Int64? {
        // Resource values are cached per URL instance; a fresh URL forces a new read.
        let url = URL(fileURLWithPath: volumeURL.path)
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

// MARK: - Trash


nonisolated struct FinderTrash: TrashMoving {
    func moveToTrash(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }
}

// MARK: - Tools


/// Finds `simctl` inside the selected Xcode instead of going through `/usr/bin/xcrun`, which
/// pops up the "install developer tools" dialog on Macs without Xcode.
nonisolated struct LiveToolLocator: ToolLocating {
    var runner: any CommandRunning = ProcessCommandRunner()

    func locate() async -> ToolPaths {
        var paths = ToolPaths()

        let xcodeSelect = ToolCommand(executable: URL(fileURLWithPath: "/usr/bin/xcode-select"), arguments: ["-p"])
        if let output = try? await runner.run(xcodeSelect, timeout: 10), output.succeeded {
            let developerDir = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let simctl = URL(fileURLWithPath: developerDir).appendingPathComponent("usr/bin/simctl")
            if FileManager.default.isExecutableFile(atPath: simctl.path) {
                paths.simctl = simctl
            }
        }

        for candidate in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        where FileManager.default.isExecutableFile(atPath: candidate) {
            paths.brew = URL(fileURLWithPath: candidate)
            break
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for candidate in [
            "/usr/local/bin/docker", "/opt/homebrew/bin/docker", "\(home)/.docker/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker", "\(home)/.orbstack/bin/docker"
        ] where FileManager.default.isExecutableFile(atPath: candidate) {
            paths.docker = URL(fileURLWithPath: candidate)
            break
        }

        return paths
    }
}

// MARK: - Installed apps


nonisolated struct LiveAppCatalog: AppCataloging {
    func installedBundleIDs() -> Set<String> {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser.path
        let folders = [
            "/Applications", "/Applications/Utilities", "/System/Applications",
            "/System/Applications/Utilities", "/System/Library/CoreServices", "\(home)/Applications"
        ]
        var ids = Set<String>()
        func add(_ url: URL) {
            // Read from the Info.plist: a `Bundle` for each app would be kept until CachePop quits.
            if let id = BundleInfoReader.identifier(at: url) { ids.insert(id.lowercased()) }
        }
        for folder in folders {
            guard !Task.isCancelled else { return ids }
            for child in fileManager.children(of: URL(fileURLWithPath: folder)) {
                guard !Task.isCancelled else { return ids }
                if child.pathExtension == "app" {
                    add(child)
                } else if fileManager.isDirectory(child) {
                    // One level of subfolders: "Setapp", "JetBrains Toolbox", vendor suites.
                    for nested in fileManager.children(of: child) where nested.pathExtension == "app" {
                        add(nested)
                    }
                }
            }
        }
        return ids
    }

    func isKnown(bundleID: String) -> Bool {
        applicationURLs(bundleID: bundleID).contains { FileManager.default.fileExists(atPath: $0.path) && !$0.path.contains("/.Trash/") }
    }

    /// The copies macOS has registered that are still on disk: its list can lag behind a copy
    /// that was deleted.
    func applicationURLs(bundleID: String) -> [URL] {
        let registered = LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, nil)?.takeRetainedValue() as? [URL] ?? []
        return registered.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}
