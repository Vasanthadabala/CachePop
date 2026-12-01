import Foundation
import Testing
@testable import CachePop

@Suite("Functional audit: Disk Usage and System Monitor")
struct FunctionalAuditMonitorTests {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return value
    }

    // MARK: Disk Usage

    @MainActor
    private func settle(_ model: DiskUsageViewModel) async throws {
        for _ in 0..<400 where model.isMeasuringCurrent { try await Task.sleep(for: .milliseconds(5)) }
    }

    @MainActor
    @Test func goingBackToAFolderWhoseListingWasReleasedMeasuresItAgain() async throws {
        let fixture = try Fixture()
        let applications = try fixture.dir("Applications")
        try fixture.file("Outer/Inner/data", bytes: 40_000)
        try fixture.file("Outer/note", bytes: 1_000)
        let outer = fixture.url("Outer")
        let model = DiskUsageViewModel(home: fixture.home, applications: applications)
        model.start()
        try await settle(model)
        model.open(UsageEntry(url: outer, isDirectory: true))
        try await settle(model)
        let measured = model.currentEntries
        #expect(Set(measured.map(\.name)) == ["Inner", "note"])
        model.open(UsageEntry(url: fixture.url("Outer/Inner"), isDirectory: true))
        try await settle(model)

        // Trimming (memory pressure, or the window closing) keeps only the overview and the
        // folder on screen, so the folder above it loses its listing while still in the path.
        model.releaseInactiveListings()
        #expect(model.listings[outer.path] == nil)

        model.goBack(to: 0)
        #expect(model.path == [outer])
        #expect(model.isMeasuringCurrent, "A folder without a listing must be measured, not shown as empty.")
        try await settle(model)
        #expect(Set(model.currentEntries.map(\.name)) == ["Inner", "note"])
        #expect(model.currentEntries.allSatisfy { $0.bytes != nil })
        #expect(model.currentEntries.compactMap(\.bytes).reduce(0, +) == measured.compactMap(\.bytes).reduce(0, +))
        // Also keeps the fixture's files in place until the second measurement has finished.
        #expect(fixture.exists("Outer/note"))
    }

    @Test func diskBreakdownNeverAddsUpToMoreThanTheDisk() {
        func total(_ parts: DiskBreakdown) -> Int64 { parts.applications + parts.home + parts.other + parts.free }
        let disk = DiskInfo(totalBytes: 245, availableBytes: 95)
        #expect(disk.usedBytes == 150)

        let usual = DiskBreakdown(disk: disk, applicationsBytes: 20, homeBytes: 100)
        #expect(usual.applications == 20 && usual.home == 100 && usual.other == 30 && usual.free == 95)
        #expect(total(usual) == disk.totalBytes)

        // Clones and hard links are measured once per copy: Home alone "holds" more than is in use.
        let shared = DiskBreakdown(disk: disk, applicationsBytes: 20, homeBytes: 220)
        #expect(shared.applications == 20 && shared.home == 130 && shared.other == 0 && shared.free == 95)
        #expect(total(shared) == disk.totalBytes)

        let largeApplications = DiskBreakdown(disk: disk, applicationsBytes: 400, homeBytes: 50)
        #expect(largeApplications.applications == 150 && largeApplications.home == 0 && largeApplications.other == 0)
        #expect(total(largeApplications) == disk.totalBytes)

        let unread = DiskBreakdown(disk: .empty, applicationsBytes: 5, homeBytes: 5)
        #expect(total(unread) == 0)
        #expect(DiskBreakdown(disk: disk, applicationsBytes: -1, homeBytes: -1).other == 150)
    }

    // MARK: Mounted volumes

    @Test func mountedVolumesShowFindersFreeSpaceAndFallBackToTheFileSystem() {
        // Figures read on a 245 GB startup disk with about 6 GB purgeable.
        #expect(MonitorEnvironmentReader.freeSpace(importantUsage: 47_967_131_479, fileSystem: 41_727_332_352) == 47_967_131_479)
        #expect(MonitorEnvironmentReader.freeSpace(importantUsage: 0, fileSystem: 41_727_332_352) == 41_727_332_352)
        #expect(MonitorEnvironmentReader.freeSpace(importantUsage: nil, fileSystem: 41_727_332_352) == 41_727_332_352)
        let volume = MountedVolume(id: "/", name: "Startup disk", format: "APFS", total: 245_107_195_904,
                                   available: MonitorEnvironmentReader.freeSpace(importantUsage: 47_967_131_479, fileSystem: 41_727_332_352),
                                   isReadOnly: false)
        let disk = DiskInfo(totalBytes: 245_107_195_904, availableBytes: 47_967_131_479)
        #expect(volume.usedFraction == disk.usedFraction)
    }

    @Test func startupDiskIsDescribedByItsDataVolume() {
        let mounted: Set<String> = ["/", "/System/Volumes/Data", "/System/Volumes/VM", "/Volumes/Backup"]
        #expect(MonitorEnvironmentReader.detailsMountPoint(for: "/", mounted: mounted) == "/System/Volumes/Data")
        #expect(MonitorEnvironmentReader.detailsMountPoint(for: "/Volumes/Backup", mounted: mounted) == "/Volumes/Backup")
        #expect(MonitorEnvironmentReader.detailsMountPoint(for: "/", mounted: ["/", "/Volumes/Backup"]) == "/")
    }

    /// Reads the real startup disk once. Read-only.
    @Test func liveStartupDiskIsNotReportedAsReadOnly() {
        guard let startup = MonitorEnvironmentReader.volumes().first(where: { $0.id == "/" }),
              FileManager.default.fileExists(atPath: MonitorEnvironmentReader.dataVolumePath) else { return }
        #expect(!startup.isReadOnly, "The sealed system snapshot at / is read-only; the startup disk is not.")
    }

    // MARK: Readings

    @Test func processListIsReadInTheCLocale() async throws {
        let runner = FakeCommandRunner { _ in CommandOutput(status: 0, stdout: "", stderr: "") }
        let sampler = SystemSampler(runner: runner)
        _ = await sampler.sample(includeProcesses: true, includeDetails: false)
        for _ in 0..<100 where runner.calls.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await sampler.cancelPendingReadings()
        let command = try #require(runner.calls.first { $0.executable.lastPathComponent == "ps" })
        #expect(command.environment["LC_ALL"] == "C")
        // What `ps` prints for the same process under a German locale, and under C.
        #expect(ProcessListParser.parse("  417   1,1  72432 /System/Library/WindowServer").isEmpty)
        #expect(ProcessListParser.parse("  417   1.1  72432 /System/Library/WindowServer").first?.cpuPercent == 1.1)
    }

    @Test func gpuPowerCountsTheGPUOnce() {
        // "GPU Energy" is the whole GPU: "GPU" plus "GPU SRAM", in finer units.
        #expect(PerformanceTelemetry.gpuWatts([(name: "GPU", watts: 2), (name: "GPU SRAM", watts: 0.25),
                                               (name: "GPU Energy", watts: 2.25)]) == 2.25)
        #expect(PerformanceTelemetry.gpuWatts([(name: "GPU Energy", watts: 1.5)]) == 1.5)
        // Without the whole, or with it frozen at zero, the parts are what there is.
        #expect(PerformanceTelemetry.gpuWatts([(name: "GPU", watts: 2), (name: "GPU SRAM", watts: 0.25)]) == 2.25)
        #expect(PerformanceTelemetry.gpuWatts([(name: "GPU", watts: 2), (name: "GPU SRAM", watts: 0.25),
                                               (name: "GPU Energy", watts: 0)]) == 2.25)
        #expect(PerformanceTelemetry.gpuWatts([(name: "GPU", watts: 0), (name: "GPU Energy", watts: 0)]) == 0)
        #expect(PerformanceTelemetry.gpuWatts([(name: "CPU Energy", watts: 3)]) == nil)
        #expect(PerformanceTelemetry.gpuWatts([]) == nil)
    }

    @Test func energyListLeavesOutTheToolThatMeasuresIt() {
        // `top -l 2 -s 1 -n 8 -o power -stats pid,command,power`: the first sample has no interval.
        let output = """
        Processes: 612 total, 3 running, 609 sleeping, 3290 threads
        2026/11/28 16:02:11
        Load Avg: 2.10, 2.35, 2.40

        PID    COMMAND          POWER
        14767  top              0.0
        417    WindowServer     0.0

        Processes: 612 total, 2 running, 610 sleeping, 3288 threads
        2026/11/28 16:02:12

        PID    COMMAND          POWER
        6570   Safari Web Conte 6.9
        14767  top              6.3
        417    WindowServer     2.1
        557    com.apple.Driver 3.1
        901    topgrade         0.4
        """
        let result = EnergyProcessUsage.parse(output)
        #expect(result.map(\.name) == ["Safari Web Conte", "com.apple.Driver", "WindowServer", "topgrade"])
        #expect(result.map(\.pid) == [6570, 557, 417, 901])
        #expect(EnergyProcessUsage.parse("PID COMMAND POWER\n14767 top 6.3").isEmpty)
    }

    // MARK: Charts

    @MainActor
    @Test func chartsStartAgainAfterAPauseAndStoredHistoriesAreKept() {
        let start = ISO8601DateFormatter().date(from: "2026-11-19T10:00:00+05:30")!
        var now = start
        let monitor = SystemMonitorViewModel(sampler: AuditIdleSampler(),
                                            processor: ProcessorIdentity(name: "Fixture", performanceCores: 1, efficiencyCores: 1, topology: [:]),
                                            processApplications: AuditProcesses(), calendar: calendar, now: { now })

        func reading(counter: UInt64, detailed: Bool = true) -> SystemSnapshot {
            var snapshot = SystemSnapshot()
            snapshot.cpu = CPUSample(total: 0.5)
            snapshot.memory = MemorySample(total: 100, app: 40, swapUsed: 10)
            snapshot.temperatures = TemperatureSample(chip: 50)
            snapshot.hasDetailedReadings = detailed
            guard detailed else { return snapshot }
            let activity = Throughput(inPerSecond: 1_000, outPerSecond: 2_000)
            snapshot.disk = activity
            snapshot.driveActivity = [DriveActivity(id: "drive", counters: ByteCounters(), throughput: activity)]
            snapshot.gpus = [GPUSample(id: "gpu", name: "GPU", utilization: 0.4, renderer: 0.3, tiler: 0.2, memoryBytes: nil)]
            snapshot.battery = BatterySample(percent: 78, isCharging: false, isPluggedIn: true,
                                             cycleCount: nil, health: nil, minutesRemaining: nil)
            snapshot.electricalSensors = [ElectricalSensor(id: "PSTR", name: "System", kind: .power, value: 12)]
            snapshot.performance = PerformanceSample(neuralWatts: 0.2, displayFramesPerSecond: 60)
            snapshot.network = Throughput(inPerSecond: 500, outPerSecond: 100)
            snapshot.hasNetworkReadings = true
            let bytes = ByteCounters(read: counter, written: counter)
            snapshot.networkReading = NetworkReading(counters: bytes, interface: "en0", localAddress: nil,
                                                     interfaceCounters: ["en0": bytes])
            return snapshot
        }
        // How many readings each chart holds: the five that every reading feeds, then the rest.
        func counts() -> [Int] {
            let live: [[Double]] = [monitor.cpuHistory, monitor.memoryHistory, monitor.memoryPressureHistory,
                                    monitor.swapHistory, monitor.temperatureHistory]
            let other: [[Double]?] = [monitor.batteryHistory, monitor.powerHistory, monitor.displayFrameHistory,
                                      monitor.neuralPowerHistory, monitor.networkInHistory, monitor.networkOutHistory,
                                      monitor.diskReadHistory, monitor.diskWriteHistory, monitor.gpuHistories["gpu"],
                                      monitor.rendererHistories["gpu"], monitor.tilerHistories["gpu"],
                                      monitor.driveReadHistories["drive"], monitor.driveWriteHistories["drive"]]
            return live.map(\.count) + other.map { $0?.count ?? 0 }
        }
        let used = ByteCounters(read: 400, written: 400)

        // Five readings a second apart are one continuous stretch.
        for index in 0..<5 {
            now = start.addingTimeInterval(Double(index))
            monitor.apply(reading(counter: 1_000 + UInt64(index) * 100))
        }
        #expect(counts() == Array(repeating: 5, count: 18))
        #expect(monitor.networkUsage.today(at: now, calendar: calendar) == used)
        #expect(monitor.chargeHistory.readings.count == 1)

        // Ten minutes with nothing on screen: the old readings are not "2 min ago … Now".
        now = start.addingTimeInterval(604)
        monitor.apply(reading(counter: 9_000_000))
        #expect(counts() == Array(repeating: 1, count: 18))
        #expect(monitor.cpuHistory == [0.5])
        // What is kept by time, not drawn as a run of readings, stays.
        #expect(monitor.networkUsage.today(at: now, calendar: calendar) == used)
        #expect(monitor.chargeHistory.readings.count == 2)

        // Live readings carry on (a menu bar item needs them) while nothing asks for details.
        for second in 1...12 {
            now = start.addingTimeInterval(604 + Double(second))
            monitor.apply(reading(counter: 0, detailed: false))
        }
        #expect(monitor.cpuHistory.count == 13)
        #expect(monitor.diskReadHistory.count == 1)
        now = start.addingTimeInterval(617)
        monitor.apply(reading(counter: 9_500_000))
        #expect(monitor.cpuHistory.count == 14, "Readings that never stopped keep their chart.")
        #expect(monitor.temperatureHistory.count == 14)
        #expect(Array(counts().dropFirst(5)) == Array(repeating: 1, count: 13))
        #expect(monitor.networkUsage.today(at: now, calendar: calendar) == used)
    }
}

private actor AuditIdleSampler: SystemSampling {
    func sample(includeProcesses: Bool, includeDetails: Bool) async -> SystemSnapshot { SystemSnapshot() }
}

@MainActor
private final class AuditProcesses: ProcessApplicationControlling {
    func canQuit(pid: Int32) -> Bool { false }
    func quit(pid: Int32) {}
    func retainDetails(for processIDs: Set<Int32>) {}
    func releaseDetails() {}
}
