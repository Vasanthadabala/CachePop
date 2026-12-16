import Foundation
import Testing
@testable import CachePop

/// What the December 2026 Clean Up review found: in-use checks, Never Clean and change stamps
/// that must hold however a row was built, and Put Back for things moved one inside another.
@Suite("Clean Up review fixes")
struct CleanUpReviewFixesTests {
    // MARK: Project builds wait for what runs from the project

    @Test func buildOutputWaitsWhileSomethingRunsFromItsProject() async throws {
        let fixture = try Fixture()
        try fixture.file("Projects/Web/package.json", bytes: 100)
        try fixture.file("Projects/Web/node_modules/react/index.js", bytes: 30_000)
        let project = ProjectBuildScanner.canonical(fixture.url("Projects/Web")).path
        let devServer = ProcessSnapshot(commandLines: ["node \(project)/node_modules/.bin/next dev"])
        let processes = FakeProcessInspector()
        let engine = CleanupEngine(env: fixture.environment(processes: processes))

        let item = try #require(await engine.scan().groups.first { $0.kind == .projects }?.items.first)
        #expect(item.inUseCheck == .projectBuilds(folder: project))
        #expect(!item.isBlocked)

        // A dev server started after the scan.
        processes.set(devServer)
        let report = await engine.clean([.init(item: item, action: item.defaultAction)])
        #expect(report.entries.first?.outcome == .skipped(reason: "Something is running from this project. Stop it, then clean."))
        #expect(fixture.exists("Projects/Web/node_modules/react/index.js"))
        #expect(await engine.scan().groups.first { $0.kind == .projects }?.items.first?.isBlocked == true,
                "Scanned while it runs, the row waits too")

        processes.set(.empty)
        _ = await engine.clean([.init(item: item, action: item.defaultAction)])
        #expect(!fixture.exists("Projects/Web/node_modules"))
    }

    @Test func onlyTheProjectsOwnFolderCounts() {
        #expect(ProjectBuildScanner.mentions("node /a/site/node_modules/.bin/vite", folder: "/a/site"))
        #expect(ProjectBuildScanner.mentions("rustc --out-dir /a/site/target/debug/deps", folder: "/a/site"))
        #expect(ProjectBuildScanner.mentions("serve /a/site", folder: "/a/site"))
        #expect(!ProjectBuildScanner.mentions("node /a/site-v2/server.js", folder: "/a/site"))
        // A process list that can't be read must not look like an idle Mac.
        let unread = ProcessSnapshot(commandLinesAvailable: false)
        #expect(inUseReason(for: .projectBuilds(folder: "/a/site"), processes: unread) != nil)
    }

    // MARK: Never Clean keeps a row's own lines and their stamps

    @Test func aConversationContinuedAfterTheScanIsKeptWhenNeverCleanChangedTheRow() async throws {
        let fixture = try Fixture()
        let resumed = try fixture.file(".codex/sessions/2026/09/14/rollout-a.jsonl", bytes: 60_000, modified: daysAgo(50))
        try fixture.file(".codex/sessions/2026/09/15/rollout-b.jsonl", bytes: 60_000, modified: daysAgo(50))
        let never = NeverCleanList(folders: [fixture.url(".codex/sessions/2026/09/15")])
        let engine = CleanupEngine(env: fixture.environment())

        let codex = try #require(await engine.scan(settings: CleanupSettings(neverClean: never)).item("assistants.codexConversations"))
        #expect(codex.note?.contains("Never Clean") == true)
        #expect(codex.entries.map(\.title) == ["September 2026"], "Still a line for each month")
        #expect(codex.entries.allSatisfy { !$0.changeStamps.isEmpty })

        // Picked up again after the scan.
        try Data(repeating: 0x41, count: 95_000).write(to: resumed)
        let everything = codex.scopedSelections(entryIDs: Set(codex.entries.map(\.id)), actionID: nil)
        let report = await engine.clean(everything, neverClean: never)

        #expect(report.entries.first?.outcome == .skipped(reason: CleanupEngine.changedReason))
        #expect(fixture.exists(".codex/sessions/2026/09/14/rollout-a.jsonl"))
        #expect(fixture.exists(".codex/sessions/2026/09/15/rollout-b.jsonl"))
    }

    @Test func aChosenEntryCarriesItsRowsStamps() throws {
        let fixture = try Fixture()
        let file = try fixture.file("Downloads/A.zip")
        var item = fixture.downloadsItem(["A.zip"])
        item.changeStamps = FileStamp.read(all: [file])

        let selections = item.scopedSelections(entryIDs: Set(item.entries.map(\.id)), actionID: nil)
        #expect(selections.first?.item.allChangeStamps[file.path] != nil)
    }

    // MARK: Simulator caches

    @Test func simulatorCachesWaitWhenTestClonesCannotBeListed() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Developer/CoreSimulator/Caches/dyld/cache", bytes: 50_000)
        try fixture.dir("Library/Developer/XCTestDevices")
        let simctl = FakeSimctl(failingArguments: ["--set", "testing", "list", "devices", "-j"])
        let engine = CleanupEngine(env: fixture.environment(simctl: simctl))
        let caches = try #require(await engine.scan().item("simulators.caches"))

        let report = await engine.clean([.init(item: caches, action: caches.defaultAction)])

        #expect(report.entries.first?.outcome == .skipped(reason: "Couldn't check whether a simulator is running. Scan again in a moment."))
        #expect(fixture.exists("Library/Developer/CoreSimulator/Caches/dyld/cache"))
    }

    @Test func setsWithNoFolderAreNotListedBeforeClearingSimulatorCaches() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Developer/CoreSimulator/Caches/dyld/cache", bytes: 50_000)
        let runner = FakeSimctl().runner()
        let engine = CleanupEngine(env: fixture.environment(runner: runner))
        let caches = try #require(await engine.scan().item("simulators.caches"))
        let before = runner.calls.count

        let report = await engine.clean([.init(item: caches, action: caches.defaultAction)])

        guard case .removed = report.entries.first?.outcome else { Issue.record("Expected the caches to be cleared"); return }
        #expect(runner.calls.dropFirst(before).allSatisfy { !$0.arguments.contains("--set") })
    }

    // MARK: Put Back

    @Test func putBackRestoresAFolderBeforeWhatWasInsideIt() throws {
        let fixture = try Fixture()
        try fixture.file("Projects/App/build/Build/Products/Debug/App.app/Contents/Info.plist", bytes: 100)
        try fixture.file("Projects/App/build/Index.noindex/data", bytes: 100)
        let trash = FixtureTrash(folder: fixture.userTrash)
        let app = fixture.url("Projects/App/build/Build/Products/Debug/App.app")
        let build = fixture.url("Projects/App/build")

        // The extra app build goes first, then the project's build folder it was in.
        let appInTrash = try #require(try trash.moveToTrash(app))
        let buildInTrash = try #require(try trash.moveToTrash(build))
        let moved = [TrashedItem(original: app, trashed: appInTrash), TrashedItem(original: build, trashed: buildInTrash)]

        let outcome = PutBack.restore(moved)

        #expect(outcome.failures.isEmpty)
        #expect(outcome.restored == moved, "Reported in the order they were moved")
        #expect(fixture.exists("Projects/App/build/Build/Products/Debug/App.app/Contents/Info.plist"))
        #expect(fixture.exists("Projects/App/build/Index.noindex/data"))
    }

    // MARK: Never Clean folders added after the scan

    @Test func aFolderListedAfterTheScanIsNotCountedAsRemoved() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Caches/com.example.app/data", bytes: 600_000)
        try fixture.file("Library/Caches/com.keep.app/data", bytes: 400_000)
        let engine = CleanupEngine(env: fixture.environment())
        let caches = try #require(await engine.scan().item("general.appCaches"))
        let never = NeverCleanList(folders: [fixture.url("Library/Caches/com.keep.app")])

        let report = await engine.clean([.init(item: caches, action: caches.defaultAction)], neverClean: never)

        #expect(report.entries.first?.outcome == .removed(bytes: caches.sizeBytes - fixture.size("Library/Caches/com.keep.app")))
        #expect(fixture.exists("Library/Caches/com.keep.app/data"))
    }

    @Test func somethingListedAfterTheScanIsReportedAsKept() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Logs/old.log", bytes: 20_000, modified: daysAgo(40))
        try fixture.file("Downloads/Keep/report.pdf", bytes: 30_000)
        try fixture.file("Downloads/Go.zip", bytes: 20_000)
        let engine = CleanupEngine(env: fixture.environment())
        let scanned = await engine.scan()
        let logs = try #require(scanned.item("general.logs"))
        let download = try #require(scanned.item("downloads.file.Keep"))
        let both = fixture.downloadsItem(["Keep", "Go.zip"])

        let listed = NeverCleanList(folders: [fixture.url("Library/Logs"), fixture.url("Downloads/Keep")])
        let report = await engine.clean([.init(item: logs, action: logs.defaultAction),
                                         .init(item: download, action: download.defaultAction)], neverClean: listed)
        let kept = CleanupOutcome.skipped(reason: CleanupEngine.neverCleanReason)
        #expect(report.entries.map(\.outcome) == [kept, kept])
        #expect(!report.removedSomething && report.movedToTrashBytes == 0 && report.trashedItems.isEmpty)
        #expect(fixture.exists("Library/Logs/old.log") && fixture.exists("Downloads/Keep/report.pdf"))

        // Part of a row: only what moved is counted.
        let partly = await engine.clean([.init(item: both, action: both.defaultAction)], neverClean: listed)
        #expect(partly.movedToTrashBytes == DirectorySizer.size(of: fixture.userTrash.appendingPathComponent("Go.zip")).bytes)
        #expect(partly.movedToTrashBytes < both.sizeBytes)
        #expect(fixture.exists("Downloads/Keep/report.pdf"))
    }

    // MARK: Browser caches

    @Test func alwaysSkippingBrowserCachesAlsoHidesOpenBrowsers() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Caches/BraveSoftware/Brave-Browser/Default/Cache/data_1", bytes: 12_000_000)
        let braveOpen = ProcessSnapshot(runningAppBundleIDs: ["com.brave.browser"],
                                        runningAppNames: ["com.brave.browser": "Brave Browser"])
        let engine = CleanupEngine(env: fixture.environment(processes: FakeProcessInspector(braveOpen)))
        let scanned = await engine.scan()
        #expect(scanned.item("general.browserCaches")?.entries.first?.isBlocked == true)
        #expect(scanned.item("general.openApp.bravebrowser") == nil)

        let settings = CleanupSettings(neverClean: NeverCleanList(itemIDs: ["general.browserCaches"]))
        let skipped = await engine.scan(settings: settings)
        #expect(skipped.item("general.browserCaches") == nil)
        #expect(skipped.item("general.openApp.bravebrowser") == nil)
    }

    // MARK: Checkouts in ~/.cache

    @Test func aCheckoutInTheCacheFolderIsNeitherOfferedNorDeleted() async throws {
        let fixture = try Fixture()
        try fixture.file(".cache/notes/.git/HEAD", bytes: 100)
        try fixture.file(".cache/notes/todo.md", bytes: 5_000)
        try fixture.file(".cache/uv/wheels/a.whl", bytes: 5_000)
        try fixture.file(".cocoapods/repos/trunk/.git/HEAD", bytes: 100)

        let group = await DeveloperCacheScanner.scan(await fixture.context(fixture.environment()))

        #expect(group.item("dev.xdg.notes") == nil)
        #expect(group.item("dev.xdg.uv") != nil)
        #expect(PathSafety.violation(for: fixture.url(".cache/notes"), mode: .delete, home: fixture.home) != nil)
        #expect(PathSafety.violation(for: fixture.url(".cache/uv"), mode: .delete, home: fixture.home) == nil)
        // A tool's own clone elsewhere still goes: CocoaPods' spec repo is one.
        #expect(PathSafety.violation(for: fixture.url(".cocoapods/repos/trunk"), mode: .delete, home: fixture.home) == nil)
    }

    // MARK: Stop

    @Test func stoppingDoesNotMakeTheItemInProgressLookInUse() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Developer/Xcode/DerivedData/App/Build/app.o", bytes: 50_000)
        var env = fixture.environment()
        env.processes = StopAwareProcesses()
        let engine = CleanupEngine(env: env)
        let item = try #require(await engine.scan().item("xcode.derivedData"))

        // Stop is pressed as the item starts.
        let report = await Task {
            await engine.clean([.init(item: item, action: item.defaultAction)]) { _, _ in
                _ = withUnsafeCurrentTask { $0?.cancel() }
            }
        }.value

        guard case .removed = report.entries.first?.outcome else {
            Issue.record("Expected the item in progress to finish, got \(String(describing: report.entries.first?.outcome))")
            return
        }
        #expect(fixture.children("Library/Developer/Xcode/DerivedData").isEmpty)
    }

    // MARK: Project scan limit

    @Test func runningOutOfFoldersToLookAtIsNoticed() throws {
        let fixture = try Fixture()
        try fixture.file("Projects/A/src/main.js", bytes: 100)

        var visited = Set<String>()
        var budget = 1
        _ = ProjectBuildScanner.artefacts(in: fixture.url("Projects"), visited: &visited, budget: &budget)
        #expect(budget < 0)

        visited = []
        budget = ProjectBuildScanner.folderBudget
        _ = ProjectBuildScanner.artefacts(in: fixture.url("Projects"), visited: &visited, budget: &budget)
        #expect(budget >= 0)
    }

    // MARK: Settings changed while a result waits

    @MainActor
    @Test func changingTheLogAgeOrDownloadSizeDropsAWaitingResult() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Logs/old.log", bytes: 20_000, modified: daysAgo(10))
        let model = CleanUpViewModel(engine: CleanupEngine(env: fixture.environment()))
        let scanned = CleanupSettings()
        model.settingsProvider = { scanned }

        model.discardResultsIfSettingsChanged(scanned)
        #expect(model.phase == .start, "Nothing to drop before a scan")

        model.quickScan()
        try await waitFor { model.phase == .review }
        var changed = scanned
        changed.neverClean = NeverCleanList(itemIDs: ["dev.npm"])
        model.discardResultsIfSettingsChanged(changed)
        #expect(model.phase == .review, "Only the log age and download size change what a scan finds")

        changed.logAge = 30 * 86_400
        model.discardResultsIfSettingsChanged(changed)
        #expect(model.phase == .start)

        model.quickScan()
        try await waitFor { model.phase == .review }
        changed = scanned
        changed.largeDownloadThreshold = nil
        model.discardResultsIfSettingsChanged(changed)
        #expect(model.phase == .start)
    }

    @MainActor
    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<800 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "The scan did not finish.")
    }
}

/// Like the live reader: a read made in a cancelled task loses `ps`.
private struct StopAwareProcesses: ProcessInspecting {
    func snapshot() async -> ProcessSnapshot {
        Task.isCancelled ? ProcessSnapshot(executableListAvailable: false, commandLinesAvailable: false) : ProcessSnapshot()
    }
}
