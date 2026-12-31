import AppKit
import Darwin
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import CachePop

/// A count that closures on any thread can add to.
private nonisolated final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

/// A number a test changes while the code under test reads it from another thread.
private nonisolated final class Setting: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64
    init(_ value: Int64) { current = value }
    var value: Int64 {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

private final class PlainSettingsStore: SettingsStoring {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

/// The login item, counting each time macOS would be asked for its state.
@MainActor
private final class CountingLoginItem: AppLoginControlling {
    var current: AppLoginStatus = .disabled
    private(set) var asked = 0
    var status: AppLoginStatus {
        asked += 1
        return current
    }
    func setEnabled(_ enabled: Bool) throws { current = enabled ? .enabled : .disabled }
}

@MainActor
private final class OneScan: ApplicationManaging {
    var progress: (@MainActor @Sendable (Double) -> Void)?
    private var continuation: CheckedContinuation<[ApplicationDetails], Never>?
    func scanApplications(onProgress: @escaping @MainActor @Sendable (Double) -> Void) async -> [ApplicationDetails] {
        progress = onProgress
        return await withCheckedContinuation { continuation = $0 }
    }
    func finish() { continuation?.resume(returning: []); continuation = nil }
    func findRelatedFiles(for app: ApplicationDetails, installedBundleIDs: Set<String>?, priority: TaskPriority) async -> [ApplicationRelatedFile] { [] }
    func isRunning(_ app: ApplicationDetails) -> Bool { false }
    func quitIfRunning(_ app: ApplicationDetails) async -> Bool { true }
    func uninstall(app: ApplicationDetails, removing relatedFiles: [ApplicationRelatedFile]) async throws -> UninstallResult {
        UninstallResult(app: app, bytesFreed: 0, filesRemoved: 0, failedPaths: [])
    }
}

private nonisolated struct NoCatalog: AppCataloging {
    func installedBundleIDs() -> Set<String> { [] }
    func isKnown(bundleID: String) -> Bool { false }
}

@Suite("Resource audit, second pass: the app shell and shared pieces")
struct ResourceSecondPassShellTests {
    // MARK: Commands

    @Test func aQuietToolDoesNotKeepWakingTheReader() async throws {
        let wakes = Tally()
        let runner = ProcessCommandRunner(onWait: { wakes.add() })
        let output = try await runner.run(ToolCommand(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["1"]), timeout: 30)
        #expect(output.succeeded)
        // It used to wake every 100 ms while a tool ran: ten times for this one.
        #expect(wakes.value < 6)
    }

    @Test func aStopEndsTheWaitWhileAGrandchildHoldsTheOutputOpen() async throws {
        let fixture = try Fixture()
        let file = fixture.url("pid")
        // The background sleep keeps the output open after the tool itself is stopped. It ignores
        // SIGTERM, which may reach the whole process group, so it really is still holding it.
        let script = #"(trap '' TERM; exec /bin/sleep 20) & printf '%s' "$!" > "$CACHEPOP_TEST_PID_FILE"; exec /bin/sleep 20"#
        let command = ToolCommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                                  environment: ["CACHEPOP_TEST_PID_FILE": file.path])
        let run = Task { try await ProcessCommandRunner(stopsWhenCancelled: true).run(command, timeout: 60) }
        var pid: Int32?
        for _ in 0..<500 where pid == nil {
            pid = (try? String(contentsOf: file, encoding: .utf8)).flatMap { Int32($0) }
            if pid == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        let grandchild = try #require(pid)
        defer { kill(grandchild, SIGKILL) }
        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await run.value }
        // Over before the output closed: the grandchild still has it.
        #expect(kill(grandchild, 0) == 0)
    }

    // MARK: Free space

    @MainActor
    @Test func comingBackToCachePopReadsFreeSpaceAgainOnlyOnceItChanged() async throws {
        let fixture = try Fixture()
        let reads = Tally()
        let quickFree = Setting(400_000_000_000)
        let model = AppModel(environment: fixture.environment(),
                             settings: AppSettings(store: PlainSettingsStore(), loginItem: CountingLoginItem(), canChangeLoginItem: false),
                             history: CleanHistory(inMemory: true), notifications: SilentNotifications(),
                             fanController: InertFanController(), startupControl: DemoStartupControl(),
                             diskReader: { _ in
                                 reads.add()
                                 return DiskInfo(totalBytes: 1_000_000_000_000, availableBytes: 400_000_000_000 + Int64(reads.value))
                             },
                             freeSpaceProbe: { _ in quickFree.value })
        func settle() async throws {
            for _ in 0..<400 where model.isReadingDisk { try await Task.sleep(for: .milliseconds(5)) }
            #expect(!model.isReadingDisk)
        }

        // Nothing read yet: read.
        model.refreshDisk(onlyIfChanged: true)
        try await settle()
        #expect(reads.value == 1)

        // Back again, the disk barely changed: no new reading.
        quickFree.value += 5_000_000
        model.refreshDisk(onlyIfChanged: true)
        try await settle()
        #expect(reads.value == 1)

        // Something was deleted meanwhile: read.
        quickFree.value += 50_000_000
        model.refreshDisk(onlyIfChanged: true)
        try await settle()
        #expect(reads.value == 2)
        #expect(model.disk.availableBytes == 400_000_000_002)

        // Cleans and the five-minute check still read every time.
        model.refreshDisk()
        try await settle()
        #expect(reads.value == 3)
    }

    @Test func aReadingStandsForAMinuteWhileTheDiskStaysPut() {
        let read = Date(timeIntervalSince1970: 1_800_000_000)
        let mark = AppModel.DiskReadingMark(date: read, probe: 200_000_000_000)
        #expect(AppModel.diskUnchanged(since: mark, probe: 200_000_000_000 + 9_999_999, now: read.addingTimeInterval(30)))
        #expect(!AppModel.diskUnchanged(since: mark, probe: 200_000_000_000 - 10_000_000, now: read.addingTimeInterval(30)))
        #expect(!AppModel.diskUnchanged(since: mark, probe: 200_000_000_000, now: read.addingTimeInterval(AppModel.diskRecheckInterval)))
        // A clock set back, or no quick figure on either side: read.
        #expect(!AppModel.diskUnchanged(since: mark, probe: 200_000_000_000, now: read.addingTimeInterval(-5)))
        #expect(!AppModel.diskUnchanged(since: mark, probe: nil, now: read))
        #expect(!AppModel.diskUnchanged(since: AppModel.DiskReadingMark(date: read, probe: nil), probe: 1, now: read))
    }

    // MARK: Open at login

    @MainActor
    @Test func theLoginSwitchAsksMacOSOnlyWhenItMayHaveChanged() {
        let login = CountingLoginItem()
        let settings = AppSettings(store: PlainSettingsStore(), loginItem: login, canChangeLoginItem: true)

        // The General tab redrawing.
        for _ in 0..<5 { #expect(!settings.opensAtLogin) }
        #expect(login.asked == 1)

        // Turned on in System Settings, then back in CachePop: asked again when next shown.
        login.current = .enabled
        settings.refreshLoginItem()
        #expect(login.asked == 1)
        #expect(settings.opensAtLogin)
        #expect(settings.opensAtLogin)
        #expect(login.asked == 2)

        // Switched off here: asked once, after the change.
        settings.opensAtLogin = false
        #expect(!settings.opensAtLogin)
        #expect(login.asked == 3)
    }

    // MARK: Icons

    @Test func plainFilesShareTheirTypesIconAndEverythingElseKeepsItsOwn() throws {
        let fixture = try Fixture()
        let first = try fixture.file("Downloads/one.zip", bytes: 4)
        let second = try fixture.file("Downloads/two.zip", bytes: 4)
        let notes = try fixture.file("Downloads/notes.txt", bytes: 4)
        let custom = try fixture.file("Downloads/custom.zip", bytes: 4)
        let folder = try fixture.dir("Downloads/Folder")
        let link = fixture.url("Downloads/link.zip")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        // Finder's "has a custom icon" flag.
        let finderInfo: [UInt8] = (0..<32).map { $0 == 8 ? 0x04 : 0 }
        #expect(setxattr(custom.path, "com.apple.FinderInfo", finderInfo, 32, 0, 0) == 0)

        #expect(IconCache.typeIcon(forFile: first.path, fallback: .item) == UTType(filenameExtension: "zip"))
        #expect(IconCache.typeIcon(forFile: notes.path, fallback: .item) == UTType(filenameExtension: "txt"))
        #expect(IconCache.typeIcon(forFile: custom.path, fallback: .item) == nil)
        #expect(IconCache.typeIcon(forFile: folder.path, fallback: .item) == nil)
        #expect(IconCache.typeIcon(forFile: link.path, fallback: .item) == nil)
        #expect(IconCache.typeIcon(forFile: fixture.url("gone.zip").path, fallback: .applicationBundle) == .applicationBundle)

        // Other tests may empty the cache at any moment, so give it a few tries.
        let shared = (0..<5).contains { _ in
            IconCache.icon(forFile: first.path, points: 28) === IconCache.icon(forFile: second.path, points: 28)
        }
        #expect(shared, "One bitmap serves every plain file of a type")
        let zip = IconCache.icon(forFile: first.path, points: 28)
        #expect(IconCache.icon(forFile: notes.path, points: 28) !== zip)
        #expect(IconCache.icon(forFile: custom.path, points: 28) !== zip)
    }

    // MARK: Applications

    @Test func appScanProgressOnlyMovesInWholePercent() {
        #expect(!AppsViewModel.changesShownPercent(from: 0, to: 0.004))
        #expect(AppsViewModel.changesShownPercent(from: 0.004, to: 0.01))
        #expect(AppsViewModel.changesShownPercent(from: 0.999, to: 1))
        #expect(!AppsViewModel.changesShownPercent(from: 0, to: 0))
    }

    @MainActor
    @Test func scanningHundredsOfAppsRedrawsTheRingAtMostAHundredTimes() async throws {
        let engine = OneScan()
        let model = AppsViewModel(engine: engine, catalog: NoCatalog())
        model.scan()
        for _ in 0..<200 where engine.progress == nil { try await Task.sleep(for: .milliseconds(5)) }
        let report = try #require(engine.progress)
        var shown: [Double] = []
        for app in 0...700 {
            report(Double(app) / 700)
            if shown.last != model.scanProgress { shown.append(model.scanProgress) }
        }
        #expect(shown.count <= 101)
        #expect(model.scanProgress == 0.5)
        engine.finish()
        for _ in 0..<200 where !model.hasScanned { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.hasScanned && model.scanProgress == 1)
    }
}
