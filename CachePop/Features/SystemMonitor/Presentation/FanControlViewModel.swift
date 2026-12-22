import AppKit
import Foundation
import Observation

/// Fan control in System Monitor: Automatic (macOS decides) or a fixed speed per fan.
///
/// Safety: speeds are clamped to the range each fan reports, and fans go back to automatic when
/// the Mac gets hot, when CachePop quits, and (in the helper) when CachePop disconnects.
@Observable
@MainActor
final class FanControlViewModel {
    enum Mode: String, CaseIterable, Identifiable {
        case automatic, custom, autoBoost
        var id: String { rawValue }
        var title: String {
            switch self { case .automatic: "Automatic"; case .custom: "Custom"; case .autoBoost: "Auto Boost" }
        }
    }

    /// Auto Boost waits this many degrees below the release temperature before boosting again.
    static let resumeMargin: Double = 5
    /// How often held speeds are sent again, in case something else handed the fans back.
    static let reassertInterval: Duration = .seconds(30)
    static let heatPauseMessage = "The Mac got hot, so macOS has the fans. Auto Boost resumes as it cools."

    private(set) var status: FanHelperStatus
    private(set) var mode: Mode = .automatic
    /// Chosen speed per fan, in rpm.
    var targets: [Int: Double] = [:]
    private(set) var isWorking = false
    var message: String?
    var boostRules: [FanBoostRule] { didSet { onBoostRulesChanged(boostRules) } }
    var onBoostRulesChanged: ([FanBoostRule]) -> Void = { _ in }
    private(set) var activeBoostPercent: Double?
    /// Auto Boost handed the fans back because of heat, and waits for the Mac to cool.
    private(set) var isBoostCoolingDown = false
    private var activeBoostRules: Set<UUID> = []
    /// What macOS was running when Auto Boost was turned on. Kept until Auto Boost ends: fans
    /// still slowing down from an earlier boost must not become the floor.
    private var boostFloor: [Int: Double] = [:]
    private var appliedBoostTargets: [Int: Double] = [:]
    private var latestTemperatures = TemperatureSample()
    @ObservationIgnored private var latestFans: [FanSample] = []
    private var commandRevision = 0
    @ObservationIgnored private var isReleasingForHeat = false
    @ObservationIgnored private var isReasserting = false
    /// The speed the helper last accepted for each fan, with that fan's maximum.
    @ObservationIgnored private var heldSpeeds: [Int: HeldSpeed] = [:]
    @ObservationIgnored private var lastHeldSend: ContinuousClock.Instant?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private let wakeNotifications: NotificationCenter

    private struct HeldSpeed {
        let rpm: Double
        let maximum: Double
    }

    /// Keeps System Monitor sampling while fans are on a fixed speed, for the heat check.
    var onModeChanged: (Mode) -> Void = { _ in }

    private let controller: any FanControlling

    init(controller: any FanControlling, boostRules: [FanBoostRule] = FanBoostRule.defaults,
         wakeNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.controller = controller
        self.boostRules = boostRules
        self.wakeNotifications = wakeNotifications
        status = controller.status
        controller.onHelperRestarted = { [weak self] in
            Task { await self?.helperRestarted() }
        }
        wakeObserver = wakeNotifications.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                     queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDidWake() }
        }
    }

    isolated deinit {
        if let wakeObserver { wakeNotifications.removeObserver(wakeObserver) }
    }

    var isCustom: Bool { mode == .custom }
    var needsMonitoring: Bool { mode != .automatic }

    func receive(_ snapshot: SystemSnapshot, thermalState: ProcessInfo.ThermalState) {
        latestTemperatures = snapshot.temperatures
        latestFans = snapshot.fans
        guard needsMonitoring else { return }
        Task {
            await checkSafety(temperatures: snapshot.temperatures, thermalState: thermalState)
            let reading = Self.heatReading(snapshot.temperatures)
            guard reading < FanHelperConstants.releaseTemperature,
                  thermalState != .serious, thermalState != .critical else { return }
            if mode == .autoBoost, isBoostCoolingDown {
                guard reading < FanHelperConstants.releaseTemperature - Self.resumeMargin else { return }
                isBoostCoolingDown = false
                if message == Self.heatPauseMessage { message = nil }
            }
            if mode == .autoBoost, !isWorking, !isReasserting {
                await evaluateBoost(snapshot.fans, temperatures: snapshot.temperatures)
            }
            await reassertHeldSpeedsIfDue()
        }
    }

    func enableAutoBoost(_ fans: [FanSample]) async {
        guard status == .ready, !fans.isEmpty else { return }
        // Speeds macOS chose are the floor; a custom speed being handed back isn't one.
        let wasAutomatic = mode == .automatic
        await setAutomatic()
        // Handing back failed, so a custom speed may still be held: don't say macOS has the fans.
        guard mode == .automatic else { return }
        guard Self.heatReading(latestTemperatures) < FanHelperConstants.releaseTemperature,
              ProcessInfo.processInfo.thermalState != .serious, ProcessInfo.processInfo.thermalState != .critical else {
            message = "The Mac is hot. Fans stay on automatic."
            return
        }
        boostFloor = Dictionary(uniqueKeysWithValues: fans.map { ($0.index, wasAutomatic ? $0.rpm : $0.minimum) })
        setMode(.autoBoost)
        await evaluateBoost(fans, temperatures: latestTemperatures)
    }

    private func evaluateBoost(_ fans: [FanSample], temperatures: TemperatureSample) async {
        guard mode == .autoBoost, status == .ready, !isWorking, !isReasserting else { return }
        guard !fans.isEmpty else {
            await setAutomatic()
            if !needsMonitoring { message = "Fan readings became unavailable, so fans went back to automatic." }
            return
        }
        let evaluation = FanBoostEvaluation.evaluate(rules: boostRules, temperatures: temperatures,
                                                     previous: activeBoostRules)
        activeBoostRules = evaluation.active
        activeBoostPercent = evaluation.percent
        guard let percent = evaluation.percent else {
            guard !appliedBoostTargets.isEmpty else { return }
            isWorking = true
            defer { isWorking = false }
            do {
                try await controller.setAllAutomatic()
                appliedBoostTargets = [:]
                heldSpeeds = [:]
                lastHeldSend = nil
            } catch {
                message = error.localizedDescription
                await setAutomatic()
            }
            return
        }
        let desired = Dictionary(uniqueKeysWithValues: fans.map { fan in
            (fan.index, FanWritePlan.clamp(max(fan.maximum * percent / 100, boostFloor[fan.index] ?? fan.minimum),
                                           minimum: fan.minimum, maximum: fan.maximum))
        })
        guard desired != appliedBoostTargets else { return }
        let revision = commandRevision
        isWorking = true
        defer { if revision == commandRevision { isWorking = false } }
        do {
            for fan in fans {
                guard revision == commandRevision, mode == .autoBoost else { return }
                let rpm = desired[fan.index] ?? fan.minimum
                try await controller.setSpeed(fan: fan.index, rpm: rpm)
                guard revision == commandRevision else { return }
                heldSpeeds[fan.index] = HeldSpeed(rpm: rpm, maximum: fan.maximum)
            }
            guard revision == commandRevision else { return }
            appliedBoostTargets = desired
            lastHeldSend = .now
            message = nil
        } catch {
            message = error.localizedDescription
            await setAutomatic()
        }
    }

    func refreshStatus() {
        status = controller.status
    }

    func install() {
        do {
            try controller.install()
        } catch {
            message = "The fan helper couldn't be installed: \(error.localizedDescription)"
        }
        refreshStatus()
        if status == .needsApproval {
            message = "Allow “CachePop” in System Settings › General › Login Items & Extensions, then come back."
            controller.openApprovalSettings()
        }
    }

    func openApprovalSettings() {
        controller.openApprovalSettings()
    }

    func uninstall() async {
        await setAutomatic()
        do {
            try await controller.uninstall()
            // launchd stops the helper, which hands every fan back as it goes.
            setMode(.automatic)
            message = "The fan helper was removed."
        } catch {
            message = "The fan helper couldn't be removed: \(error.localizedDescription)"
        }
        refreshStatus()
    }

    /// The speed shown on a fan's slider: the chosen one, or its current speed.
    func target(for fan: FanSample) -> Double {
        FanWritePlan.clamp(targets[fan.index] ?? fan.rpm, minimum: fan.minimum, maximum: fan.maximum)
    }

    /// Holds each fan at its chosen speed.
    func apply(_ fans: [FanSample]) async {
        guard status == .ready, !fans.isEmpty else { return }
        commandRevision += 1
        let revision = commandRevision
        isWorking = true
        defer { if revision == commandRevision { isWorking = false } }
        do {
            for fan in fans {
                guard revision == commandRevision else { return }
                let rpm = target(for: fan)
                targets[fan.index] = rpm
                try await controller.setSpeed(fan: fan.index, rpm: rpm)
                guard revision == commandRevision else { return }
                heldSpeeds[fan.index] = HeldSpeed(rpm: rpm, maximum: fan.maximum)
                lastHeldSend = .now
                // Custom from the first fan set, so the heat check covers it even if a later
                // fan fails and handing it back fails too.
                setMode(.custom)
            }
            message = nil
        } catch {
            message = error.localizedDescription
            await setAutomatic()
        }
    }

    /// Sets every fan to its maximum speed.
    func applyMaximum(_ fans: [FanSample]) async {
        for fan in fans { targets[fan.index] = fan.maximum }
        await apply(fans)
    }

    /// Hands every fan back to macOS.
    func setAutomatic() async {
        await release(keepingBoost: false)
    }

    /// Hands every fan back to macOS. After heat, Auto Boost can stay armed rather than end.
    /// Returns false while fans may still be held (the helper is there but didn't hand them back).
    @discardableResult
    private func release(keepingBoost: Bool) async -> Bool {
        commandRevision += 1
        activeBoostRules = []
        activeBoostPercent = nil
        appliedBoostTargets = [:]
        heldSpeeds = [:]
        lastHeldSend = nil
        // Read afresh: if the helper is waiting for approval again (say, after an update), there's
        // nothing to hand back, and a failed attempt would bury the message saying so.
        refreshStatus()
        guard needsMonitoring || status == .ready else { return true }
        isWorking = true
        defer { isWorking = false }
        do {
            try await controller.setAllAutomatic()
        } catch {
            message = "Fans couldn't be handed back to macOS: \(error.localizedDescription)"
            // With the helper still installed, fans may still be on a fixed speed: stay on Custom
            // so the heat check keeps running and trying again.
            refreshStatus()
            if status == .ready { return false }
        }
        if !(keepingBoost && mode == .autoBoost && status == .ready) { setMode(.automatic) }
        return true
    }

    /// Called with every System Monitor reading. A hot Mac gets its fans back. On a temperature
    /// reading alone, fans already held at full speed stay there: handing them back could only
    /// slow them. Thermal pressure from macOS always hands them back.
    func checkSafety(temperatures: TemperatureSample, thermalState: ProcessInfo.ThermalState) async {
        guard needsMonitoring, !isReleasingForHeat else { return }
        let underPressure = thermalState == .serious || thermalState == .critical
        guard underPressure || Self.heatReading(temperatures) >= FanHelperConstants.releaseTemperature else { return }
        guard underPressure || !isHoldingFullSpeed else { return }
        // Auto Boost already handed the fans back for heat, and sets nothing until the Mac cools.
        guard !(mode == .autoBoost && isBoostCoolingDown) else { return }
        // A slow helper must not receive another release request on every live reading.
        isReleasingForHeat = true
        defer { isReleasingForHeat = false }
        let boosting = mode == .autoBoost
        let handedBack = await release(keepingBoost: boosting)
        if boosting, handedBack, mode == .autoBoost {
            isBoostCoolingDown = true
            message = Self.heatPauseMessage
        } else if !needsMonitoring {
            message = "Fans went back to automatic because the Mac got hot."
        }
    }

    /// The helper stopped while connected (it crashed, or launchd restarted it) and handed every
    /// fan back to macOS as it started again. Make sure of it, and show the switch to Automatic.
    func helperRestarted() async {
        refreshStatus()
        guard needsMonitoring else { return }
        await setAutomatic()
        if !needsMonitoring { message = "The fan helper restarted, so fans went back to automatic." }
    }

    /// The SMC can hand the fans back to macOS while the Mac sleeps. Send the held speeds again
    /// with the next reading, after its heat check.
    func systemDidWake() {
        lastHeldSend = nil
    }

    /// Something else can hand the fans back without CachePop knowing: waking from sleep, or
    /// another copy of CachePop leaving the helper, which releases every fan. Now and then, send
    /// the held speeds again.
    private func reassertHeldSpeedsIfDue() async {
        let now = ContinuousClock.now
        guard mode != .automatic, status == .ready, !isWorking, !isReasserting, !heldSpeeds.isEmpty,
              lastHeldSend.map({ $0.duration(to: now) >= Self.reassertInterval }) ?? true else { return }
        let revision = commandRevision
        isReasserting = true
        defer { isReasserting = false }
        lastHeldSend = now
        do {
            for (fan, held) in heldSpeeds.sorted(by: { $0.key < $1.key }) {
                guard revision == commandRevision else { return }
                try await controller.setSpeed(fan: fan, rpm: held.rpm)
            }
        } catch {
            guard revision == commandRevision else { return }
            message = error.localizedDescription
            await setAutomatic()
        }
    }

    /// Every fan is held at its maximum.
    private var isHoldingFullSpeed: Bool {
        guard !heldSpeeds.isEmpty, latestFans.allSatisfy({ heldSpeeds[$0.index] != nil }) else { return false }
        return heldSpeeds.values.allSatisfy { $0.maximum > 0 && $0.rpm >= $0.maximum - 1 }
    }

    /// What the heat checks go by: the hottest CPU sensor, else the CPU average. On a chip newer
    /// than CachePop knows, neither is there, so the hottest sensor of any kind stands in: held
    /// fans must never go without a reading that can release them.
    static func heatReading(_ temperatures: TemperatureSample) -> Double {
        temperatures.chipMax ?? temperatures.chip ?? temperatures.sensors.map(\.celsius).max() ?? 0
    }

    private func setMode(_ newMode: Mode) {
        guard mode != newMode else { return }
        mode = newMode
        if newMode != .autoBoost {
            boostFloor = [:]
            isBoostCoolingDown = false
        }
        onModeChanged(newMode)
    }
}
