import Foundation

/// The real Mac. Agents switch with `launchctl` in your own session (no password); daemons
/// ask macOS for an administrator password; apps go through System Events.
nonisolated struct LiveStartupControl: StartupControlling {
    var runner: any CommandRunning = ProcessCommandRunner()
    /// CachePop's own program, for `DaemonSwitchProcess`.
    var program: URL? = Bundle.main.executableURL

    private static let launchctl = URL(fileURLWithPath: "/bin/launchctl")
    private static let osascript = URL(fileURLWithPath: "/usr/bin/osascript")
    private var session: String { "gui/\(getuid())" }
    /// `launchctl print` exits with this when launchd has no job of that name in the domain.
    private static let noSuchJob: Int32 = 113

    func overrides() async -> LaunchOverrides {
        async let gui = launchctl(["print-disabled", session])
        async let system = launchctl(["print-disabled", "system"])
        return LaunchOverrides(gui: LaunchOverrides.parse(await gui?.stdout ?? ""),
                               system: LaunchOverrides.parse(await system?.stdout ?? ""))
    }

    func openAtLoginApps() async throws -> [OpenAtLoginApp] {
        let script = """
        tell application "System Events"
            set output to ""
            repeat with anItem in login items
                set output to output & (name of anItem) & tab & (path of anItem) & linefeed
            end repeat
            return output
        end tell
        """
        return OpenAtLoginApp.parse(try await systemEvents(script))
    }

    func set(_ item: LoginItem, on: Bool) async throws {
        switch item.kind {
        case .userAgent, .sharedAgent:
            guard let label = item.label, Self.isSafeLabel(label) else { throw StartupControlError.unsafe }
            let target = "\(session)/\(label)"
            guard let result = await launchctl([on ? "enable" : "disable", target]), result.succeeded else {
                throw StartupControlError.failed("launchctl couldn't turn \(item.title) \(on ? "on" : "off").")
            }
            // Start or stop it now too. "Already running" or "not running" doesn't matter.
            _ = await launchctl(on ? ["bootstrap", session, item.path] : ["bootout", target])
            // Starting also fails for a job macOS won't load, so ask launchd whether it's there.
            if on, !(await isLoaded(item)) { throw StartupControlError.notLoading }

        case .daemon:
            guard let label = item.label,
                  let change = DaemonSwitch(label: label, path: item.path, on: on) else { throw StartupControlError.unsafe }
            try await make(change)
            if on, !(await isLoaded(item)) { throw StartupControlError.notLoading }

        case .openAtLogin:
            guard Self.isSafePath(item.path) else { throw StartupControlError.unsafe }
            if on {
                _ = try await systemEvents(
                    "tell application \"System Events\" to make login item at end with properties {path:\"\(item.path)\", hidden:false}")
            } else {
                _ = try await systemEvents(Self.removeLoginItemScript(path: item.path))
                // Deleting nothing isn't an error, so check that it's gone. A list that can't be
                // read now doesn't undo a delete that went through.
                if let listed = try? await openAtLoginApps(), listed.contains(where: { $0.path == item.path }) {
                    throw StartupControlError.failed("It's still in Open at Login. \(StartupControlError.settingsPointer)")
                }
            }
        }
    }

    /// Asks launchd, without changing anything, whether it has the job. A background-only
    /// agent sits in the user's domain rather than the login session's, so both are asked.
    /// Any answer other than "no such job" counts as loaded: launchctl failing to answer must
    /// not switch the whole list off.
    func isLoaded(_ item: LoginItem) async -> Bool {
        guard item.isAgent, let label = item.label, Self.isSafeLabel(label) else { return true }
        let domains = item.kind == .daemon ? ["system"] : [session, "user/\(getuid())"]
        for domain in domains {
            guard let result = await launchctl(["print", "\(domain)/\(label)"]),
                  result.status == Self.noSuchJob else { return true }
        }
        return false
    }

    /// Makes the change in a second copy of CachePop, so waiting for the password holds up
    /// nothing here. The long timeout is for typing it; running out of time closes the prompt.
    private func make(_ change: DaemonSwitch) async throws {
        guard let program else { throw StartupControlError.failed("") }
        let output: CommandOutput
        do {
            output = try await runner.run(ToolCommand(executable: program, arguments: change.arguments), timeout: 900)
        } catch CommandError.timedOut {
            throw StartupControlError.failed("It took too long. Press ⌘R to see whether it changed.")
        } catch {
            throw StartupControlError.failed("CachePop couldn't ask for an administrator password. Quit and reopen it, then try again.")
        }
        guard output.succeeded else { throw StartupControlError.fromOsascript(output.stdout) }
    }

    private func launchctl(_ arguments: [String]) async -> CommandOutput? {
        try? await runner.run(ToolCommand(executable: Self.launchctl, arguments: arguments), timeout: 15)
    }

    /// Talks to System Events through `osascript`, off the main thread. System Events can take
    /// seconds to start, and in-process AppleScript would hold the window still meanwhile.
    /// macOS still asks on CachePop's behalf, since CachePop starts `osascript`; the long
    /// timeout leaves time to answer that question the first time.
    private func systemEvents(_ script: String) async throws -> String {
        guard let output = try? await runner.run(ToolCommand(executable: Self.osascript, arguments: ["-e", script]), timeout: 120) else {
            throw StartupControlError.failed("")
        }
        guard output.succeeded else { throw StartupControlError.fromOsascript(output.stderr) }
        return output.stdout
    }

    /// Takes an app out of Open at Login. System Events may keep its path with a trailing "/",
    /// which `OpenAtLoginApp.parse` leaves off, so both spellings are matched.
    static func removeLoginItemScript(path: String) -> String {
        "tell application \"System Events\" to delete (every login item whose (path is \"\(path)\" or path is \"\(path)/\"))"
    }

    /// launchd labels are reverse-DNS names; anything else is refused rather than escaped.
    static func isSafeLabel(_ label: String) -> Bool {
        !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// An absolute path without quotes, backslashes or line breaks, so it can sit inside the
    /// quoted strings above unchanged.
    static func isSafePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains { "\"'\\\n\r`$".contains($0) }
    }
}


/// Demo mode and the test host: remembers changes in memory and never touches the system.
nonisolated final class DemoStartupControl: StartupControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var state = LaunchOverrides()
    private var apps: [OpenAtLoginApp]

    init(apps: [OpenAtLoginApp] = []) {
        self.apps = apps
    }

    func overrides() async -> LaunchOverrides {
        lock.withLock { state }
    }

    func openAtLoginApps() async throws -> [OpenAtLoginApp] {
        lock.withLock { apps }
    }

    func set(_ item: LoginItem, on: Bool) async throws {
        try await Task.sleep(for: .milliseconds(150))
        lock.withLock {
            switch item.kind {
            case .userAgent, .sharedAgent: if let label = item.label { state.gui[label] = !on }
            case .daemon: if let label = item.label { state.system[label] = !on }
            case .openAtLogin:
                apps.removeAll { $0.path == item.path }
                if on { apps.append(OpenAtLoginApp(name: item.title, path: item.path)) }
            }
        }
    }
}
