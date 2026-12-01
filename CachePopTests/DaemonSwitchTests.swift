import Foundation
import Testing
@testable import CachePop

/// Nothing here can show a password prompt or change a daemon. Commands go to stand-ins, and the
/// only requests given to the real second copy are ones it must refuse.
@Suite("Switching launch daemons", .serialized)
@MainActor
struct DaemonSwitchTests {
    private static let plist = "/Library/LaunchDaemons/com.example.sync.plist"

    private func daemon(_ name: String = "sync", isOn: Bool = true) -> LoginItem {
        LoginItem(title: name, path: "/Library/LaunchDaemons/com.example.\(name).plist", kind: .daemon,
                  label: "com.example.\(name)", isOn: isOn)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await condition())
    }

    // MARK: What can be asked for

    @Test func onlyAPlainDaemonCanBeSwitched() throws {
        let change = try #require(DaemonSwitch(label: "com.example.sync", path: Self.plist, on: false))
        #expect(change.arguments == ["--switch-daemon", "off", "com.example.sync", Self.plist])
        #expect(DaemonSwitch(arguments: change.arguments) == change)

        for path in ["/Library/LaunchDaemons/../../tmp/evil.plist", "/Library/LaunchDaemons/sub/a.plist",
                     "/Library/LaunchAgents/a.plist", "/Library/LaunchDaemons/a.txt", "/Library/LaunchDaemons/",
                     "/Library/LaunchDaemons", "/Library/LaunchDaemons/it's.plist", "/Library/LaunchDaemons/$(id).plist",
                     "Library/LaunchDaemons/a.plist", ""] {
            #expect(DaemonSwitch(label: "com.example.sync", path: path, on: true) == nil, "\(path)")
        }
        for label in ["", "a b", "a;b", "a'b", "a/b", "$(id)", "a\nb"] {
            #expect(DaemonSwitch(label: label, path: Self.plist, on: true) == nil, "\(label)")
        }
        for arguments in [[], ["--switch-daemon"], ["--switch-daemon", "toggle", "com.example.sync", Self.plist],
                          ["--other", "on", "com.example.sync", Self.plist],
                          ["--switch-daemon", "on", "com.example.sync", Self.plist, "extra"],
                          ["--switch-daemon", "on", "com.example.sync", "/tmp/evil.plist"]] {
            #expect(DaemonSwitch(arguments: arguments) == nil, "\(arguments)")
        }
    }

    @Test func theCommandIsFixedAndAlwaysAsksForAnAdministrator() throws {
        let on = try #require(DaemonSwitch(label: "com.example.sync", path: Self.plist, on: true))
        #expect(on.script == "do shell script \"/bin/launchctl enable system/com.example.sync && (/bin/launchctl bootstrap system '\(Self.plist)' 2>/dev/null; true)\" with administrator privileges")
        let off = try #require(DaemonSwitch(label: "com.example.sync", path: Self.plist, on: false))
        #expect(off.script == "do shell script \"/bin/launchctl disable system/com.example.sync && (/bin/launchctl bootout system/com.example.sync 2>/dev/null; true)\" with administrator privileges")
    }

    // MARK: From CachePop

    private func control(_ answer: @escaping @Sendable (ToolCommand) -> CommandOutput) -> (LiveStartupControl, FakeCommandRunner) {
        let runner = FakeCommandRunner(handler: answer)
        return (LiveStartupControl(runner: runner, program: URL(fileURLWithPath: "/fake/CachePop")), runner)
    }

    @Test func cachePopRunsItsOwnProgramAndChecksTheResult() async throws {
        let (control, runner) = control { _ in CommandOutput(status: 0, stdout: "", stderr: "") }
        try await control.set(daemon(), on: false)
        #expect(runner.calls.map(\.executable.path) == ["/fake/CachePop"])
        #expect(runner.calls.first?.arguments == ["--switch-daemon", "off", "com.example.sync", Self.plist])

        try await control.set(daemon(isOn: false), on: true)
        #expect(runner.calls.dropFirst(2).first?.arguments == ["print", "system/com.example.sync"])

        let (blocked, _) = self.control { command in
            CommandOutput(status: command.executable.path == "/fake/CachePop" ? 0 : 113, stdout: "", stderr: "")
        }
        await #expect(throws: StartupControlError.notLoading) { try await blocked.set(daemon(isOn: false), on: true) }

        let unsafe = LoginItem(title: "Bad", path: "/Library/LaunchDaemons/../bad.plist", kind: .daemon, label: "com.example.bad")
        await #expect(throws: StartupControlError.unsafe) { try await control.set(unsafe, on: false) }
        #expect(runner.calls.count == 3, "A refused item runs nothing")
    }

    private struct FailingRunner: CommandRunning {
        let error: CommandError
        func run(_ command: ToolCommand, timeout: TimeInterval) async throws -> CommandOutput { throw error }
    }

    @Test func errorsComeBackAsBefore() async throws {
        for (code, message, expected) in [(-128, "User canceled.", StartupControlError.cancelled),
                                          (-1743, "Not allowed.", .notAllowed),
                                          (1, "Two\nlines.", .failed("Two\nlines.")),
                                          (0, "", .failed(""))] {
            let report = DaemonSwitchProcess.report(message, code: code)
            let (control, _) = control { _ in
                CommandOutput(status: 1, stdout: report, stderr: "Something a framework printed\n")
            }
            await #expect(throws: expected) { try await control.set(daemon(), on: false) }
        }
        for error in [CommandError.timedOut, .launchFailed("gone")] {
            let control = LiveStartupControl(runner: FailingRunner(error: error), program: URL(fileURLWithPath: "/fake/CachePop"))
            await #expect { try await control.set(daemon(), on: false) } throws: { error in
                guard case StartupControlError.failed(let text) = error else { return false }
                return !text.isEmpty
            }
        }
    }

    // MARK: While the password prompt is open

    private struct Listing: LoginItemsListing {
        let items: [LoginItem]
        nonisolated func agents(overrides: LaunchOverrides) async -> [LoginItem] { items }
        nonisolated func apps(_ openAtLogin: [OpenAtLoginApp], remembering paths: [String]) async -> LoginAppListing {
            LoginAppListing(items: [], remembered: [])
        }
    }

    /// A real process stands in for the second copy, as if its prompt were still open, until the
    /// test lets it finish. If the main thread waited for it, the test never could, so the
    /// process would give up by itself and the first check below would fail.
    @Test func theFanCheckStillRunsWhileAProcessWaitsForAPassword() async throws {
        let fixture = try Fixture()
        let started = fixture.url("started"), answered = fixture.url("answered")
        let program = fixture.url("waits")
        try """
        #!/bin/sh
        touch '\(started.path)'
        i=0
        while [ ! -e '\(answered.path)' ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done
        """.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)

        let item = daemon()
        let model = LoginItemsViewModel(control: PromptOnly(live: LiveStartupControl(program: program)), listing: Listing(items: [item]))
        model.scan()
        try await waitUntil { model.hasScanned }
        let controller = RecordingFanController()
        let fans = FanControlViewModel(controller: controller)
        await fans.apply([FanSample(index: 0, rpm: 2_000, minimum: 1_200, maximum: 5_800)])
        try #require(fans.mode == .custom)

        model.set(item, on: false)
        try await waitUntil { FileManager.default.fileExists(atPath: started.path) }
        #expect(model.busyIDs == [item.id], "Still waiting for the password")
        fans.receive(SystemSnapshot(temperatures: TemperatureSample(chip: 96, chipMax: 96)), thermalState: .nominal)
        try await waitUntil { fans.mode == .automatic }
        #expect(model.busyIDs == [item.id], "The fans went back before anyone answered")

        try Data().write(to: answered)
        try await waitUntil { model.busyIDs.isEmpty }
        #expect(model.items.first?.isOn == false && model.message == nil)
    }

    /// The real control for switching; nothing is read from the real system.
    private struct PromptOnly: StartupControlling {
        let live: LiveStartupControl
        func overrides() async -> LaunchOverrides { LaunchOverrides() }
        func openAtLoginApps() async throws -> [OpenAtLoginApp] { [] }
        func set(_ item: LoginItem, on: Bool) async throws { try await live.set(item, on: on) }
    }

    private actor HeldControl: StartupControlling {
        private(set) var switched: [String] = []
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func finishOne() { if !waiting.isEmpty { waiting.removeFirst().resume() } }
        func overrides() async -> LaunchOverrides { LaunchOverrides() }
        func openAtLoginApps() async throws -> [OpenAtLoginApp] { [] }
        func set(_ item: LoginItem, on: Bool) async throws {
            switched.append(item.title)
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    @Test func onlyOnePasswordPromptCanBeOpen() async throws {
        let first = daemon("first"), second = daemon("second")
        let agent = LoginItem(title: "agent", path: "/fixture/agent.plist", kind: .userAgent, label: "com.example.agent")
        let control = HeldControl()
        let model = LoginItemsViewModel(control: control, listing: Listing(items: [first, second, agent]))
        model.scan()
        try await waitUntil { model.hasScanned }

        model.set(first, on: false)
        #expect(model.isLocked(second) && !model.isLocked(agent) && !model.isLocked(first))
        model.set(second, on: false)
        model.set(agent, on: false)
        try await waitUntil { await control.switched.count == 2 }
        #expect(await Set(control.switched) == ["first", "agent"], "Agents need no password, so they don't wait")
        #expect(model.items.first { $0.id == second.id }?.isOn == true)

        await control.finishOne()
        await control.finishOne()
        try await waitUntil { model.busyIDs.isEmpty }
        #expect(!model.isLocked(second))
        model.set(second, on: false)
        try await waitUntil { await control.switched.last == "second" }
        await control.finishOne()
        try await waitUntil { model.busyIDs.isEmpty }
    }

    // MARK: The second copy

    @Test func anotherProgramIsNotMistakenForCachePop() {
        #expect(DaemonSwitchProcess.isSameProgram(getpid(), getpid()))
        #expect(!DaemonSwitchProcess.isSameProgram(getpid(), 1))
        #expect(!DaemonSwitchProcess.isSameProgram(-1, -1), "Two processes that can't be read don't match")
    }

    /// The real program, with requests it must refuse even if its other check failed.
    @Test func theSecondCopyRefusesAndExitsWithoutOpeningTheApp() async throws {
        let program = try #require(Bundle.main.executableURL)
        let request = [DaemonSwitch.argument, "off", "com.example.sync", "/tmp/not-a-daemon.plist"]
        try #require(DaemonSwitch(arguments: request) == nil)
        // `env -i` leaves out the test runner's settings, and is replaced by the program.
        func run(_ executable: String, _ arguments: [String]) async throws -> CommandOutput {
            try await ProcessCommandRunner().run(ToolCommand(executable: URL(fileURLWithPath: executable), arguments: arguments), timeout: 30)
        }

        let fromCachePop = try await run("/usr/bin/env", ["-i", program.path] + request)
        #expect(fromCachePop.status == EXIT_FAILURE)
        #expect(StartupControlError.fromOsascript(fromCachePop.stdout) == .failed(DaemonSwitchProcess.refused))

        // The shell stays running as its parent.
        let fromShell = try await run("/usr/bin/env", ["-i", "/bin/sh", "-c", "\"$0\" \"$@\"; exit $?", program.path] + request)
        #expect(fromShell.status == EXIT_FAILURE)
        #expect(StartupControlError.fromOsascript(fromShell.stdout) == .failed(DaemonSwitchProcess.notStartedByCachePop))
    }
}
