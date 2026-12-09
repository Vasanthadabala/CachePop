import AppKit
import Darwin
import Foundation

/// Turning a launch daemon on or off, which needs an administrator's password.
///
/// AppleScript shows macOS's password prompt, but holds its thread until the change is made, and
/// `NSAppleScript` belongs on the main thread. Run by CachePop itself, it froze the window and
/// menu bar, and stopped the check that hands fans back when the Mac gets hot. So a second copy
/// of CachePop's program runs it (`DaemonSwitchProcess`). To macOS that copy is the same app, so
/// the prompt still names CachePop, where `osascript` would put its own name.
nonisolated struct DaemonSwitch: Equatable, Sendable {
    /// What tells the second copy to make a change instead of opening the app.
    static let argument = "--switch-daemon"
    private static let folder = "/Library/LaunchDaemons/"

    let label: String
    let path: String
    let on: Bool

    /// nil unless it's a plain label and a property list directly inside /Library/LaunchDaemons.
    init?(label: String, path: String, on: Bool) {
        let name = path.dropFirst(Self.folder.count)
        guard LiveStartupControl.isSafeLabel(label), LiveStartupControl.isSafePath(path),
              path.hasPrefix(Self.folder), !name.contains("/"), name.hasSuffix(".plist") else { return nil }
        self.label = label
        self.path = path
        self.on = on
    }

    /// The change the second copy was started for, checked again: arguments can come from anywhere.
    init?(arguments: [String]) {
        guard arguments.count == 4, arguments[0] == Self.argument, ["on", "off"].contains(arguments[1]) else { return nil }
        self.init(label: arguments[2], path: arguments[3], on: arguments[1] == "on")
    }

    var arguments: [String] { [Self.argument, on ? "on" : "off", label, path] }

    /// "Already running" or "not running" doesn't matter, so starting or stopping it can fail.
    var script: String {
        let command = on
            ? "/bin/launchctl enable system/\(label) && (/bin/launchctl bootstrap system '\(path)' 2>/dev/null; true)"
            : "/bin/launchctl disable system/\(label) && (/bin/launchctl bootout system/\(label) 2>/dev/null; true)"
        return "do shell script \"\(command)\" with administrator privileges"
    }
}


/// The second copy of CachePop: makes one `DaemonSwitch` change, then exits. It never opens the
/// app. It reports errors the way `osascript` does, for `StartupControlError.fromOsascript`, but
/// on standard output: system frameworks can write to standard error after it.
@MainActor
enum DaemonSwitchProcess {
    static let notStartedByCachePop = "Only CachePop can start this. If CachePop was just updated, quit and reopen it."
    static let refused = "CachePop won't make this change."

    /// Does nothing in an ordinary launch. Otherwise this copy ends here, whatever it was asked,
    /// so a request it refuses can't open the app a second time.
    static func runIfRequested(_ arguments: [String] = CommandLine.arguments) {
        let request = Array(arguments.dropFirst())
        guard request.first == DaemonSwitch.argument else { return }
        exit(run(request))
    }

    private static func run(_ request: [String]) -> Int32 {
        execute(DaemonSwitch(arguments: request)?.script)
    }

    /// Runs one script for the copy of CachePop that started this one, and returns the exit
    /// status. `source` is nil when the request wasn't one this copy accepts. Shared with
    /// `AdminMaintenanceProcess`, so both kinds of request are held to the same rules.
    static func execute(_ source: String?) -> Int32 {
        let parent = getppid()
        guard isSameProgram(getpid(), parent) else { return fail(notStartedByCachePop) }
        guard let source else { return fail(refused) }
        let parentExit = exitWhen(parent)
        defer { parentExit.cancel() }

        // Before AppleScript makes it an ordinary app, which would put a second CachePop in the Dock.
        NSApplication.shared.setActivationPolicy(.prohibited)

        guard let script = NSAppleScript(source: source) else { return fail("") }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        guard let error else { return EXIT_SUCCESS }
        return fail(error[NSAppleScript.errorMessage] as? String ?? "", code: error[NSAppleScript.errorNumber] as? Int ?? 0)
    }

    /// Whether two processes run the same program file. Another app can't use this copy to ask
    /// for an administrator's password in CachePop's name.
    static func isSameProgram(_ first: pid_t, _ second: pid_t) -> Bool {
        func path(_ pid: pid_t) -> String? {
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
        }
        guard let program = path(first) else { return false }
        return program == path(second)
    }

    /// Ends this copy when CachePop quits, which also closes a password prompt nobody has
    /// answered. Not on the main queue: the script holds the main thread.
    private static func exitWhen(_ parent: pid_t) -> any DispatchSourceProcess {
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
        source.setEventHandler { @Sendable in _exit(EXIT_FAILURE) }
        source.activate()
        // It may have quit before the source started watching.
        if getppid() != parent { _exit(EXIT_FAILURE) }
        return source
    }

    /// The line `osascript` writes for an error.
    static func report(_ message: String, code: Int) -> String {
        "execution error: \(message) (\(code))\n"
    }

    private static func fail(_ message: String, code: Int = 0) -> Int32 {
        FileHandle.standardOutput.write(Data(report(message, code: code).utf8))
        return EXIT_FAILURE
    }
}
