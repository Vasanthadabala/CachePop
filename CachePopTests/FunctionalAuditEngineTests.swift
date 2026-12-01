import Foundation
import Testing
@testable import CachePop

/// Clean Up must remove what it says it removes, keep what the user protected or changed, and
/// report what actually happened.
@Suite("Functional audit: Clean Up engine")
struct FunctionalAuditEngineTests {
    // MARK: Never Clean and tool-run actions

    @Test func neverCleanCoversHomebrewsCacheFolder() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Caches/Homebrew/downloads/old-version.tar.gz", bytes: 20_000)
        let simctl = FakeSimctl(brewDryRun: "==> This operation would free approximately 512.0MB of disk space.")
        let runner = simctl.runner()
        let engine = CleanupEngine(env: fixture.environment(simctl: simctl, withBrew: true, runner: runner))
        let item = try #require(await engine.scan().item("dev.homebrew"))

        var never = NeverCleanList()
        never.folders = [fixture.url("Library/Caches/Homebrew")]

        // Once the folder is on the list, brew cleanup is no longer offered…
        let filtered = await engine.scan(settings: CleanupSettings(neverClean: never))
        #expect(filtered.item("dev.homebrew") == nil)

        // …and a selection made before that isn't run.
        let report = await engine.clean([.init(item: item, action: item.defaultAction)], neverClean: never)
        #expect(report.skipped.count == 1)
        #expect(runner.mutatingCalls.isEmpty)
        #expect(fixture.exists("Library/Caches/Homebrew/downloads/old-version.tar.gz"))
    }

    @Test func neverCleanCoversASimulatorsOwnFolder() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Developer/CoreSimulator/Devices/IPHONE16/data/file")
        try fixture.file("Library/Developer/CoreSimulator/Devices/IPAD/data/file")
        try fixture.file("Library/Developer/XCTestDevices/CLONE/data/file")
        let simctl = FakeSimctl(
            devices: [FakeDevice(udid: "IPHONE16", name: "iPhone 16"), FakeDevice(udid: "IPAD", name: "iPad")],
            testingClones: [FakeDevice(udid: "CLONE", name: "Clone 1 of iPhone 16")]
        )
        let runner = simctl.runner()
        let engine = CleanupEngine(env: fixture.environment(simctl: simctl, runner: runner))
        let scanned = await engine.scan()
        let phone = try #require(scanned.item("simulators.device.IPHONE16"))
        #expect(scanned.item("simulators.testingClones.CLONE") != nil)

        // The simulator's folder is listed: only that simulator is hidden.
        var never = NeverCleanList()
        never.folders = [fixture.url("Library/Developer/CoreSimulator/Devices/IPHONE16")]
        let filtered = await engine.scan(settings: CleanupSettings(neverClean: never))
        #expect(filtered.item("simulators.device.IPHONE16") == nil)
        #expect(filtered.item("simulators.device.IPAD") != nil)

        // A selection made before the folder was listed is skipped, for Erase and for Delete.
        let report = await engine.clean([
            .init(item: phone, action: phone.action(withID: "erase")),
            .init(item: phone, action: phone.action(withID: "delete"))
        ], neverClean: never)
        #expect(report.skipped.count == 2)
        #expect(runner.mutatingCalls.isEmpty)

        // A listed folder inside the simulator can't be left alone by simctl either.
        never.folders = [fixture.url("Library/Developer/CoreSimulator/Devices/IPHONE16/data")]
        let inside = await engine.scan(settings: CleanupSettings(neverClean: never))
        #expect(inside.item("simulators.device.IPHONE16") == nil)

        // A listed folder further up covers everything a tool would remove below it.
        never.folders = [fixture.url("Library/Developer/CoreSimulator"), fixture.url("Library/Developer/XCTestDevices")]
        let above = await engine.scan(settings: CleanupSettings(neverClean: never))
        #expect(!above.allItems.contains { $0.id.hasPrefix("simulators.device.") })
        #expect(above.item("simulators.testingClones.CLONE") == nil)
    }

    @Test func aBrowserProfileAddedToNeverCleanAfterTheScanIsKeptWhole() async throws {
        let fixture = try Fixture()
        let base = "Library/Application Support/Google/Chrome"
        for profile in ["Default", "Profile 1"] {
            try fixture.file("\(base)/\(profile)/Preferences")
            for file in ["History", "History-wal"] { try fixture.file("\(base)/\(profile)/\(file)", bytes: 20_000) }
        }
        let engine = CleanupEngine(env: fixture.environment())
        let item = try #require(await engine.scan().item("browsers.chrome.history"))
        let keptBytes = fixture.size("\(base)/Profile 1/History") + fixture.size("\(base)/Profile 1/History-wal")
        var never = NeverCleanList()
        never.folders = [fixture.url("\(base)/Profile 1/History-wal")]

        let report = await engine.clean([.init(item: item, action: item.defaultAction)], neverClean: never)

        #expect(!fixture.exists("\(base)/Default/History"))
        #expect(fixture.exists("\(base)/Profile 1/History"), "A database stays together with its companion files")
        #expect(fixture.exists("\(base)/Profile 1/History-wal"))
        guard case .failed(let message, let removed)? = report.entries.first?.outcome else {
            Issue.record("Expected the kept profile to be reported"); return
        }
        #expect(message.contains("Never Clean"))
        #expect(removed == item.sizeBytes - keptBytes, "only the profile that went is counted")
    }

    // MARK: Changed since the scan

    @MainActor
    @Test func aLogWrittenAgainAfterTheScanIsKept() async throws {
        let fixture = try Fixture()
        let rewritten = try fixture.file("Library/Logs/App/rewritten.log", bytes: 20_000, modified: daysAgo(40))
        try fixture.file("Library/Logs/App/stale.log", bytes: 20_000, modified: daysAgo(40))
        let engine = CleanupEngine(env: fixture.environment())
        let result = await engine.scan()
        let logs = try #require(result.item("general.logs"))
        #expect(logs.entries.count == 2)
        let staleSize = fixture.size("Library/Logs/App/stale.log")

        // The app writes to one of them again before Clean is pressed: it's no longer an old log.
        try Data(repeating: 0xCD, count: 20_000).write(to: rewritten)

        // Selected the way the review does it, which rebuilds the item from its entries.
        let model = CleanUpViewModel(engine: engine)
        model.apply(result)
        let selections = model.selections.filter { $0.item.id == "general.logs" }
        try #require(selections.count == 1)
        let report = await engine.clean(selections)

        #expect(fixture.exists("Library/Logs/App/rewritten.log"))
        #expect(!fixture.exists("Library/Logs/App/stale.log"))
        guard case .failed(let message, let removed) = report.entries.first?.outcome else {
            Issue.record("Expected a partial result naming the file that was kept")
            return
        }
        #expect(message.contains("changed since the scan"))
        #expect(removed == staleSize)
    }

    @Test func anAttachmentEditedAfterTheScanIsKept() async throws {
        let fixture = try Fixture()
        let base = "Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
        let edited = try fixture.file("\(base)/AAA/contract.docx", bytes: 40_000)
        try fixture.file("\(base)/BBB/invoice.pdf", bytes: 40_000)
        let engine = CleanupEngine(env: fixture.environment())
        let item = try #require(await engine.scan().item("general.mailAttachments"))
        #expect(item.defaultAction.operation.paths.count == 2)

        // Reopened and saved after the scan listed it as an untouched copy.
        try Data(repeating: 0x01, count: 41_000).write(to: edited)

        let report = await engine.clean([.init(item: item, action: item.defaultAction)])

        #expect(fixture.exists("\(base)/AAA/contract.docx"))
        #expect(!fixture.exists("\(base)/BBB"))
        #expect(report.failed.count == 1, "the kept attachment is reported, not counted as removed")
    }

    @Test func anItemWhoseEveryFileChangedIsSkippedWhole() async throws {
        let fixture = try Fixture()
        let log = try fixture.file("Library/Logs/only.log", bytes: 20_000, modified: daysAgo(40))
        let engine = CleanupEngine(env: fixture.environment())
        let item = try #require(await engine.scan().item("general.logs"))

        try Data(repeating: 0xCD, count: 25_000).write(to: log)
        let report = await engine.clean([.init(item: item, action: item.defaultAction)])

        #expect(fixture.exists("Library/Logs/only.log"))
        #expect(report.skipped.count == 1)
        #expect(report.estimatedFreedBytes == 0)
    }

    // MARK: Emptying the Trash

    @Test func protectedNamesAreAllowedOnlyInsideTheTrash() throws {
        let fixture = try Fixture()
        let home = fixture.home

        // Thrown away already, so emptying the Trash may delete them.
        for name in ["Photos Library.photoslibrary", ".git", "repo.git", "login.keychain-db"] {
            let trashed = try fixture.dir(".Trash/\(name)")
            #expect(PathSafety.violation(for: trashed, mode: .delete, home: home) == nil, "\(name)")
        }
        let insideCheckout = try fixture.file(".Trash/Old Project/.git/HEAD")
        #expect(PathSafety.violation(for: insideCheckout, mode: .delete, home: home) == nil)

        // Everywhere else the rule still holds.
        let library = try fixture.file("Library/Caches/Pictures Library.photoslibrary/database")
        let checkout = try fixture.file(".cache/project/.git/HEAD")
        let keychain = try fixture.file("Library/Caches/old.keychain-db/data")
        for url in [library, checkout, keychain] {
            #expect(PathSafety.violation(for: url, mode: .delete, home: home) != nil, "\(url.path)")
        }

        // And the Trash gets no other exemption: not the folder itself, not "..", not a link
        // that leads out of it.
        let documents = try fixture.dir("Documents")
        try fixture.file("Documents/Family.photoslibrary/database")
        try fixture.symlink(".Trash/linked", to: documents)
        #expect(PathSafety.violation(for: fixture.url(".Trash"), mode: .delete, home: home) != nil)
        #expect(PathSafety.violation(for: fixture.url(".Trash/../Documents/Family.photoslibrary"), mode: .delete, home: home) != nil)
        #expect(PathSafety.violation(for: fixture.url(".Trash/linked/Family.photoslibrary"), mode: .delete, home: home) != nil)
    }

    @MainActor
    @Test func emptyingTheTrashDeletesAThrownAwayPhotoLibraryAndCheckout() async throws {
        let fixture = try Fixture()
        try fixture.file(".Trash/Photos Library.photoslibrary/database/Photos.sqlite", bytes: 20_000)
        try fixture.file(".Trash/Old Project/.git/HEAD", bytes: 1_000)
        try fixture.file(".Trash/repo.git/HEAD", bytes: 1_000)
        try fixture.file(".Trash/a.zip", bytes: 20_000)
        try fixture.file("Documents/Family.photoslibrary/database", bytes: 20_000)
        let engine = CleanupEngine(env: fixture.environment())
        let result = await engine.scan()
        let trash = try #require(result.item("general.trash"))

        let model = CleanUpViewModel(engine: engine)
        model.apply(result)
        model.setSelected(trash, true)
        let report = await engine.clean(model.selections.filter { $0.item.id == "general.trash" })

        #expect(report.failed.isEmpty)
        #expect(fixture.children(".Trash").isEmpty)
        #expect(fixture.exists("Documents/Family.photoslibrary/database"))
    }

    // MARK: Leaving Clean Up while it works

    @MainActor
    @Test func aCleanThatFinishesWhileAwayKeepsItsResultUntilItHasBeenSeen() async throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/Installer.dmg", bytes: 1024)
        let engine = CleanupEngine(env: fixture.environment())
        let scanned = await engine.scan()
        let installer = try #require(scanned.item("downloads.file.Installer.dmg"))
        let model = CleanUpViewModel(engine: engine)
        model.apply(scanned)
        for item in scanned.allItems { model.setSelected(item, false) }
        model.setSelected(installer, true)
        model.confirmClean()
        try #require(model.phase == .cleaning)

        // The user opens another section while it runs.
        model.resetForNavigation()
        for _ in 0..<600 where model.phase == .cleaning { try await Task.sleep(for: .milliseconds(5)) }

        #expect(model.phase == .done)
        #expect(model.report?.trashedItems.count == 1)
        #expect(model.canPutBack)

        // Once it's there to be seen, leaving again clears it as before.
        model.resetForNavigation()
        #expect(model.phase == .start && model.report == nil)
    }

    @MainActor
    @Test func comingBackDuringPutBackKeepsTheResultOnScreen() async throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/Installer.dmg", bytes: 1024)
        let suite = "CachePop.functionalAudit.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let app = AppModel(environment: fixture.environment(),
                           settings: AppSettings(defaults: try #require(UserDefaults(suiteName: suite)), canChangeLoginItem: false),
                           history: CleanHistory(inMemory: true), notifications: SilentNotifications(),
                           fanController: InertFanController(), startupControl: DemoStartupControl())
        let engine = CleanupEngine(env: fixture.environment())
        let item = try #require(await engine.scan().item("downloads.file.Installer.dmg"))
        let report = await engine.clean([.init(item: item, action: item.defaultAction)])
        app.cleanUp.finishCleaning(report)
        app.cleanUp.putBack()
        try #require(app.cleanUp.isPuttingBack)

        // Away and back again before the files are back in place.
        app.section = .photos
        app.section = .cleanUp
        for _ in 0..<600 where app.cleanUp.isPuttingBack { try await Task.sleep(for: .milliseconds(5)) }

        #expect(fixture.exists("Downloads/Installer.dmg"))
        #expect(app.cleanUp.phase == .done)
        #expect(app.cleanUp.report != nil)
        #expect(app.cleanUp.putBackMessage == "Put back 1 item from the Trash.")
    }

    // MARK: Moves to the Trash

    @Test func aFileDeletedByHandBeforeTheCleanIsNotAFailure() async throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/A.dmg", bytes: 50_000)
        try fixture.file("Downloads/B.dmg", bytes: 70_000)
        let engine = CleanupEngine(env: fixture.environment())
        let item = fixture.downloadsItem(["A.dmg", "B.dmg"])
        let movedSize = fixture.size("Downloads/B.dmg")

        try FileManager.default.removeItem(at: fixture.url("Downloads/A.dmg"))
        let report = await engine.clean([.init(item: item, action: item.defaultAction)])

        #expect(report.failed.isEmpty)
        #expect(!fixture.exists("Downloads/B.dmg"))
        #expect(report.trashedItems.count == 1)
        #expect(report.movedToTrashBytes == movedSize, "only what moved is counted, not the scanned size of both")

        // With everything gone there's nothing to do, and nothing is claimed.
        try fixture.file("Downloads/C.pkg", bytes: 30_000)
        let later = try #require(await engine.scan().item("downloads.file.C.pkg"))
        try FileManager.default.removeItem(at: fixture.url("Downloads/C.pkg"))
        let nothing = await engine.clean([.init(item: later, action: later.defaultAction)])
        #expect(nothing.skipped.count == 1)
        #expect(nothing.movedToTrashBytes == 0)
    }

    /// Moves to the fixture's Trash, except for one file name that always fails.
    private struct PartlyFailingTrash: TrashMoving {
        let trash: FixtureTrash
        let failing: String

        func moveToTrash(_ url: URL) throws -> URL? {
            if url.lastPathComponent == failing { throw CocoaError(.fileWriteNoPermission) }
            return try trash.moveToTrash(url)
        }
    }

    @MainActor
    @Test func aPartlyFailedTrashMoveStillCountsWhatReachedTheTrash() async throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/A.dmg", bytes: 50_000)
        try fixture.file("Downloads/B.dmg", bytes: 70_000)
        var env = fixture.environment(space: FakeSpaceMeter([1_000, 1_000, 9_000]))
        env.trash = PartlyFailingTrash(trash: FixtureTrash(folder: fixture.userTrash), failing: "A.dmg")
        let engine = CleanupEngine(env: env)
        let item = fixture.downloadsItem(["A.dmg", "B.dmg"])
        let movedSize = fixture.size("Downloads/B.dmg")

        let report = await engine.clean([.init(item: item, action: item.defaultAction)])

        #expect(report.failed.count == 1)
        #expect(fixture.exists("Downloads/A.dmg"))
        #expect(!fixture.exists("Downloads/B.dmg"))
        #expect(report.trashedItems.count == 1)
        #expect(report.movedToTrashBytes == movedSize)

        // History records the move, and no freed space: nothing was deleted, whatever the
        // volume did in the meantime.
        let history = CleanHistory(inMemory: true)
        history.add(report)
        #expect(history.records.count == 1)
        #expect(history.lastClean?.trashBytes == movedSize)
        #expect(history.lastClean?.freedBytes == 0)

        // And what moved can still be put back.
        #expect(PutBack.restore(report.trashedItems).restored.count == 1)
        #expect(fixture.exists("Downloads/B.dmg"))
    }

    // MARK: Freed figures and History

    private func item(_ id: String, title: String, bytes: Int64) -> CleanupItem {
        CleanupItem(id: id, group: .general, title: title, explanation: "", sizeBytes: bytes,
                    actions: [CleanupAction(id: "delete", title: "Delete", operation: .delete([]),
                                            regeneration: .automatic, explanation: "")],
                    isRecommended: true)
    }

    /// A finished clean during which the volume's free space grew by 400 bytes.
    private func report(_ outcomes: [(CleanupItem, CleanupOutcome)]) -> CleanupReport {
        CleanupReport(entries: outcomes.map { CleanupItemReport(item: $0.0, action: $0.0.defaultAction, outcome: $0.1) },
                      availableBefore: 1_000, availableAfter: 1_400)
    }

    @Test func freeSpaceThatGrewOnItsOwnIsNotCountedAsFreed() {
        let caches = item("a", title: "App caches", bytes: 500)

        // Nothing deleted: the change on the volume came from something else.
        #expect(report([(caches, .failed(message: "Couldn't be removed.", removedBytes: 0))]).measuredFreedBytes == 0)
        #expect(report([(caches, .movedToTrash(bytes: 500))]).measuredFreedBytes == 0)
        #expect(report([(caches, .skipped(reason: "In use"))]).measuredFreedBytes == 0)

        // Something deleted, wholly or in part: the measured change stands.
        #expect(report([(caches, .removed(bytes: 500))]).measuredFreedBytes == 400)
        #expect(report([(caches, .failed(message: "One file is locked.", removedBytes: 300))]).measuredFreedBytes == 400)
    }

    @MainActor
    @Test func historyLeavesOutACleanWhereEveryItemFailed() {
        let history = CleanHistory(inMemory: true)
        history.add(report([
            (item("a", title: "iPhone 8", bytes: 500), .failed(message: "simctl delete failed.", removedBytes: 0)),
            (item("b", title: "Homebrew", bytes: 300), .failed(message: "brew cleanup failed.", removedBytes: 0))
        ]))
        #expect(history.records.isEmpty)
        #expect(history.lifetimeFreedBytes == 0)
    }

    @MainActor
    @Test func historyCountsOnlyTheItemsThatWereCleaned() {
        let history = CleanHistory(inMemory: true)
        history.add(report([
            (item("a", title: "App caches", bytes: 500), .removed(bytes: 500)),
            (item("b", title: "iPhone 8", bytes: 900), .failed(message: "simctl delete failed.", removedBytes: 0)),
            (item("c", title: "Old logs", bytes: 300), .failed(message: "One file is locked.", removedBytes: 200))
        ]))
        #expect(history.records.count == 1)
        #expect(history.lastClean?.itemCount == 2)
        #expect(history.lastClean?.titles == ["App caches", "Old logs"])
        #expect(history.lastClean?.freedBytes == 400)
    }

    @MainActor
    @Test func historyRecordsTrashMovesWithNothingFreed() {
        let history = CleanHistory(inMemory: true)
        history.add(report([(item("a", title: "Tool.dmg", bytes: 500), .movedToTrash(bytes: 500))]))
        #expect(history.records.count == 1)
        #expect(history.lastClean?.itemCount == 1)
        #expect(history.lastClean?.trashBytes == 500)
        #expect(history.lastClean?.freedBytes == 0)
        #expect(history.lifetimeFreedBytes == 0)
    }

    @MainActor
    @Test func theTotalIsCalledMeasuredOnlyWhenEveryCleanWas() {
        func entry(measured: Bool) -> CleanHistoryEntry {
            CleanHistoryEntry(date: Date(), freedBytes: 1_000, wasMeasured: measured, itemCount: 1, trashBytes: 0, titles: ["App caches"])
        }
        let history = CleanHistory(inMemory: true)
        history.insert(entry(measured: true))
        #expect(history.isAllMeasured)
        history.insert(entry(measured: false))
        #expect(!history.isAllMeasured)
        #expect(history.lifetimeFreedBytes == 2_000)
    }

    // MARK: Stop

    @Test func afterStopTheItemInProgressReportsWhatWasReallyRemoved() async throws {
        let fixture = try Fixture()
        let cache = try fixture.file("Library/Caches/com.example.app/blob", bytes: 40_000)
        let document = try fixture.file("Documents/keep.txt", bytes: 60_000)
        let cacheSize = fixture.size("Library/Caches/com.example.app/blob")
        let keptSize = fixture.size("Documents/keep.txt")
        // One item, part of which is refused, so its report has to re-measure what's left.
        let mixed = CleanupItem(id: "mixed", group: .general, title: "Mixed", explanation: "",
                                sizeBytes: cacheSize + keptSize,
                                actions: [CleanupAction(id: "delete", title: "Delete", operation: .delete([cache, document]),
                                                        regeneration: .automatic, explanation: "")],
                                isRecommended: true)
        let engine = CleanupEngine(env: fixture.environment())

        // "Stop After This Item" arrives while the item is in progress: the clean's own task
        // is cancelled, as the view model does.
        let report = await Task {
            await engine.clean([.init(item: mixed, action: mixed.defaultAction)]) { _, _ in
                withUnsafeCurrentTask { task in
                    guard let task else { return }
                    task.cancel()
                }
            }
        }.value

        #expect(!fixture.exists("Library/Caches/com.example.app/blob"))
        #expect(fixture.exists("Documents/keep.txt"))
        guard case .failed(_, let removed) = report.entries.first?.outcome else {
            Issue.record("Expected a partial result")
            return
        }
        #expect(removed == cacheSize, "the document that stayed isn't counted as removed")
    }
}
