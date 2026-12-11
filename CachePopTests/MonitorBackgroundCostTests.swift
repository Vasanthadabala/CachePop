import AppKit
import Foundation
import Testing
@testable import CachePop

/// Answers at once with an empty reading.
private actor QuietSampler: SystemSampling {
    func sample(includeProcesses: Bool, includeDetails: Bool) async -> SystemSnapshot {
        SystemSnapshot(hasDetailedReadings: includeDetails)
    }
}

/// Answers at once with a reading that has a fan, and remembers what each reading asked for.
private actor FanSampler: SystemSampling {
    private(set) var requests: [MonitorReadRequest] = []
    func sample(includeProcesses: Bool, includeDetails: Bool) async -> SystemSnapshot {
        await sample(request: MonitorReadRequest(processes: includeProcesses, details: includeDetails))
    }
    func sample(request: MonitorReadRequest) async -> SystemSnapshot {
        requests.append(request)
        var snapshot = SystemSnapshot(hasDetailedReadings: request.details)
        snapshot.fans = [FanSample(index: 0, rpm: 1_800, minimum: 1_200, maximum: 5_800)]
        return snapshot
    }
}

@MainActor
private final class QuietProcesses: ProcessApplicationControlling {
    func canQuit(pid: Int32) -> Bool { false }
    func quit(pid: Int32) {}
    func retainDetails(for processIDs: Set<Int32>) {}
    func releaseDetails() {}
}

@MainActor
private func quietMonitor(now: @escaping () -> Date = { Date() }) -> SystemMonitorViewModel {
    SystemMonitorViewModel(
        sampler: QuietSampler(),
        processor: ProcessorIdentity(name: "Fixture", performanceCores: 1, efficiencyCores: 1, topology: [:]),
        processApplications: QuietProcesses(), now: now, workspaceNotifications: NotificationCenter())
}

@Suite("Monitor: what menu bar items read in the background", .serialized)
struct MonitorBackgroundCostTests {
    @MainActor
    @Test func onlyWhatShowsTemperaturesReadsThemEachSecond() {
        func demand(_ clients: Set<String>, window: Bool = false) -> MonitorDemand {
            MonitorDemand(clients: clients, visibleWindow: window, visibleMainWindow: window)
        }
        let quiet: [Set<String>] = [[SystemMonitorViewModel.processMenuBarClient], ["networkMenuBar"], ["batteryMenuBar"],
                                    ["gpuMenuBar"], ["driveMenuBar"], ["sensorsMenuBar"], [SystemMonitorViewModel.menuBarClient]]
        for clients in quiet { #expect(!demand(clients).temperatures, "\(clients)") }
        let live: [Set<String>] = [["sensorMenuBar"], ["fans"], ["recording"], ["cpuMenu"], ["temperatureMenu"],
                                   ["fanMenu"], ["menu"]]
        for clients in live { #expect(demand(clients).temperatures, "\(clients)") }
        // The sidebar's tooltip shows the chip's temperature in whole degrees: a reading a few
        // seconds old does for it. System Monitor charts them.
        #expect(!demand(["window"], window: true).temperatures, "Other pages of the window")
        #expect(demand(["window", "monitorDetails"], window: true).temperatures, "System Monitor")
        #expect(!MonitorDemand(clients: ["window", "monitorDetails"], visibleWindow: true,
                               visibleMainWindow: false).temperatures, "System Monitor covered")
        #expect(MonitorDemand(clients: ["fans", "cpuMenu"], visibleWindow: false, visibleMainWindow: false,
                              presentable: false).temperatures, "The fan heat check never waits")
    }

    @MainActor
    @Test func itemsNobodyIsLookingAtSampleIOReportGPUClientsAndDrivesLessOften() {
        let monitor = quietMonitor()
        func request(window: Bool = false) -> MonitorReadRequest {
            monitor.readRequest(includeDetails: true, visibleMainWindow: window)
        }
        let items = [SystemMonitorViewModel.processMenuBarClient, "gpuMenuBar", "batteryMenuBar", "sensorMenuBar"]
        for client in items { monitor.begin(client) }
        defer { for client in items { monitor.end(client) } }
        #expect(!request().performance, "Only a baseline every few seconds")
        #expect(request().gpuProcesses && request().gpuProcessInterval == MonitorReadRequest.backgroundInterval)
        #expect(!request().environment, "None of these show volumes or drive health")
        // A popup that opens still finds readings at most this old.
        #expect(MonitorReadRequest.backgroundInterval < .seconds(10))

        monitor.begin("cpuMenu")
        #expect(request().performance)
        monitor.end("cpuMenu")
        monitor.begin("gpuMenu")
        #expect(request().performance && request().gpuProcessInterval == MonitorReadRequest.visibleProcessInterval)
        monitor.end("gpuMenu")
        monitor.begin("driveMenuBar")
        #expect(request().environment, "The Drive popup opens with drive health ready")
        #expect(!request().volumes, "Only System Monitor lists the volumes")
        monitor.begin("driveMenu")
        #expect(request().environment && !request().volumes, "The Drive popup shows none either")
        monitor.end("driveMenu")
        monitor.end("driveMenuBar")
        monitor.begin("monitorDetails")
        #expect(request(window: true).performance && request(window: true).environment && request(window: true).volumes)
        #expect(!request(window: false).performance && !request(window: false).volumes, "Covered or closed")
        monitor.end("monitorDetails")
    }

    /// A window opened behind other apps, or behind a locked screen, counts as unseen. Its page
    /// used to show "Reading sensors…" until then, and the demo tour skipped its fan steps.
    @MainActor
    @Test func aPageOpenedWhereNobodyCanSeeItStillGetsAReadingWithFans() async throws {
        let sampler = FanSampler()
        let monitor = SystemMonitorViewModel(
            sampler: sampler,
            processor: ProcessorIdentity(name: "Fixture", performanceCores: 1, efficiencyCores: 1, topology: [:]),
            processApplications: QuietProcesses(), workspaceNotifications: NotificationCenter())
        monitor.windowVisibility = { (window: false, main: false) }
        monitor.begin("window")
        monitor.begin("monitorDetails")
        monitor.begin("section")
        defer { for client in ["section", "monitorDetails", "window"] { monitor.end(client) } }
        for _ in 0..<200 where monitor.snapshot == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(monitor.snapshot?.fans.isEmpty == false)
        try await Task.sleep(for: .milliseconds(50))
        let requests = await sampler.requests
        #expect(requests.count == 1, "One reading, not a loop nobody sees")
        #expect(requests.first?.details == true, "What the page reads when it can be seen")
    }

    @MainActor
    @Test func aVisiblePageReadsLiveWithFansAndFrequencies() async throws {
        let sampler = FanSampler()
        let monitor = SystemMonitorViewModel(
            sampler: sampler,
            processor: ProcessorIdentity(name: "Fixture", performanceCores: 1, efficiencyCores: 1, topology: [:]),
            processApplications: QuietProcesses(), workspaceNotifications: NotificationCenter())
        monitor.windowVisibility = { (window: true, main: true) }
        monitor.begin("window")
        monitor.begin("monitorDetails")
        defer { for client in ["monitorDetails", "window"] { monitor.end(client) } }
        for _ in 0..<200 where monitor.snapshot == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(monitor.snapshot?.fans.isEmpty == false)
        let first = try #require(await sampler.requests.first)
        #expect(first.details && first.performance && first.temperatures)
    }

    @MainActor
    @Test func reusedTemperaturesStayOutOfTheChartButCountForPeaks() {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let monitor = quietMonitor(now: { now })
        var snapshot = SystemSnapshot()
        snapshot.temperatures = .from([("CPU", 50)])
        monitor.apply(snapshot)
        #expect(monitor.temperatureHistory == [50])

        snapshot.temperatures = .from([("CPU", 70)])
        snapshot.hasLiveTemperatures = false
        now += 1
        monitor.apply(snapshot)
        #expect(monitor.temperatureHistory == [50], "A reused reading would draw flat steps")
        #expect(monitor.sensorMaximums.values.max() == 70)

        // Shown again a while later: the chart starts afresh instead of joining old and new.
        snapshot.temperatures = .from([("CPU", 60)])
        snapshot.hasLiveTemperatures = true
        now += 30
        monitor.apply(snapshot)
        #expect(monitor.temperatureHistory == [60])
    }
}
