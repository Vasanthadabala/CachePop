import AppKit
import Foundation
import Testing
@testable import CachePop

/// A helper that accepts speeds but can refuse to hand the fans back.
@MainActor
private final class StuckFans: FanControlling {
    var status: FanHelperStatus = .ready
    var speeds: [Int: Double] = [:]
    var failsRelease = false
    var onHelperRestarted: () -> Void = {}

    func install() throws {}
    func uninstall() async throws {}
    func openApprovalSettings() {}
    func setSpeed(fan: Int, rpm: Double) async throws { speeds[fan] = rpm }
    func setAllAutomatic() async throws {
        if failsRelease { throw FanControlError(message: "The fan helper didn't answer.") }
        speeds = [:]
    }
}

@MainActor
@Suite("Fan control: heat, wake and Auto Boost")
struct FanReviewFixTests {
    private let fans = [FanSample(index: 0, rpm: 1_800, minimum: 1_200, maximum: 5_800),
                        FanSample(index: 1, rpm: 1_900, minimum: 1_300, maximum: 6_200)]

    private func snapshot(_ fans: [FanSample], chipMax: Double) -> SystemSnapshot {
        var snapshot = SystemSnapshot()
        snapshot.fans = fans
        snapshot.temperatures = TemperatureSample(chipMax: chipMax)
        return snapshot
    }

    @Test func fullSpeedStaysOnAHotReadingButNotUnderThermalPressure() async {
        let controller = RecordingFanController()
        let control = FanControlViewModel(controller: controller, wakeNotifications: NotificationCenter())
        await control.applyMaximum(fans)

        // Handing these back could only slow them down.
        await control.checkSafety(temperatures: TemperatureSample(chipMax: 99), thermalState: .nominal)
        #expect(control.isCustom)
        #expect(controller.speeds == [0: 5_800, 1: 6_200])
        #expect(controller.releasedAll == 0)

        await control.checkSafety(temperatures: TemperatureSample(chipMax: 70), thermalState: .serious)
        #expect(!control.isCustom)
        #expect(controller.speeds.isEmpty)
    }

    @Test func heldSpeedsAreSentAgainAfterWaking() async {
        let center = NotificationCenter()
        let controller = RecordingFanController()
        let control = FanControlViewModel(controller: controller, wakeNotifications: center)
        let cool = snapshot(fans, chipMax: 60)
        control.targets = [0: 3_000, 1: 4_000]
        await control.apply(fans)

        // The SMC handed the fans back while the Mac slept.
        controller.speeds = [:]
        control.receive(cool, thermalState: .nominal)
        for _ in 0..<50 { await Task.yield() }
        #expect(controller.speeds.isEmpty, "Sent moments ago, so not sent again yet")

        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        for _ in 0..<100 where controller.speeds.count < 2 {
            control.receive(cool, thermalState: .nominal)
            await Task.yield()
        }
        #expect(controller.speeds == [0: 3_000, 1: 4_000])
        #expect(control.isCustom)
    }

    @Test func autoBoostWaitsWhenHandingBackACustomSpeedFails() async {
        let controller = StuckFans()
        let control = FanControlViewModel(controller: controller, wakeNotifications: NotificationCenter())
        await control.applyMaximum(fans)
        controller.failsRelease = true

        await control.enableAutoBoost(fans)
        #expect(control.mode == .custom, "Fans may still be held, so macOS isn't said to have them")
        #expect(controller.speeds == [0: 5_800, 1: 6_200])
        #expect(control.message?.contains("handed back") == true)
    }

    @Test func aCustomSpeedIsNotTakenAsTheBoostFloor() async {
        let controller = RecordingFanController()
        let control = FanControlViewModel(controller: controller, wakeNotifications: NotificationCenter())
        // Full Speed, and the fan is still turning that fast when Auto Boost starts.
        let spinning = [FanSample(index: 0, rpm: 5_800, minimum: 1_200, maximum: 5_800)]
        control.receive(snapshot(spinning, chipMax: 72), thermalState: .nominal)
        await control.applyMaximum(spinning)

        await control.enableAutoBoost(spinning)
        #expect(control.mode == .autoBoost)
        #expect(controller.speeds[0] == 4_350, "75% of maximum, not the custom speed")
    }

    @Test func aFanSlowingDownAfterABoostDoesNotRaiseTheFloor() async {
        let controller = RecordingFanController()
        let control = FanControlViewModel(controller: controller, wakeNotifications: NotificationCenter())
        let idle = [FanSample(index: 0, rpm: 1_800, minimum: 1_200, maximum: 5_800)]
        control.receive(snapshot(idle, chipMax: 60), thermalState: .nominal)
        await control.enableAutoBoost(idle)
        #expect(controller.speeds.isEmpty)

        control.receive(snapshot(idle, chipMax: 81), thermalState: .nominal)
        for _ in 0..<100 where controller.speeds.isEmpty { await Task.yield() }
        #expect(controller.speeds[0] == 5_800)
        control.receive(snapshot(idle, chipMax: 66), thermalState: .nominal)
        for _ in 0..<100 where !controller.speeds.isEmpty { await Task.yield() }
        #expect(controller.speeds.isEmpty)

        // Still slowing down from the boost when the lower rule matches again.
        let slowing = [FanSample(index: 0, rpm: 5_500, minimum: 1_200, maximum: 5_800)]
        control.receive(snapshot(slowing, chipMax: 72), thermalState: .nominal)
        for _ in 0..<100 where controller.speeds.isEmpty { await Task.yield() }
        #expect(controller.speeds[0] == 4_350)
    }
}

/// Answers at once with an empty reading.
private actor IdleSampler: SystemSampling {
    func sample(includeProcesses: Bool, includeDetails: Bool) async -> SystemSnapshot {
        SystemSnapshot(hasDetailedReadings: includeDetails)
    }
}

@MainActor
private final class NoProcessControl: ProcessApplicationControlling {
    func canQuit(pid: Int32) -> Bool { false }
    func quit(pid: Int32) {}
    func retainDetails(for processIDs: Set<Int32>) {}
    func releaseDetails() {}
}

@Suite("Monitor: unseen readings, GPU temperatures and recording")
struct MonitorReviewFixTests {
    @Test func onlyTheFanHeatCheckAndARecordingReadWhileNobodyCanSee() {
        let menus = MonitorDemand(clients: ["menuBar", SystemMonitorViewModel.processMenuBarClient, "networkMenuBar",
                                            "batteryMenuBar", "sensorMenuBar", "monitorDetails", "section"],
                                  visibleWindow: true, visibleMainWindow: true, presentable: false)
        #expect(!menus.sampling && !menus.details && !menus.processes && !menus.network)

        let fans = MonitorDemand(clients: ["fans", "menuBar", "batteryMenuBar"], visibleWindow: false,
                                 visibleMainWindow: false, presentable: false)
        #expect(fans.sampling && !fans.details && !fans.processes)

        let recording = MonitorDemand(clients: ["recording", "menuBar"], visibleWindow: false,
                                      visibleMainWindow: false, presentable: false)
        #expect(recording.sampling && recording.details)
    }

    @MainActor
    @Test func displaySleepAndUserSwitchingPauseUnseenReadings() async {
        let center = NotificationCenter()
        let monitor = SystemMonitorViewModel(
            sampler: IdleSampler(),
            processor: ProcessorIdentity(name: "Fixture", performanceCores: 1, efficiencyCores: 1, topology: [:]),
            processApplications: NoProcessControl(), workspaceNotifications: center)
        monitor.begin("batteryMenuBar")
        defer { monitor.end("batteryMenuBar") }
        func energy() -> Bool { monitor.readRequest(includeDetails: true, visibleMainWindow: false).energyProcesses }
        #expect(monitor.isPresentable && energy())

        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        for _ in 0..<100 where monitor.isPresentable { await Task.yield() }
        #expect(!monitor.isPresentable && !energy())
        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        for _ in 0..<100 where !monitor.isPresentable { await Task.yield() }
        #expect(monitor.isPresentable && energy())

        center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        for _ in 0..<100 where monitor.isPresentable { await Task.yield() }
        #expect(!monitor.isPresentable)
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        for _ in 0..<100 where !monitor.isPresentable { await Task.yield() }
        #expect(monitor.isPresentable)
    }

    @MainActor
    @Test func gpuTemperaturesAreReadWhileFansAreHeld() {
        let monitor = SystemMonitorViewModel(
            sampler: IdleSampler(),
            processor: ProcessorIdentity(name: "Fixture", performanceCores: 1, efficiencyCores: 1, topology: [:]),
            processApplications: NoProcessControl(), workspaceNotifications: NotificationCenter())
        #expect(!monitor.readRequest(includeDetails: false, visibleMainWindow: false).gpuTemperatures)
        monitor.begin("fans")
        #expect(monitor.readRequest(includeDetails: false, visibleMainWindow: false).gpuTemperatures)
        monitor.end("fans")
        #expect(!monitor.readRequest(includeDetails: false, visibleMainWindow: false).gpuTemperatures)
    }

    @Test func aRecordingKeepsItsNewestReadingsInOrder() {
        func record(_ minute: Int) -> MonitorLogRecord {
            MonitorLogRecord(snapshot: SystemSnapshot(), date: Date(timeIntervalSince1970: Double(minute) * 60))
        }
        var log = MonitorLog(limit: 3)
        for minute in 0..<5 { log.append(record(minute)) }
        #expect(log.count == 3)
        #expect(log.records.map { $0.values[0] } == [2, 3, 4].map { record($0).values[0] })

        log.removeAll()
        #expect(log.isEmpty && log.records.isEmpty)
        log.append(record(7))
        #expect(log.records.map { $0.values[0] } == [record(7).values[0]])
    }
}
