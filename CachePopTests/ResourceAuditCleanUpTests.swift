import Foundation
import Testing
@testable import CachePop

@Suite("Resource audit: skipped items stay skipped")
struct ResourceAuditSkippedItemTests {
    private func settings(skipping ids: String...) -> CleanupSettings {
        var settings = CleanupSettings.standard
        settings.neverClean = NeverCleanList(itemIDs: Set(ids))
        return settings
    }

    /// Its ID changes when its runtime is removed, which also ticks it.
    @Test func aSkippedSimulatorIsKeptAfterItsRuntimeIsRemoved() async throws {
        let fixture = try Fixture()
        try fixture.dir("Library/Developer/CoreSimulator/Devices")
        var simctl = FakeSimctl()
        simctl.devices = [
            FakeDevice(udid: "KEEP", name: "Skipped", available: false, size: 5_000_000),
            FakeDevice(udid: "GONE", name: "Not skipped", available: false, size: 5_000_000)
        ]
        let runner = simctl.runner()
        let engine = CleanupEngine(env: fixture.environment(runner: runner))
        let skipping = settings(skipping: "simulators.device.KEEP")

        let scanned = await engine.scan(settings: skipping)
        #expect(scanned.item("simulators.unavailable.KEEP") == nil)
        #expect(scanned.item("simulators.unavailable.GONE")?.isRecommended == true)

        // The clean checks too, for a simulator skipped since the scan.
        let item = try #require(await engine.scan().item("simulators.unavailable.KEEP"))
        let report = await engine.clean([CleanupEngine.Selection(item: item, action: item.defaultAction)],
                                        neverClean: skipping.neverClean)
        #expect(runner.mutatingCalls.isEmpty)
        #expect(report.entries.first?.outcome == .skipped(reason: "It's on your Never Clean list."))
    }

    @Test func aSimulatorSkippedWhileUnavailableIsStillSkippedOnceItWorks() {
        #expect(SimulatorScanner.otherID(of: "simulators.unavailable.A-1") == "simulators.device.A-1")
        #expect(SimulatorScanner.otherID(of: "simulators.device.A-1") == "simulators.unavailable.A-1")
        for id in ["simulators.unavailable", "simulators.testingClones.A-1", "simulators.runtime.A-1", "xcode.derivedData"] {
            #expect(SimulatorScanner.otherID(of: id) == nil)
        }
    }

    @Test func aSkippedDownloadNeverJoinsTheSharedRow() async throws {
        let fixture = try Fixture()
        for index in 0..<DownloadsScanner.maximumRows {
            try fixture.file("Downloads/large-\(index).bin", bytes: 20_000)
        }
        try fixture.file("Downloads/Contract.pdf", bytes: 1_000)
        try fixture.file("Downloads/Other.pdf", bytes: 1_000)
        let result = await CleanupEngine(env: fixture.environment())
            .scan(settings: settings(skipping: "downloads.file.Contract.pdf"))

        let shared = try #require(result.item("downloads.smaller"))
        #expect(shared.defaultAction.operation.paths == [canonical(fixture.url("Downloads/Other.pdf"))])
        #expect(result.item("downloads.file.Contract.pdf") == nil)
        let note = result.groups.first { $0.kind == .downloads }?.notes.first
        #expect(note?.contains("1 item is hidden") == true)
    }

    @Test func aSkippedAppsLeftoversNeverJoinTheSharedRow() async throws {
        let fixture = try Fixture()
        for id in ["com.example.kept", "com.example.other"] {
            try fixture.file("Library/Application Support/\(id)/data.bin", bytes: 20_000, modified: daysAgo(200))
            try FileManager.default.setAttributes([.modificationDate: daysAgo(200)],
                                                  ofItemAtPath: fixture.url("Library/Application Support/\(id)").path)
        }
        let result = await CleanupEngine(env: fixture.environment())
            .scan(settings: settings(skipping: "leftovers.com.example.kept"))

        let shared = try #require(result.item("leftovers.small"))
        #expect(shared.entries.map(\.id) == ["com.example.other"])
        #expect(result.item("leftovers.com.example.kept") == nil)
    }

    @Test func aFolderIsStillCheckedWhenItIsListedOnce() async throws {
        let fixture = try Fixture()
        let listed = try fixture.dir("Library/Caches/Keep")
        let inside = try fixture.file("Library/Caches/Keep/a/b.bin")
        let outside = try fixture.file("Library/Caches/Keeper/c.bin")
        let list = NeverCleanList(folders: [listed])
        let folders = NeverCleanFolders(list)

        #expect(folders.protects(listed) && folders.protects(inside))
        #expect(!folders.protects(outside), "A name that only starts the same isn't inside the folder")
        #expect(folders.protectedFolders(inside: fixture.url("Library/Caches")) == [listed])
        #expect(folders.covers(fixture.url("Library/Caches")) && !folders.covers(outside))
        #expect(await list.protected(among: [inside, outside]) == [inside])
        #expect(await NeverCleanList().protected(among: [inside]).isEmpty)

        // The file itself is looked up each time, so one moved behind a link is still found.
        try fixture.symlink("Linked", to: listed)
        #expect(folders.protects(fixture.url("Linked/a/b.bin")))
    }
}

@Suite("Resource audit: what Clean Up offers")
struct ResourceAuditCleanupOfferTests {
    private func image(_ fixture: Fixture, _ name: String) throws {
        try fixture.file("Library/Android/sdk/system-images/\(name)/google_apis/arm64-v8a/system.img", bytes: 50_000)
    }

    private func config(_ image: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try "image.sysdir.1=system-images/\(image)/google_apis/arm64-v8a/\n"
            .write(to: url.appendingPathComponent("config.ini"), atomically: true, encoding: .utf8)
    }

    private func ini(_ text: String, _ name: String, in fixture: Fixture) throws {
        try fixture.dir(".android/avd")
        try text.write(to: fixture.url(".android/avd/\(name).ini"), atomically: true, encoding: .utf8)
    }

    @Test func anImageUsedByAMovedEmulatorIsNotOffered() async throws {
        let fixture = try Fixture()
        for name in ["android-33", "android-34", "android-35"] { try image(fixture, name) }
        try config("android-34", at: fixture.url("Elsewhere/Moved.avd"))
        try ini("path=\(fixture.url("Elsewhere/Moved.avd").path)\n", "Moved", in: fixture)
        try config("android-35", at: fixture.url(".android/custom/Relative.avd"))
        try ini("path.rel=custom/Relative.avd\n", "Relative", in: fixture)

        let group = AndroidScanner.scan(await fixture.context(fixture.environment()))
        #expect(group.items.map(\.id) == ["simulators.androidImage.android-33/google_apis/arm64-v8a"],
                "Reading where an emulator is must never offer that folder")
    }

    @Test func noImageIsOfferedWhileAnEmulatorsDiskIsNotConnected() async throws {
        let fixture = try Fixture()
        try image(fixture, "android-34")
        try ini("path=/Volumes/CachePop missing \(UUID().uuidString)/Away.avd\n", "Away_Phone", in: fixture)

        let group = AndroidScanner.scan(await fixture.context(fixture.environment()))
        #expect(group.items.isEmpty)
        #expect(group.notes.first?.contains("Away Phone") == true)
    }

    @Test func aDeletedEmulatorDoesNotHoldBackItsImage() async throws {
        let fixture = try Fixture()
        try image(fixture, "android-34")
        try ini("path=\(fixture.url("Deleted.avd").path)\n", "Deleted", in: fixture)

        let group = AndroidScanner.scan(await fixture.context(fixture.environment()))
        #expect(group.items.map(\.id) == ["simulators.androidImage.android-34/google_apis/arm64-v8a"])
        #expect(group.notes.isEmpty)
    }

    @Test func aProjectWithTwoFoldersIsOneEntry() throws {
        let fixture = try Fixture()
        let first = try fixture.file("storage/one/data.bin", bytes: 40_000)
        let second = try fixture.file("storage/two/data.bin", bytes: 20_000)
        let item = try #require(ProjectLeftoversScanner.makeItem(id: "test", tool: "Editor", what: "Data", orphans: [
            .init(project: "/gone/App", urls: [first]), .init(project: "/gone/App", urls: [second])
        ]))
        #expect(item.entries.map(\.id) == ["/gone/App"])
        #expect(item.entries.first?.operations["trash"]?.paths.count == 2)
        #expect(item.detail?.hasPrefix("1 project ") == true)
    }

    @MainActor
    @Test func aSearchCanStillBeClearedOnceTheListIsShort() {
        let item = CleanupItem(id: "a", group: .general, title: "A", explanation: "", sizeBytes: 1, actions: [
            CleanupAction(id: "delete", title: "", operation: .delete([]), regeneration: .automatic, explanation: "")
        ], isRecommended: false)
        let group = CleanupGroup(kind: .general, items: [item])
        #expect(!CleanupGroupLine.showsSearch(for: group, search: ""))
        #expect(CleanupGroupLine.showsSearch(for: group, search: "zoom"))
    }
}

@Suite("Resource audit: Clean Up work")
struct ResourceAuditCleanupWorkTests {
    @Test func onlyChecksThatNeedTheProcessListReadIt() async throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/A.zip")
        try fixture.file("Downloads/B.zip")
        let processes = FakeProcessInspector()
        let engine = CleanupEngine(env: fixture.environment(processes: processes))
        let items = await engine.scan().allItems.filter { $0.group == .downloads }
        #expect(items.count == 2)

        let before = processes.snapshots
        _ = await engine.clean(items.map { CleanupEngine.Selection(item: $0, action: $0.defaultAction) })
        #expect(processes.snapshots == before)
        #expect(!fixture.exists("Downloads/A.zip") && !fixture.exists("Downloads/B.zip"))

        for check: InUseCheck in [.buildTools, .gradleDaemon, .appCacheOwners, .androidEmulator(name: "A"),
                                  .openAppCaches(ownerFolders: []), .appBuild(bundleID: "a", path: "/a"),
                                  .runningApp(bundleIDPrefixes: [], name: "A")] {
            #expect(check.readsProcesses)
        }
    }

    @Test func aSimulatorIsCheckedWithoutListingOtherSets() async {
        var simctl = FakeSimctl()
        simctl.devices = [FakeDevice(udid: "BOOTED", name: "Phone", state: "Booted")]
        let runner = simctl.runner()
        let tools = ToolPaths(simctl: FakeSimctl.simctlURL)

        let standard = await SimulatorStates.load(InUseCheck.simulator(udid: "BOOTED").simulatorSets, tools: tools, runner: runner)
        #expect(standard.booted == ["BOOTED"])
        #expect(runner.calls.map(\.arguments) == [["list", "devices", "-j"]])

        #expect(InUseCheck.simulatorSet(.testing).simulatorSets == [.testing])
        #expect(InUseCheck.anySimulator.simulatorSets == [.standard, .testing, .previews],
                "The shared caches are used by every set")
        let missing = await SimulatorStates.load(InUseCheck.anySimulator.simulatorSets, tools: ToolPaths(), runner: runner)
        #expect(missing.uncheckedSets == [.standard, .testing, .previews])
    }

    @MainActor
    @Test func theSavedSelectionFollowsEveryChange() throws {
        func item(_ id: String) -> CleanupItem {
            CleanupItem(id: id, group: .general, title: id, explanation: "", sizeBytes: 10, actions: [
                CleanupAction(id: "erase", title: "Erase", operation: .delete([]), regeneration: .automatic, explanation: ""),
                CleanupAction(id: "delete", title: "Delete", operation: .delete([]), regeneration: .permanent, explanation: "")
            ], isRecommended: false)
        }
        let model = CleanUpViewModel(engine: CleanupEngine(env: try Fixture().environment()))
        let a = item("a"), b = item("b")
        model.apply(CleanupScanResult(groups: [CleanupGroup(kind: .general, items: [a, b])]))
        #expect(model.selections.isEmpty)

        model.setSelected(a, true)
        #expect(model.selections.map(\.item.id) == ["a"])
        model.choose(a.actions[1], for: a)
        #expect(model.selections.map(\.action.id) == ["delete"])

        // A view that read the saved answer must still hear about the next change.
        _ = model.selections
        nonisolated(unsafe) var changed = false
        withObservationTracking { _ = model.selections } onChange: { changed = true }
        model.setSelected(b, true)
        #expect(changed)
        #expect(model.selections.map(\.item.id) == ["a", "b"])

        model.alwaysSkip(a)
        #expect(model.selections.map(\.item.id) == ["b"])
        model.startOver()
        #expect(model.selections.isEmpty)
    }

    /// Each refresh waits until it's told to finish.
    private final class HeldRefreshes: CleanupServicing, @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var started = 0
        var refreshes: Int { lock.withLock { started } }

        func finishOne() { lock.withLock { waiting.isEmpty ? nil : waiting.removeFirst() }?.resume() }
        func scan(settings: CleanupSettings, onGroup: @escaping @Sendable (CleanupGroup) async -> Void) async -> CleanupScanResult { .empty }
        func refreshRunningApps(in result: CleanupScanResult) async -> CleanupScanResult {
            await withCheckedContinuation { continuation in
                lock.withLock { started += 1; waiting.append(continuation) }
            }
            return result
        }
        func clean(_ selections: [CleanupSelection], neverClean: NeverCleanList,
                   onProgress: @escaping @Sendable (Int, CleanupItem) async -> Void) async -> CleanupReport {
            CleanupReport(entries: [], availableBefore: nil, availableAfter: nil)
        }
    }

    @MainActor
    @Test func anAppThatQuitsDuringARefreshIsNotMissed() async throws {
        let engine = HeldRefreshes()
        let model = CleanUpViewModel(engine: engine)
        model.apply(.empty)
        func wait(for count: Int) async throws {
            for _ in 0..<300 where engine.refreshes < count { try await Task.sleep(for: .milliseconds(10)) }
            try #require(engine.refreshes == count)
        }

        let first = Task { await model.refreshRunningApps() }
        try await wait(for: 1)
        // Two more apps quit meanwhile. One more refresh covers both.
        await model.refreshRunningApps()
        await model.refreshRunningApps()
        engine.finishOne()
        try await wait(for: 2)
        engine.finishOne()
        await first.value
        #expect(engine.refreshes == 2)
    }
}
