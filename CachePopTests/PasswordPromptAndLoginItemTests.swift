import Foundation
import Testing
@testable import CachePop

/// Finishes each switch when told to, so a test can look at the page while one is still running.
private actor HeldSwitches: StartupControlling {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var pending: Int { waiting.count }
    func finishOne() { if !waiting.isEmpty { waiting.removeFirst().resume() } }
    func overrides() async -> LaunchOverrides { LaunchOverrides() }
    func openAtLoginApps() async throws -> [OpenAtLoginApp] { [] }
    func set(_ item: LoginItem, on: Bool) async throws {
        await withCheckedContinuation { waiting.append($0) }
    }
}

private struct FixedListing: LoginItemsListing {
    let items: [LoginItem]
    func agents(overrides: LaunchOverrides) async -> [LoginItem] { items }
    func apps(_ openAtLogin: [OpenAtLoginApp], remembering paths: [String]) async -> LoginAppListing {
        LoginAppListing(items: [], remembered: [])
    }
}

/// Finishes each job when told to.
private final class HeldJobs: MaintenanceRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<MaintenanceOutcome, Never>] = []
    private var started: [MaintenanceTaskID] = []
    var runs: [MaintenanceTaskID] { lock.withLock { started } }

    func run(_ task: MaintenanceTaskID) async -> MaintenanceOutcome {
        await withCheckedContinuation { continuation in
            lock.withLock {
                started.append(task)
                waiting.append(continuation)
            }
        }
    }

    func finish(_ outcome: MaintenanceOutcome = .done) {
        lock.withLock { waiting.isEmpty ? nil : waiting.removeFirst() }?.resume(returning: outcome)
    }
}

/// Nothing here shows a password prompt or changes the system: switches and jobs go to stand-ins.
@Suite("Password prompts across sections, and Login Items' switches")
@MainActor
struct PasswordPromptAndLoginItemTests {
    private let daemon = LoginItem(title: "sync", path: "/Library/LaunchDaemons/com.example.sync.plist", kind: .daemon,
                                   label: "com.example.sync")
    private let agent = LoginItem(title: "agent", path: "/fixture/agent.plist", kind: .userAgent, label: "com.example.agent")

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await condition(), "It did not get that far.")
    }

    @Test func maintenanceWaitsWhileAnotherSectionAsksForAPassword() async throws {
        let runner = HeldJobs()
        let model = MaintenanceViewModel(runner: runner)
        var elsewhere = true
        model.isPasswordPromptOpenElsewhere = { elsewhere }
        let dns = MaintenanceTask.task(.flushDNS), quickLook = MaintenanceTask.task(.resetQuickLook)

        #expect(model.isWaitingForPrompt(dns) && !model.isWaitingForPrompt(quickLook))
        model.request(dns)
        #expect(!model.isBusy && runner.runs.isEmpty, "Refused while the other prompt is open")
        model.request(quickLook)
        try await waitUntil { runner.runs == [.resetQuickLook] }
        #expect(!model.isAskingForPassword, "It runs as you, with no prompt")
        runner.finish()
        try await waitUntil { !model.isBusy }

        elsewhere = false
        model.request(dns)
        try await waitUntil { runner.runs.count == 2 }
        #expect(model.isAskingForPassword)
        runner.finish()
        try await waitUntil { !model.isBusy }
        #expect(!model.isAskingForPassword && model.state(for: dns) == .done)
    }

    @Test func daemonsWaitWhileAnotherSectionAsksForAPassword() async throws {
        let control = HeldSwitches()
        let model = LoginItemsViewModel(control: control, listing: FixedListing(items: [daemon, agent]))
        var elsewhere = true
        model.isPasswordPromptOpenElsewhere = { elsewhere }
        model.scan()
        try await waitUntil { model.hasScanned }

        #expect(model.isLocked(daemon) && !model.isLocked(agent) && model.daemonsWaitForPrompt)
        #expect(model.lockReason(for: daemon) != nil && model.lockReason(for: agent) == nil)
        model.set(daemon, on: false)
        #expect(model.busyIDs.isEmpty && model.items.first { $0.id == daemon.id }?.isOn == true, "Refused")

        elsewhere = false
        #expect(!model.isLocked(daemon) && !model.daemonsWaitForPrompt)
        model.set(daemon, on: false)
        #expect(model.isAskingForPassword)
        try await waitUntil { await control.pending == 1 }
        await control.finishOne()
        try await waitUntil { model.busyIDs.isEmpty }
        #expect(!model.isAskingForPassword && model.items.first { $0.id == daemon.id }?.isOn == false)
    }

    @Test func comingBackWhileASwitchRunsKeepsThePage() async throws {
        let control = HeldSwitches()
        let model = LoginItemsViewModel(control: control, listing: FixedListing(items: [agent]))
        model.scan()
        try await waitUntil { model.hasScanned }

        model.set(agent, on: false)
        try await waitUntil { await control.pending == 1 }
        model.resetForNavigation()
        #expect(model.hasScanned, "The reset waits for the switch")
        model.cancelPendingReset()
        await control.finishOne()
        try await waitUntil { model.busyIDs.isEmpty }
        #expect(model.hasScanned && model.items.first?.isOn == false)

        // Leaving without coming back still clears the page once the switch is done.
        let off = try #require(model.items.first)
        model.set(off, on: true)
        try await waitUntil { await control.pending == 1 }
        model.resetForNavigation()
        await control.finishOne()
        try await waitUntil { model.busyIDs.isEmpty }
        #expect(!model.hasScanned && model.items.isEmpty)
    }

    @Test func turningAnAppOffMatchesBothSpellingsAndChecksItsGone() async throws {
        let path = "/Applications/Dropbox.app"
        let app = LoginItem(title: "Dropbox", path: path, kind: .openAtLogin, appPath: path)
        // System Events keeps it, listed with a trailing "/".
        let kept = FakeCommandRunner { command in
            let script = command.arguments.last ?? ""
            return CommandOutput(status: 0, stdout: script.contains(" delete ") ? "" : "Dropbox\t\(path)/\n", stderr: "")
        }
        var control = LiveStartupControl()
        control.runner = kept
        await #expect { try await control.set(app, on: false) } throws: { error in
            guard case StartupControlError.failed(let text) = error else { return false }
            return text.contains("still in Open at Login")
        }
        let delete = try #require(kept.calls.first?.arguments.last)
        #expect(delete == LiveStartupControl.removeLoginItemScript(path: path))
        #expect(delete.contains("path is \"\(path)\"") && delete.contains("path is \"\(path)/\""))

        let gone = FakeCommandRunner { _ in CommandOutput(status: 0, stdout: "", stderr: "") }
        control.runner = gone
        try await control.set(app, on: false)
        #expect(gone.calls.count == 2, "Deleted, then checked")
    }
}
