import AppKit
import Foundation
import Testing
@testable import CachePop

@MainActor
private func waitUntil(_ condition: () async -> Bool) async throws {
    for _ in 0..<500 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(await condition())
}

// MARK: - Monitoring

@Suite("Resource audit: monitoring", .serialized)
struct ResourceAuditMonitoringTests {
    private actor Sampler: SystemSampling {
        private(set) var detailed: [Bool] = []
        private(set) var stops = 0
        func sample(includeProcesses: Bool, includeDetails: Bool) async -> SystemSnapshot {
            detailed.append(includeDetails)
            return SystemSnapshot(hasDetailedReadings: includeDetails)
        }
        func cancelPendingReadings() async { stops += 1 }
    }

    @MainActor
    @Test func commandsRunLessOftenWhileNobodyCanSeeTheirLists() {
        let monitor = SystemMonitorViewModel(sampler: Sampler())
        func request(window: Bool = false) -> MonitorReadRequest {
            monitor.readRequest(includeDetails: true, visibleMainWindow: window)
        }
        monitor.begin(SystemMonitorViewModel.processMenuBarClient)
        monitor.begin("batteryMenuBar")
        defer { monitor.end(SystemMonitorViewModel.processMenuBarClient); monitor.end("batteryMenuBar") }
        #expect(request().processes && request().energyProcesses, "Still ready before a popup opens")
        #expect(request().processInterval == MonitorReadRequest.backgroundProcessInterval)
        #expect(request().energyInterval == MonitorReadRequest.backgroundEnergyInterval)
        // Menu bar rows are used for up to 10 seconds, so a refresh must always come sooner.
        #expect(MonitorReadRequest.backgroundProcessInterval <= .seconds(6))

        monitor.begin("cpuMenu")
        #expect(request().processInterval == MonitorReadRequest.visibleProcessInterval)
        monitor.end("cpuMenu")
        #expect(request().processInterval == MonitorReadRequest.backgroundProcessInterval)

        monitor.begin("batteryMenu")
        #expect(request().energyInterval == MonitorReadRequest.visibleEnergyInterval)
        monitor.end("batteryMenu")
        monitor.begin("monitorDetails")
        defer { monitor.end("monitorDetails") }
        monitor.activePage = .battery
        #expect(request(window: true).energyInterval == MonitorReadRequest.visibleEnergyInterval)
        #expect(request(window: false).energyInterval == MonitorReadRequest.backgroundEnergyInterval, "Covered or closed")
    }

    /// The Drive popup and menu bar item don't list processes, so they shouldn't read them.
    @MainActor
    @Test func driveProcessesAreOnlyReadForThePageThatListsThem() {
        let monitor = SystemMonitorViewModel(sampler: Sampler())
        for client in ["driveMenuBar", "driveMenu", "monitorDetails"] { monitor.begin(client) }
        defer { for client in ["driveMenuBar", "driveMenu", "monitorDetails"] { monitor.end(client) } }
        #expect(!monitor.readRequest(includeDetails: true, visibleMainWindow: true).driveProcesses)
        monitor.activePage = .drive
        #expect(monitor.readRequest(includeDetails: true, visibleMainWindow: true).driveProcesses)
        #expect(!monitor.readRequest(includeDetails: true, visibleMainWindow: false).driveProcesses)
    }

    @Test func aListIsNotReadAgainBeforeItsInterval() async throws {
        let runner = FakeCommandRunner { command in
            CommandOutput(status: 0, stdout: command.executable.lastPathComponent == "ps"
                ? "123 5.0 1024 /usr/bin/fixture" : "PID COMMAND POWER\n1 Fixture 2", stderr: "")
        }
        func calls(_ tool: String) -> Int { runner.calls.filter { $0.executable.lastPathComponent == tool }.count }
        let sampler = SystemSampler(runner: runner)
        var request = MonitorReadRequest(processes: true, details: false, energyProcesses: true)
        request.processInterval = .seconds(60)
        request.energyInterval = .seconds(60)
        // The first reading takes a second, for its CPU baseline.
        _ = await sampler.sample(request: request)
        try await waitUntil { calls("ps") == 1 && calls("top") == 1 }
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<3 { _ = await sampler.sample(request: request) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(calls("ps") == 1 && calls("top") == 1)

        // A popup that opens asks for fresh lists, without waiting out the longer interval.
        request.processInterval = .milliseconds(100)
        request.energyInterval = .milliseconds(100)
        _ = await sampler.sample(request: request)
        try await waitUntil { calls("ps") == 2 && calls("top") == 2 }
        await sampler.cancelPendingReadings()
    }

    @MainActor
    @Test func changingWhatIsShownKeepsTheSamplersWorkAndStoppingEndsIt() async throws {
        let sampler = Sampler()
        let monitor = SystemMonitorViewModel(sampler: sampler)
        monitor.begin(SystemMonitorViewModel.menuBarClient)
        try await waitUntil { await sampler.detailed.contains(false) }
        monitor.begin("driveMenu")
        try await waitUntil { await sampler.detailed.contains(true) }
        monitor.end("driveMenu")
        try await waitUntil { await sampler.detailed.last == false }
        #expect(await sampler.stops == 0, "The next loop uses the process lists and baselines the last one had")

        monitor.end(SystemMonitorViewModel.menuBarClient)
        try await waitUntil { await sampler.stops == 1 }
    }

    @MainActor
    @Test func releasingTheMonitorEndsTheSamplersWork() async throws {
        let sampler = Sampler()
        var monitor: SystemMonitorViewModel? = SystemMonitorViewModel(sampler: sampler)
        monitor?.begin(SystemMonitorViewModel.menuBarClient)
        try await waitUntil { await !sampler.detailed.isEmpty }
        monitor = nil
        try await waitUntil { await sampler.stops == 1 }
    }

    @Test func theFanOnlyChangesSpeedWhenItShows() {
        func duration(_ rpm: Double) -> Double? { FanRotation.duration(rpm: rpm, reduceMotion: false) }
        #expect(!FanRotation.shouldChange(from: duration(1_840), to: duration(1_846)))
        #expect(FanRotation.shouldChange(from: duration(1_840), to: duration(2_600)))
        #expect(FanRotation.shouldChange(from: nil, to: duration(1_840)))
        #expect(FanRotation.shouldChange(from: duration(1_840), to: nil))
        #expect(!FanRotation.shouldChange(from: nil, to: nil))
    }

    @MainActor
    @Test func wideMenuBarReadingsStayInsideTheirImage() throws {
        // A column of pixels touching the edge would mean the text was cut off.
        for value in ["100%", "999.9 GB", "123456789"] {
            let image = UsageMenuBarLabel.image(title: "Memory", value: value, width: MenuBarItemLayout.compactWidth)
            let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            #expect(bitmap.pixelsWide == 96 && bitmap.pixelsHigh == 44)
            let opaque = (0..<bitmap.pixelsHigh).reduce(0) { total, y in
                total + (0..<bitmap.pixelsWide).filter { (bitmap.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 }.count
            }
            #expect(opaque > 100)
        }
        #expect(MenuBarCanvas.width(of: "888", size: 12, weight: .semibold) == MenuBarCanvas.width(of: "111", size: 12, weight: .semibold))
        #expect(MenuBarCanvas.Symbol("cachepop.no.such.symbol", size: 12) == nil)
    }
}

// MARK: - Power log

@Suite("Resource audit: power log")
struct ResourceAuditPowerLogTests {
    @Test func bothWaysTheLogWritesTheChargeAreRead() {
        let now = ISO8601DateFormatter().date(from: "2026-12-01T12:00:00Z")!
        let log = """
        2026-12-01 08:00:00 +0000 Sleep               	Entering Sleep state Using AC (Charge:91%)
        2026-12-01 09:06:17 +0000 Assertions          	Summary- [System: PrevIdle] Using AC(Charge: 80)
        2026-12-01 10:06:17 +0000 Assertions          	Summary- [System: PrevIdle] Using AC(Charge: 180)
        2026-12-01 11:06:17 +0000 Assertions          	Summary- [System: PrevIdle] Using AC(Charge: 70 and more)
        """
        let readings = PowerLogBatteryHistoryReader.parse(log, in: DateInterval(start: now.addingTimeInterval(-86_400), end: now))
        #expect(readings.map(\.percent) == [91, 80])
    }

    @Test func onlyMatchingLinesAreKeptHoweverTheOutputArrives() throws {
        let output = "first Charge:1\nnothing\nCharge:2 Charge:2\n\nlast Charge:3"
        for size in [1, 3, 7, 1_000] {
            var filter = try #require(ProcessCommandRunner.LineFilter("Charge:"))
            var rest = Array(output.utf8)[...]
            while !rest.isEmpty {
                filter.append(rest.prefix(size))
                rest = rest.dropFirst(size)
            }
            #expect(String(decoding: filter.finish(), as: UTF8.self) == "first Charge:1\nCharge:2 Charge:2\nlast Charge:3\n")
        }
        var none = try #require(ProcessCommandRunner.LineFilter("absent"))
        none.append(Array(output.utf8))
        #expect(none.count == "last Charge:3".utf8.count, "Only the line still arriving is held")
        #expect(none.finish().isEmpty)
        #expect(ProcessCommandRunner.LineFilter("") == nil)
    }

    @Test func aToolThatPrintsFarMoreThanTheLimitCanBeFiltered() async throws {
        let command = ToolCommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments: [
            "-c", "i=0; while [ $i -lt 4000 ]; do echo 'a line nobody needs'; i=$((i+1)); done; echo 'Charge: 80'"
        ])
        let runner = ProcessCommandRunner(maximumOutputBytes: 8_192, keepsLinesContaining: "Charge:", qualityOfService: .utility)
        let output = try await runner.run(command, timeout: 20)
        #expect(output.succeeded && output.stdout == "Charge: 80\n")

        // What's kept still has a limit.
        let noisy = ToolCommand(executable: URL(fileURLWithPath: "/usr/bin/yes"), arguments: ["Charge:"])
        await #expect(throws: CommandError.outputLimitExceeded) {
            _ = try await runner.run(noisy, timeout: 20)
        }
    }

    private actor Reader: BatteryChargeHistoryReading {
        private(set) var calls = 0
        func readings(in interval: DateInterval) async -> [BatteryChargeReading] { calls += 1; return [] }
    }
    private actor Sampler: SystemSampling {
        func sample(includeProcesses: Bool, includeDetails: Bool) async -> SystemSnapshot { SystemSnapshot() }
    }
    @MainActor
    private final class Processes: ProcessApplicationControlling {
        func canQuit(pid: Int32) -> Bool { false }
        func quit(pid: Int32) {}
        func retainDetails(for processIDs: Set<Int32>) {}
        func releaseDetails() {}
    }

    @MainActor
    @Test func theLogIsOnlyReadAgainAfterAGap() async throws {
        let reader = Reader()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = SystemMonitorViewModel(sampler: Sampler(),
                                          processor: ProcessorIdentity(name: "Fixture", performanceCores: 1, efficiencyCores: 1, topology: [:]),
                                          processApplications: Processes(), batteryHistoryReader: reader, now: { now })
        let snapshot = SystemSnapshot(battery: BatterySample(percent: 77, isCharging: false, isPluggedIn: true))
        func record(minutes: Int) async throws {
            for _ in 0..<minutes {
                now = now.addingTimeInterval(60)
                model.apply(snapshot)
            }
            // Lets any import that started finish.
            try await Task.sleep(for: .milliseconds(50))
        }
        model.apply(snapshot)
        try await waitUntil { await reader.calls == 1 }
        try await record(minutes: 180)
        #expect(await reader.calls == 1, "Nothing was missed, so the log has nothing to add")

        now = now.addingTimeInterval(1_800)
        model.apply(snapshot)
        try await waitUntil { await reader.calls == 2 }

        // A gap within the hour waits for the hour to be up.
        now = now.addingTimeInterval(600)
        model.apply(snapshot)
        try await record(minutes: 10)
        #expect(await reader.calls == 2)
        try await record(minutes: 45)
        #expect(await reader.calls == 3)
    }
}

// MARK: - Applications

@Suite("Resource audit: applications")
@MainActor
struct ResourceAuditApplicationsTests {
    /// Searches for files only finish when told to, or when cancelled.
    private final class Manager: ApplicationManaging {
        let apps: [ApplicationDetails]
        let files: [String: [ApplicationRelatedFile]]
        var held: Set<String> = []
        private(set) var removed: [(app: String, files: [String])] = []

        init(_ files: [String: [ApplicationRelatedFile]]) {
            self.files = files
            apps = files.keys.sorted().map {
                ApplicationDetails(id: $0, name: $0, path: "/fixture/\($0).app", bundleIdentifier: "com.fixture.\($0)",
                                   version: "1", sizeBytes: $0 == "A" ? 900 : 100, lastUsedDate: nil)
            }
        }

        func scanApplications(onProgress: @escaping @MainActor @Sendable (Double) -> Void) async -> [ApplicationDetails] { apps }
        func findRelatedFiles(for app: ApplicationDetails, installedBundleIDs: Set<String>?, priority: TaskPriority) async -> [ApplicationRelatedFile] {
            while held.contains(app.id) {
                do { try await Task.sleep(for: .milliseconds(5)) } catch { return [] }
            }
            return files[app.id] ?? []
        }
        func isRunning(_ app: ApplicationDetails) -> Bool { false }
        func quitIfRunning(_ app: ApplicationDetails) async -> Bool { true }
        func canMoveToTrash(_ app: ApplicationDetails) -> Bool { true }
        func uninstall(app: ApplicationDetails, removing relatedFiles: [ApplicationRelatedFile]) async throws -> UninstallResult {
            removed.append((app.id, relatedFiles.map(\.id)))
            return UninstallResult(app: app, bytesFreed: 0, filesRemoved: 1, failedPaths: [])
        }
    }

    private func file(_ id: String, _ bytes: Int64 = 10) -> ApplicationRelatedFile {
        ApplicationRelatedFile(id: id, path: "/fixture/\(id)", sizeBytes: bytes, category: "Caches")
    }

    @Test func anAppCannotBeUninstalledUntilItsFilesAreFound() async throws {
        let manager = Manager(["A": [file("a")]])
        manager.held = ["A"]
        let model = AppsViewModel(engine: manager, catalog: FakeAppCatalog())
        model.scan()
        try await waitUntil { model.isMeasuringLibraries }
        #expect(model.isScanning && !model.hasScanned && model.applications.isEmpty)
        #expect(!model.canRequestUninstall)
        model.requestUninstall()
        model.confirmUninstall()
        #expect(!model.isConfirming && !model.isUninstalling && manager.removed.isEmpty)

        manager.held = []
        try await waitUntil { model.canRequestUninstall }
        model.requestUninstall()
        #expect(model.isConfirming)
    }

    @Test func onlyWhatTheConfirmationListedIsRemoved() async throws {
        let manager = Manager(["A": [file("a"), file("b")]])
        let model = AppsViewModel(engine: manager, catalog: FakeAppCatalog())
        model.scan()
        try await waitUntil { model.canRequestUninstall && model.relatedFiles.count == 2 }
        model.toggleRelatedFile(file("b"))
        model.requestUninstall()
        #expect(model.pendingUninstall?.files.map(\.id) == ["a"])
        #expect(model.pendingUninstall?.bytes == 910)

        // Ticked again while the confirmation is open.
        model.toggleRelatedFile(file("b"))
        model.confirmUninstall()
        try await waitUntil { !model.isUninstalling }
        #expect(manager.removed.map(\.app) == ["A"] && manager.removed.first?.files == ["a"])

        model.confirmUninstall()
        #expect(!model.isUninstalling, "A confirmation is used once")
    }

    @Test func aScanClosesAnOpenConfirmation() async throws {
        let manager = Manager(["A": [file("a")]])
        let model = AppsViewModel(engine: manager, catalog: FakeAppCatalog())
        model.scan()
        try await waitUntil { model.canRequestUninstall }
        model.requestUninstall()
        model.scan()
        #expect(!model.isConfirming && model.pendingUninstall == nil)
    }

    @Test func allSizesAreReadyBeforeTheListAppears() async throws {
        let manager = Manager(["A": [file("a", 5)], "B": [file("b", 60_000)], "C": [file("c", 5)]])
        manager.held = ["B"]
        let model = AppsViewModel(engine: manager, catalog: FakeAppCatalog())
        model.scan()
        try await waitUntil { model.isMeasuringLibraries && model.scanProgress > 0.5 }
        #expect(model.isScanning && !model.hasScanned && model.applications.isEmpty)
        #expect(model.scanProgress < 1)
        manager.held = []
        try await waitUntil { model.hasScanned && !model.isScanning }
        #expect(model.scanProgress == 1)
        #expect(model.selectedAppID == "B")
        #expect(model.filteredApplications.map(\.id) == ["B", "A", "C"])
        #expect(model.relatedFiles == [file("b", 60_000)])
        #expect(model.applications.first { $0.id == "B" }?.librarySizeBytes == 60_000)
        #expect(model.applications.allSatisfy { $0.librarySizeBytes != nil })
        model.selectedAppID = "A"
        #expect(!model.isLoadingRelatedFiles && model.relatedFiles == [file("a", 5)])
        #expect(model.filteredApplications.map(\.id) == ["B", "A", "C"])
    }
}

// MARK: - Large Files and Photos

@Suite("Resource audit: selections")
@MainActor
struct ResourceAuditSelectionTests {
    private struct Scanner: LargeFilesScanning {
        let result: LargeFilesResult
        nonisolated func defaultRoots(home: URL) -> [URL] { [home] }
        nonisolated func scan(roots: [URL], threshold: Int64, progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult { result }
    }
    private nonisolated struct Classifier: FileClassifying {
        func kind(of url: URL) -> FileKind { url.pathExtension == "mov" ? .videos : .other }
    }
    private final class Actions: FileActionPerforming {
        private(set) var moved: [String] = []
        func moveToTrash(paths: [String], reviewed: [String: FileReviewIdentity]) async -> FileActionResult {
            moved += paths
            return FileActionResult(bytesFreed: 0, itemsRemoved: paths.count, errors: [])
        }
    }
    private nonisolated struct Restorer: TrashRestoring {
        func restore(_ items: [TrashedItem]) async -> RestoreOutcome { RestoreOutcome() }
    }
    private final class Desktop: DesktopInteracting {
        func chooseFolder(startingAt url: URL, message: String) -> URL? { nil }
        func open(_ url: URL) {}
    }

    private func found(_ path: String, _ size: Int64, shared: Bool = false) -> FoundFile {
        FoundFile(url: URL(fileURLWithPath: path), size: size, modified: nil, sharesStorage: shared)
    }

    @Test func largeFilesTotalsFollowTicksFiltersAndMoves() async throws {
        let movie = found("/fixture/movie.mov", 1_000)
        let archive = found("/fixture/archive.zip", 500)
        let copy = found("/fixture/copy.mov", 300, shared: true)
        let kept = found("/fixture/kept.mov", 300)
        let small = found("/fixture/small.txt", 20), smallCopy = found("/fixture/small copy.txt", 20)
        // The copy is a large file too, and counts once, as a copy.
        let result = LargeFilesResult(largeFiles: [movie, archive, copy],
                                      duplicates: [DuplicateSet(id: "1", files: [kept, copy]),
                                                   DuplicateSet(id: "2", files: [small, smallCopy])])
        let actions = Actions()
        let model = LargeFilesViewModel(home: URL(fileURLWithPath: "/fixture"), settings: nil, scanner: Scanner(result: result),
                                        classifier: Classifier(), fileActions: actions, restorer: Restorer(), desktop: Desktop())
        model.scan()
        try await waitUntil { model.phase == .results }
        #expect(model.reviewBytes == 1_820)
        #expect(model.largeFilesBytes == 1_500)
        #expect(model.count(of: .videos) == 2 && model.count(of: .other) == 1)

        model.kindFilter = .videos
        #expect(model.filteredLargeFiles == [movie, copy])
        #expect(model.previewableURLs.count == 6)
        model.kindFilter = nil

        model.selectExtraCopies()
        #expect(model.selectedIDs == [copy.id, smallCopy.id])
        #expect(model.selection.extraCopiesBytes == 320 && model.selection.largeFilesBytes == 0)
        #expect(model.selection.bytesIsUpperBound && model.setsWithEveryCopyTicked == 0)

        model.toggle(movie)
        model.toggle(small)
        model.selectedIDs.insert("/no/longer/listed")
        #expect(model.selection.count == model.selectedFiles.count && model.selection.count == 4)
        #expect(model.selection.bytes == model.selectedFiles.reduce(0) { $0 + $1.size })
        #expect(model.selection.largeFilesBytes == 1_000)
        #expect(model.setsWithEveryCopyTicked == 1)

        model.moveSelectedToTrash()
        try await waitUntil { !model.isMoving }
        #expect(Set(actions.moved) == [movie.id, copy.id, small.id, smallCopy.id])
        #expect(model.selection.count == 0 && model.selection.bytes == 0)
        #expect(model.reviewBytes == 500 && model.filteredLargeFiles == [archive])
        model.startOver()
        #expect(model.reviewBytes == 0 && model.filteredLargeFiles.isEmpty && model.previewableURLs.isEmpty)
    }

    private struct PhotoScanner: PhotoScanning {
        nonisolated func folders(home: URL) -> [URL] { [home] }
        nonisolated func scan(folders: [URL], includeLibrary: Bool, progress: @escaping @Sendable (Int, Int) -> Void) async -> PhotoScanResult {
            func photo(_ location: PhotoLocation, bytes: Int64?) -> AnalyzedPhoto {
                AnalyzedPhoto(id: location.photoID, location: location, name: "", date: nil, pixelWidth: 1, pixelHeight: 1, bytes: bytes,
                              isFavorite: false,
                              metrics: PhotoMetrics(sharpness: 1, brightness: 1, shadows: 0, highlights: 0, lowTone: 0, highTone: 255),
                              issue: nil)
            }
            guard includeLibrary || !folders.isEmpty else { return .empty }
            return PhotoScanResult(similar: [SimilarGroup(id: "1", photos: [
                photo(.file(URL(fileURLWithPath: "/fixture/best.jpg")), bytes: 100),
                photo(.file(URL(fileURLWithPath: "/fixture/extra.jpg")), bytes: 40),
                photo(.library("asset"), bytes: nil)
            ])], analyzedCount: 3)
        }
    }
    private nonisolated struct DeniedLibrary: PhotoLibraryManaging {
        func requestAccess() async -> Bool { false }
        func delete(_ identifiers: [String]) async throws {}
    }

    private func photos() -> PhotosViewModel {
        PhotosViewModel(home: URL(fileURLWithPath: "/fixture"), allowsLibrary: true, scanner: PhotoScanner(),
                        library: DeniedLibrary(), fileActions: Actions(), restorer: Restorer(), desktop: Desktop(),
                        clearThumbnails: {})
    }

    @Test func photoTotalsFollowTicks() async throws {
        let model = photos()
        model.scan()
        try await waitUntil { model.phase == .results }
        #expect(model.selection.count == 0)
        model.selectAllButBest()
        #expect(model.selection == PhotosViewModel.Selection(libraryCount: 1, fileCount: 1, bytes: 40))
        #expect(model.selection.count == model.selectedPhotos.count)
        model.deselectAll()
        #expect(model.selection.count == 0)
    }

    @Test func aLibraryScanWithoutAccessSaysNothingWasChecked() async throws {
        let model = photos()
        model.scope = .library
        model.scan()
        try await waitUntil { model.phase == .results }
        #expect(model.nothingWasChecked)

        model.scope = .both
        model.scan()
        try await waitUntil { model.phase == .results }
        #expect(model.libraryAccessDenied && !model.nothingWasChecked, "The folders were checked")
    }
}

// MARK: - Disk Usage and Login Items

@Suite("Resource audit: live lists")
@MainActor
struct ResourceAuditLiveListTests {
    /// The first entry is measured at once, and the second only once released.
    private final class SlowMeasurer: DiskUsageMeasuring, @unchecked Sendable {
        private let lock = NSLock()
        private var released = false
        func release() { lock.withLock { released = true } }
        nonisolated func entries(in folder: URL, adding extra: [UsageEntry]) async -> [UsageEntry] {
            ["quick", "slow"].map { UsageEntry(url: folder.appendingPathComponent($0), isDirectory: true) }
        }
        nonisolated func measure(_ entries: [UsageEntry], onMeasured: @escaping @Sendable (UsageEntry) async -> Void) async {
            for (index, var entry) in entries.enumerated() {
                while index > 0, !Task.isCancelled, !lock.withLock({ released }) {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                entry.bytes = 4_096
                await onMeasured(entry)
            }
        }
    }

    @Test func aFinishedFolderDoesNotWaitForASlowOne() async throws {
        let measurer = SlowMeasurer()
        let model = DiskUsageViewModel(home: URL(fileURLWithPath: "/fixture"),
                                       applications: URL(fileURLWithPath: "/fixture/Applications"), measurer: measurer)
        model.start()
        try await waitUntil { model.overviewEntries.first { $0.name == "quick" }?.bytes == 4_096 }
        #expect(model.phase == .measuring)
        #expect(model.overviewEntries.first { $0.name == "slow" }?.bytes == nil)
        measurer.release()
        try await waitUntil { model.phase == .ready }
        #expect(model.overviewEntries.allSatisfy { $0.bytes == 4_096 })
    }

    private struct Control: StartupControlling {
        let result: Result<[OpenAtLoginApp], StartupControlError>
        nonisolated func overrides() async -> LaunchOverrides { LaunchOverrides() }
        nonisolated func openAtLoginApps() async throws -> [OpenAtLoginApp] { try result.get() }
        nonisolated func set(_ item: LoginItem, on: Bool) async throws {}
    }
    private nonisolated struct EmptyListing: LoginItemsListing {
        func agents(overrides: LaunchOverrides) async -> [LoginItem] { [] }
        func apps(_ openAtLogin: [OpenAtLoginApp], remembering paths: [String]) async -> LoginAppListing {
            LoginAppListing(items: [], remembered: [])
        }
    }

    @Test func loginItemsOnlySaysNothingStartsWhenItCouldLook() async throws {
        for (result, found) in [(Result<[OpenAtLoginApp], StartupControlError>.success([]), true),
                                (.failure(.notAllowed), false), (.failure(.failed("Timed out")), false)] {
            let model = LoginItemsViewModel(control: Control(result: result), listing: EmptyListing())
            #expect(!model.foundNothing, "Nothing has been checked yet")
            model.scan()
            try await waitUntil { model.hasScanned }
            #expect(model.items.isEmpty)
            #expect(model.foundNothing == found)
        }
    }
}
