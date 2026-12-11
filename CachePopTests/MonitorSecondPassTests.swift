import Darwin
import Foundation
import Observation
import os
import Testing
@testable import CachePop

/// Remembers whether each read of drive health also asked for the volumes.
private actor RecordedEnvironment {
    private(set) var includesVolumes: [Bool] = []
    func read(_ volumes: Bool) -> MonitorEnvironment {
        includesVolumes.append(volumes)
        let volume = MountedVolume(id: "/", name: "Fixture", format: "APFS", total: 2, available: 1, isReadOnly: false)
        return MonitorEnvironment(volumes: volumes ? [volume] : [], hasLoaded: volumes)
    }
}

private actor SilentSampler: SystemSampling {
    func sample(includeProcesses: Bool, includeDetails: Bool) async -> SystemSnapshot {
        SystemSnapshot(hasDetailedReadings: includeDetails)
    }
}

@Suite("Monitor: second resource pass", .serialized)
struct MonitorSecondPassTests {
    /// The Drive item's popup shows drive health and no volumes. Reading every volume's free
    /// space each 15 seconds for it cost about 16 ms of CPU time each time.
    @Test func theDriveItemReadsDriveHealthAloneAndAPageGetsTheVolumesAtOnce() async throws {
        let recorded = RecordedEnvironment()
        let sampler = SystemSampler(batteryHealthSource: { nil }, environmentSource: { await recorded.read($0) })
        var request = MonitorReadRequest(processes: false, details: true)
        request.volumes = false
        _ = await sampler.sample(request: request)
        for _ in 0..<200 where await recorded.includesVolumes.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await recorded.includesVolumes == [false])

        // System Monitor opens: the volumes come with the next readings, not 15 seconds later.
        request.volumes = true
        var reading = await sampler.sample(request: request)
        for _ in 0..<200 where !reading.environment.hasLoaded {
            try await Task.sleep(for: .milliseconds(5))
            reading = await sampler.sample(request: request)
        }
        #expect(reading.environment.volumes.map(\.id) == ["/"])
        #expect(await recorded.includesVolumes == [false, true])

        // Read once, they last the usual 15 seconds, for the page and for the item alike.
        _ = await sampler.sample(request: request)
        request.volumes = false
        _ = await sampler.sample(request: request)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await recorded.includesVolumes == [false, true])
        await sampler.cancelPendingReadings()
    }

    @MainActor
    @Test func theFanSpeedTextIgnoresJitterButShowsRealChanges() {
        #expect(!FanSpeedText.changes(from: 1_840, to: 1_846))
        #expect(!FanSpeedText.changes(from: 1_840, to: 1_831))
        #expect(FanSpeedText.changes(from: 1_840, to: 1_870))
        #expect(!FanSpeedText.changes(from: 1_200, to: 1_209), "At least 10 rpm")
        #expect(FanSpeedText.changes(from: 1_200, to: 1_212))
        #expect(FanSpeedText.changes(from: 0, to: 1_200), "Starting")
        #expect(FanSpeedText.changes(from: 1_200, to: 0), "Stopping")
        #expect(!FanSpeedText.changes(from: 0, to: 0))
        #expect(FanSpeedText.changes(from: nil, to: 1_840))
        #expect(FanSpeedText.changes(from: 1_840, to: nil))
        #expect(!FanSpeedText.changes(from: nil, to: nil))
        #expect(SystemMonitorViewModel.menuBarFanSpeed(rpm: 1_839.6) == "1840 rpm")
        let snapshot = SystemSnapshot(fans: [FanSample(index: 0, rpm: 1_839.6, minimum: 1_200, maximum: 5_800)])
        #expect(SystemMonitorViewModel.menuBarFanSpeed(snapshot) == "1840 rpm")
    }

    @Test func theDriveItemAsksForItsFullFigureOnlyAfterARealChange() async throws {
        let gb: Int64 = 1_000_000_000
        #expect(DriveItemRefresh.isDue(free: 100 * gb, total: 500 * gb, lastFree: nil), "The first reading")
        #expect(DriveItemRefresh.isDue(free: nil, total: nil, lastFree: 100 * gb), "No quick count")
        #expect(!DriveItemRefresh.isDue(free: 100 * gb + 50_000_000, total: 500 * gb, lastFree: 100 * gb))
        #expect(DriveItemRefresh.isDue(free: 100 * gb - DriveItemRefresh.largestThreshold, total: 500 * gb,
                                       lastFree: 100 * gb))
        #expect(DriveItemRefresh.threshold(totalBytes: 128 * gb) == 128_000_000, "A tenth of a percent")
        #expect(DriveItemRefresh.threshold(totalBytes: 2_000 * gb) == DriveItemRefresh.largestThreshold)
        let space = try #require(await DriveItemRefresh.fileSystemSpace(at: FileManager.default.temporaryDirectory))
        #expect(space.total > 0 && space.free >= 0 && space.free <= space.total)
        #expect(await DriveItemRefresh.fileSystemSpace(at: URL(fileURLWithPath: "/no/such/cachepop/folder")) == nil)
    }

    @Test func thePrimaryInterfaceIsAskedAgainAfterAChangeOrAMinute() {
        let now = ContinuousClock.now
        var cache = PrimaryInterface.Cache(value: "en0", date: now)
        #expect(PrimaryInterface.isFresh(cache, at: now + .seconds(59)))
        #expect(!PrimaryInterface.isFresh(cache, at: now + PrimaryInterface.maximumAge))
        #expect(!PrimaryInterface.isFresh(cache, at: now - .seconds(1)), "A clock that went back")
        cache.date = nil
        #expect(!PrimaryInterface.isFresh(cache, at: now), "After a change notice")
    }

    /// Interfaces are now found by the index in their link address, not by asking for it by
    /// name. Each one's counters, asked for by name afterwards, can only have grown since.
    @Test func networkReadingsCountEachWiredAndWirelessInterfaceByItsOwnIndex() throws {
        guard let reading = NetworkReader.reading() else { return }
        #expect(!reading.interfaceCounters.isEmpty)
        for (name, counted) in reading.interfaceCounters {
            #expect(name.hasPrefix("en"))
            let index = if_nametoindex(name)
            try #require(index > 0)
            var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL]
            var data = ifmibdata()
            var size = MemoryLayout<ifmibdata>.size
            try #require(sysctl(&mib, UInt32(mib.count), &data, &size, nil, 0) == 0)
            #expect(data.ifmd_data.ifi_ibytes >= counted.read && data.ifmd_data.ifi_obytes >= counted.written, "\(name)")
        }
        if reading.localAddress != nil { #expect(reading.interface != nil) }
    }

    @MainActor
    @Test func settingsFanRowIsOnlyRedrawnWhenFansAppearOrGo() {
        let monitor = SystemMonitorViewModel(sampler: SilentSampler())
        #expect(!monitor.reportsFans)
        let fan = FanSample(index: 0, rpm: 1_800, minimum: 1_200, maximum: 5_800)
        monitor.apply(SystemSnapshot(fans: [fan]))
        #expect(monitor.reportsFans)
        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = monitor.reportsFans
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        var faster = fan
        faster.rpm = 1_850
        monitor.apply(SystemSnapshot(fans: [faster]))
        #expect(changes.withLock { $0 } == 0)
        monitor.apply(SystemSnapshot(fans: []))
        #expect(changes.withLock { $0 } == 1)
        #expect(!monitor.reportsFans)
    }
}
