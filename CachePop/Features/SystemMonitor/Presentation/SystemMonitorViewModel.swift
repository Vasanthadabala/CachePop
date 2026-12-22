import AppKit
import Foundation
import Observation

/// Native popup clients explicitly describe visibility; AppKit's window occlusion flags
/// do not reliably include popovers in a menu-bar-only app.
nonisolated struct MonitorDemand {
    let sampling: Bool
    let details: Bool
    let processes: Bool
    let processView: Bool
    let preloadsProcesses: Bool
    let network: Bool
    /// Temperatures are used each second: in a popup or System Monitor, by the temperature item,
    /// a recording or the fan heat check. Menu bar items that show none, and the main window on
    /// other pages, read them only now and then.
    let temperatures: Bool

    /// `presentable` is false while the displays sleep or another user's session is in front:
    /// nothing on screen needs readings then, only the fan heat check and a recording.
    init(clients allClients: Set<String>, visibleWindow anyWindow: Bool, visibleMainWindow mainWindow: Bool,
         presentable: Bool = true) {
        let clients = presentable ? allClients : allClients.intersection(["fans", "recording"])
        let visibleWindow = anyWindow && presentable
        let visibleMainWindow = mainWindow && presentable
        let processPopup = !clients.isDisjoint(with: ["cpuMenu", "memoryMenu"])
        let popup = !clients.isDisjoint(with: ["cpuMenu", "memoryMenu", "driveMenu", "gpuMenu", "batteryMenu", "sensorsMenu", "networkMenu", "menu", "temperatureMenu", "fanMenu"])
        let section = clients.contains("section") && visibleMainWindow
        processView = processPopup || section
        preloadsProcesses = clients.contains(SystemMonitorViewModel.processMenuBarClient)
        processes = processView || preloadsProcesses
        details = clients.contains("recording") || section
            || (clients.contains("monitorDetails") && visibleMainWindow)
            || !clients.isDisjoint(with: ["driveMenu", "gpuMenu", "batteryMenu", "sensorsMenu", "sensorsMenuBar", "driveMenuBar", "gpuMenuBar", "batteryMenuBar", "sensorMenuBar"])
        network = details || !clients.isDisjoint(with: ["networkMenu", "networkMenuBar"])
        sampling = popup || preloadsProcesses || network || !clients.isDisjoint(with: ["fans", "recording", "menuBar", "driveMenuBar", "gpuMenuBar", "batteryMenuBar", "sensorMenuBar", "sensorsMenuBar"])
            || (visibleWindow && !clients.isEmpty)
        // Elsewhere in the window, only the sidebar's tooltip shows one, the chip's in whole
        // degrees, and a reading a few seconds old does for it. Reading every sensor each second
        // for it took dozens of HID and SMC calls a second while the window was open on any page.
        temperatures = popup || (clients.contains("monitorDetails") && visibleMainWindow)
            || !clients.isDisjoint(with: ["fans", "recording", "sensorMenuBar"])
    }
}


enum ProcessSort {
    case cpu, memory
}


/// Live readings for System Monitor, the sidebar, the menu bar panel and the menu bar icon's
/// readout. Live readings refresh once a second, including when only the menu bar is visible.
@Observable
@MainActor
final class SystemMonitorViewModel {
    /// Two minutes of live readings.
    static let historyLength = 120
    static let interval: Duration = .seconds(1)
    /// Live sensor readings in the menu bar don't wait for a visible window.
    static let menuBarClient = "menuBar"
    /// CPU and memory menu items also keep their top-process rows ready before a click.
    nonisolated static let processMenuBarClient = "processMenuBar"

    private(set) var snapshot: SystemSnapshot?
    private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    private(set) var cpuHistory: [Double] = []
    private(set) var memoryHistory: [Double] = []
    private(set) var temperatureHistory: [Double] = []
    private(set) var diskReadHistory: [Double] = []
    private(set) var diskWriteHistory: [Double] = []
    private(set) var networkInHistory: [Double] = []
    private(set) var networkOutHistory: [Double] = []
    private(set) var networkUsage: NetworkUsageHistory
    private(set) var gpuHistories: [String: [Double]] = [:]
    private(set) var rendererHistories: [String: [Double]] = [:]
    private(set) var tilerHistories: [String: [Double]] = [:]
    private(set) var memoryPressureHistory: [Double] = []
    private(set) var swapHistory: [Double] = []
    private(set) var batteryHistory: [Double] = []
    private(set) var chargeHistory: RollingBatteryHistory
    private(set) var powerHistory: [Double] = []
    private(set) var displayFrameHistory: [Double] = []
    private(set) var neuralPowerHistory: [Double] = []
    private(set) var driveReadHistories: [String: [Double]] = [:]
    private(set) var driveWriteHistories: [String: [Double]] = [:]
    var activePage: MonitorPage = .cpu
    @ObservationIgnored let coreTopology: [Int: CPUCoreKind]
    private(set) var processes: [ProcessUsage] = []
    private(set) var processStatus: ProcessReadStatus = .idle
    @ObservationIgnored private var cachedMenuProcesses: [ProcessUsage] = []
    @ObservationIgnored private var menuProcessDate: ContinuousClock.Instant?
    private(set) var sensorMaximums: [String: Double] = [:]
    /// Whether the last reading found any fans. It changes only when that does, so a view that
    /// needs no more (Settings' fan speed row) isn't redrawn by every reading.
    private(set) var reportsFans = false
    private(set) var peakCPU: Double = 0
    private(set) var peakMemory: Double = 0
    private(set) var isRecording = false
    /// One reading a second, so a recording keeps its last 30 minutes.
    nonisolated static let logLimit = 1_800
    private(set) var recordingLog = MonitorLog(limit: SystemMonitorViewModel.logLimit)
    /// The recording, oldest first.
    var logRecords: [MonitorLogRecord] { recordingLog.records }
    var processSort: ProcessSort = .cpu
    var processToQuit: ProcessUsage?
    /// Set to scroll System Monitor to the process list (used by the screenshot tour).
    var scrollToProcesses = false

    let cores: (performance: Int, efficiency: Int)
    let chipName: String

    private let sampler: any SystemSampling
    /// How many of each client are showing readings. Counted, not a set: a view coming back
    /// (switching sections quickly) can appear before the copy it replaces has disappeared.
    @ObservationIgnored private var clients: [String: Int] = [:]
    @ObservationIgnored private var windowObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private let workspaceNotifications: NotificationCenter
    @ObservationIgnored private var screensAsleep = false
    @ObservationIgnored private var sessionInactive = false
    /// Whether anyone can see readings: the displays are awake and this user's session is in front.
    var isPresentable: Bool { !screensAsleep && !sessionInactive }
    private let processApplications: any ProcessApplicationControlling
    @ObservationIgnored private let batteryHistoryStore: (any BatteryChargeHistoryStoring)?
    @ObservationIgnored private let batteryHistoryReader: (any BatteryChargeHistoryReading)?
    @ObservationIgnored private let networkUsageStore: (any NetworkUsageStoring)?
    @ObservationIgnored private var lastNetworkUsageSave: Date?
    @ObservationIgnored private var networkUsageNeedsSave = false
    /// Traffic readings stopped because the displays slept or another user's session came to the
    /// front, not because nobody asked for them. The next one counts everything since the last.
    @ObservationIgnored private var trafficPausedHere = false
    @ObservationIgnored private var lastBatteryHistorySave: Date?
    @ObservationIgnored private var batteryHistoryNeedsSave = false
    @ObservationIgnored private var batteryHistoryTask: Task<Void, Never>?
    @ObservationIgnored private var lastBatteryHistoryRefresh: Date?
    @ObservationIgnored private var lastBatteryReading: Date?
    /// Whether charge readings may be missing: before this launch, or while none were taken.
    @ObservationIgnored private var batteryHistoryHasGap = true
    /// When the charts last got a reading of each kind, to tell a pause from the next reading.
    @ObservationIgnored private var lastReading: Date?
    @ObservationIgnored private var lastNetworkRate: Date?
    @ObservationIgnored private var lastLiveTemperatures: Date?
    @ObservationIgnored private var lastDetailedReading: Date?
    @ObservationIgnored private var lastPerformanceReading: Date?
    /// Readings more than this many seconds apart are not drawn as one continuous chart.
    static let chartGap: TimeInterval = 10
    @ObservationIgnored private let historyCalendar: Calendar
    @ObservationIgnored private let historyNow: () -> Date

    /// Called with every reading, for the fan heat check.
    var onSnapshot: (SystemSnapshot, ProcessInfo.ThermalState) -> Void = { _, _ in }

    init(sampler: any SystemSampling, processor: ProcessorIdentity, processApplications: any ProcessApplicationControlling,
         batteryHistoryStore: (any BatteryChargeHistoryStoring)? = nil,
         batteryHistoryReader: (any BatteryChargeHistoryReading)? = nil,
         networkUsageStore: (any NetworkUsageStoring)? = nil,
         calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date = { Date() },
         workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.processApplications = processApplications
        self.workspaceNotifications = workspaceNotifications
        self.sampler = sampler
        self.batteryHistoryStore = batteryHistoryStore
        self.batteryHistoryReader = batteryHistoryReader
        self.networkUsageStore = networkUsageStore
        networkUsage = networkUsageStore?.load() ?? NetworkUsageHistory()
        historyCalendar = calendar
        historyNow = now
        chargeHistory = RollingBatteryHistory(now: now(), calendar: calendar, readings: batteryHistoryStore?.load() ?? [])
        chipName = processor.name
        cores = (processor.performanceCores, processor.efficiencyCores)
        coreTopology = processor.topology
    }
    isolated deinit {
        task?.cancel()
        firstReading?.cancel()
        batteryHistoryTask?.cancel()
        if networkUsageNeedsSave { networkUsageStore?.save(networkUsage) }
        if batteryHistoryNeedsSave { batteryHistoryStore?.save(chargeHistory.readings) }
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        for observer in workspaceObservers { workspaceNotifications.removeObserver(observer) }
    }
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var firstReading: Task<Void, Never>?
    /// Counts the reading loops started, so one that's ending knows whether another replaced it.
    @ObservationIgnored private var loopRevision = 0
    @ObservationIgnored private var isSamplingDetails = false
    @ObservationIgnored private var isSamplingProcesses = false

    /// Starts sampling for `client` ("window", "section", "menu", `menuBarClient`, or "fans" while
    /// fans are on a fixed speed). CPU/memory items preload processes, less often, while enabled.
    func begin(_ client: String) {
        clients[client, default: 0] += 1
        watchWindows()
        updateSampling()
        takeFirstReadingIfNeeded()
    }

    /// A window that can't be seen (covered, or behind a locked screen) starts no readings, so a
    /// page opened there would show "Reading sensors…", or an old reading, until it's seen. Take
    /// one reading for it instead, of what the page reads when it can be seen.
    private func takeFirstReadingIfNeeded() {
        guard firstReading == nil, !readingDemand.sampling else { return }
        firstReading = Task { [weak self, sampler] in
            // Asked for once the views appearing together (window, page, list) have all begun.
            guard let request = self?.singleReadingRequest() else { return }
            let reading = await sampler.sample(request: request)
            guard let self, !Task.isCancelled else { return }
            self.firstReading = nil
            // A reading loop that started meanwhile has newer readings.
            if !self.readingDemand.sampling { self.apply(reading) }
        }
    }

    private func singleReadingRequest() -> MonitorReadRequest {
        let shown = MonitorDemand(clients: Set(clients.keys), visibleWindow: true, visibleMainWindow: true)
        return MonitorReadRequest(processes: false, details: shown.details, network: shown.network)
    }

    func end(_ client: String) {
        guard let count = clients[client] else { return }
        clients[client] = count > 1 ? count - 1 : nil
        updateSampling()
        flushHistoriesNoLongerRead()
    }

    /// Keep the same live cadence for visible readings and menu-bar-only mode. Stop when no
    /// visible client, menu bar item, recording or fan heat check needs readings.
    private func updateSampling() {
        releaseUnusedProcessDetails()
        let demand = readingDemand
        let details = demand.details
        guard demand.sampling else {
            task?.cancel()
            return
        }
        // The loop reads everything the single first reading would. Left running, that reading
        // took the process list the loop had just asked for, and threw it away.
        firstReading?.cancel()
        firstReading = nil
        if let task, !task.isCancelled, isSamplingDetails == details, isSamplingProcesses == demand.processes { return }

        // Take a reading immediately when starting or changing the requested detail level.
        let previous = task
        previous?.cancel()
        isSamplingDetails = details
        isSamplingProcesses = demand.processes
        loopRevision += 1
        let revision = loopRevision
        task = Task(priority: .userInitiated) { [weak self, sampler] in
            // Never two loops reading at once.
            await previous?.value
            let clock = ContinuousClock()
            var deadline = clock.now
            while !Task.isCancelled {
                guard self != nil else { break }
                await self?.tick(includeDetails: details)
                // Count sampling time toward the interval instead of adding it to every wait.
                // Skip missed deadlines rather than issuing a burst of catch-up readings.
                deadline += Self.interval
                if deadline <= clock.now { deadline = clock.now.advanced(by: Self.interval) }
                do { try await clock.sleep(until: deadline, tolerance: .milliseconds(20)) }
                catch { break }
            }
            // A loop that replaced this one goes on using the sampler's commands and baselines.
            // Cancelling them would empty the process lists every time a popup or page opens.
            if let self, self.loopRevision != revision { return }
            await sampler.cancelPendingReadings()
        }
    }

    /// Keep the full process/app list only while a process view is visible. Enabled CPU/memory
    /// menu items continue refreshing the small top-process cache in the background.
    func releaseUnusedProcessDetails(discardMenuCache: Bool = false) {
        if discardMenuCache { cachedMenuProcesses = []; menuProcessDate = nil }
        let demand = readingDemand
        guard !demand.processView else { return }
        if !processes.isEmpty { processes = [] }
        if !demand.preloadsProcesses { processStatus = .idle }
        processApplications.releaseDetails()
        if var snapshot, snapshot.processes != nil {
            snapshot.processes = nil
            self.snapshot = snapshot
        }
    }

    private var readingDemand: MonitorDemand {
        let visibility = windowVisibility()
        return MonitorDemand(clients: Set(clients.keys), visibleWindow: visibility.window,
                             visibleMainWindow: visibility.main, presentable: isPresentable)
    }

    /// Enabled CPU/memory items keep these rows fresh even before the first opening.
    /// The full process list and app/icon objects are still released while inactive.
    func menuProcesses(at now: ContinuousClock.Instant = .now) -> [ProcessUsage] {
        if !processes.isEmpty { return processes }
        guard let menuProcessDate, menuProcessDate.duration(to: now) <= .seconds(10) else { return [] }
        return cachedMenuProcesses
    }

    /// Whether any CachePop window (the main window or the menu bar panel) is on screen and not
    /// fully covered. The menu bar icon's own window is always there, so it doesn't count.
    /// Whether any CachePop window, and the main window, can be seen. Replaced in tests.
    @ObservationIgnored var windowVisibility: @MainActor () -> (window: Bool, main: Bool) = {
        (SystemMonitorViewModel.hasVisibleWindow, SystemMonitorViewModel.hasVisibleMainWindow)
    }

    private static var hasVisibleWindow: Bool {
        (NSApp?.windows ?? []).contains { window in
            window.isVisible && window.occlusionState.contains(.visible) && !window.className.contains("StatusBar")
        }
    }

    private static var hasVisibleMainWindow: Bool {
        (NSApp?.windows ?? []).contains { $0.canBecomeMain && $0.isVisible && $0.occlusionState.contains(.visible) }
    }

    /// Re-checks whenever a window is shown, closed, covered or uncovered, or the app is hidden.
    private func watchWindows() {
        guard windowObservers.isEmpty else { return }
        let names = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                     NSApplication.didChangeOcclusionStateNotification]
        windowObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateSampling() }
            }
        }
        windowObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                     object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushNetworkUsage(); self?.flushBatteryHistory() }
        })
        let presentation = [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                            NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification]
        workspaceObservers = presentation.map { name in
            workspaceNotifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.presentationChanged(name) }
            }
        }
    }

    /// Menu bar readings can't be seen while the displays sleep or another user's session is in
    /// front, so only the fan heat check and a recording keep reading then.
    private func presentationChanged(_ name: Notification.Name) {
        let countedTraffic = readingDemand.network
        switch name {
        case NSWorkspace.screensDidSleepNotification: screensAsleep = true
        case NSWorkspace.screensDidWakeNotification: screensAsleep = false
        case NSWorkspace.sessionDidResignActiveNotification: sessionInactive = true
        case NSWorkspace.sessionDidBecomeActiveNotification: sessionInactive = false
        default: return
        }
        // Paused by CachePop itself: what the Mac sends and receives meanwhile still counts.
        if countedTraffic, !readingDemand.network { trafficPausedHere = true }
        updateSampling()
        flushHistoriesNoLongerRead()
    }

    private func tick(includeDetails: Bool) async {
        let snapshot = await sampler.sample(request: readRequest(
            includeDetails: includeDetails, visibleMainWindow: windowVisibility().main))
        guard !Task.isCancelled else { return }
        apply(snapshot)
    }

    /// What the next reading should include, and how often to start the commands it needs.
    func readRequest(includeDetails: Bool, visibleMainWindow: Bool) -> MonitorReadRequest {
        let demand = readingDemand
        // Nobody sees a menu's or page's list while the displays sleep.
        let shown = isPresentable
        let visible = shown && visibleMainWindow && clients["monitorDetails"] != nil
        let showsEnergy = shown && (clients["batteryMenu"] != nil || (visible && activePage == .battery))
        let showsGPUProcesses = shown && (clients["gpuMenu"] != nil || (visible && activePage == .gpu))
        return MonitorReadRequest(
            processes: demand.processes, details: includeDetails,
            gpuProcesses: showsGPUProcesses || (shown && clients["gpuMenuBar"] != nil),
            // Only the Drive page lists these, and reading them means asking about every process.
            driveProcesses: visible && activePage == .drive,
            energyProcesses: showsEnergy || (shown && clients["batteryMenuBar"] != nil),
            network: demand.network,
            // Auto Boost's GPU rules, while the fans are held.
            gpuTemperatures: clients["fans"] != nil,
            // Frequencies, power and display activity: the CPU and GPU popups and System Monitor.
            performance: shown && (clients["cpuMenu"] != nil || clients["gpuMenu"] != nil || visible),
            temperatures: demand.temperatures,
            // Drive health: the Drive popup, kept ready by its item, and System Monitor.
            environment: shown && (clients["driveMenu"] != nil || clients["driveMenuBar"] != nil || visible),
            // Volumes: only System Monitor lists them.
            volumes: visible,
            processInterval: demand.processView ? MonitorReadRequest.visibleProcessInterval : MonitorReadRequest.backgroundProcessInterval,
            energyInterval: showsEnergy ? MonitorReadRequest.visibleEnergyInterval : MonitorReadRequest.backgroundEnergyInterval,
            gpuProcessInterval: showsGPUProcesses ? MonitorReadRequest.visibleProcessInterval : MonitorReadRequest.backgroundInterval
        )
    }

    func apply(_ snapshot: SystemSnapshot) {
        self.snapshot = snapshot
        let now = historyNow()
        restartChartsAfterGap(for: snapshot, at: now)
        // While paused, a fan heat check has no traffic to report, which isn't a gap in it.
        if !trafficPausedHere || snapshot.networkReading != nil {
            var usage = networkUsage
            let gap = trafficPausedHere ? NetworkUsageHistory.longestPause : NetworkUsageHistory.longestGap
            if usage.record(snapshot.networkReading, at: now, calendar: historyCalendar, maximumGap: gap) { networkUsageNeedsSave = true }
            networkUsage = usage
            trafficPausedHere = false
        }
        if networkUsageNeedsSave, Self.isSaveDue(after: lastNetworkUsageSave, at: now) { flushNetworkUsage() }
        if snapshot.cpu.total > peakCPU { peakCPU = snapshot.cpu.total }
        if snapshot.memory.usedFraction > peakMemory { peakMemory = snapshot.memory.usedFraction }
        for sensor in snapshot.temperatures.sensors {
            if sensor.celsius > (sensorMaximums[sensor.id] ?? -.infinity) {
                sensorMaximums[sensor.id] = sensor.celsius
            }
        }
        if isRecording { recordingLog.append(MonitorLogRecord(snapshot: snapshot)) }
        if reportsFans == snapshot.fans.isEmpty { reportsFans = !snapshot.fans.isEmpty }
        // Only on a change, so views showing heat aren't invalidated on every reading.
        let thermal = ProcessInfo.processInfo.thermalState
        if thermalState != thermal { thermalState = thermal }
        append(snapshot.cpu.total, to: &cpuHistory)
        append(snapshot.memory.usedFraction, to: &memoryHistory)
        append(snapshot.memory.pressureFraction ?? (snapshot.memory.pressure == .normal ? 0 : snapshot.memory.pressure == .warning ? 0.5 : 1), to: &memoryPressureHistory)
        append(Double(snapshot.memory.swapUsed), to: &swapHistory)
        if let battery = snapshot.battery { append(Double(battery.percent) / 100, to: &batteryHistory) }
        var history = chargeHistory
        if history.record(percent: snapshot.battery?.percent, at: historyNow(), calendar: historyCalendar) {
            // The chart's window moves every minute; only the readings themselves are saved.
            if history.readings != chargeHistory.readings { batteryHistoryNeedsSave = true }
            chargeHistory = history
        }
        if batteryHistoryNeedsSave, Self.isSaveDue(after: lastBatteryHistorySave, at: now) { flushBatteryHistory() }
        if snapshot.battery != nil { refreshBatteryHistoryIfNeeded() }
        if let power = snapshot.electricalSensors.first(where: { $0.id == "PSTR" }) { append(power.value, to: &powerHistory) }
        if let frames = snapshot.performance.displayFramesPerSecond { append(frames, to: &displayFrameHistory) }
        if let watts = snapshot.performance.neuralWatts { append(watts, to: &neuralPowerHistory) }
        // A reused reading would draw flat steps into the chart.
        if snapshot.hasLiveTemperatures, let chip = snapshot.temperatures.chip { append(chip, to: &temperatureHistory) }
        if snapshot.hasNetworkReadings {
            append(snapshot.network.inPerSecond, to: &networkInHistory)
            append(snapshot.network.outPerSecond, to: &networkOutHistory)
        }
        if snapshot.hasDetailedReadings {
            var histories = gpuHistories.filter { id, _ in snapshot.gpus.contains { $0.id == id } }
            for gpu in snapshot.gpus {
                if let value = gpu.utilization {
                    var history = histories[gpu.id] ?? []
                    append(value, to: &history)
                    histories[gpu.id] = history
                }
            }
            gpuHistories = histories
            func additionalHistories(_ previous: [String: [Double]], _ value: (GPUSample) -> Double?) -> [String: [Double]] {
                var result = previous.filter { id, _ in snapshot.gpus.contains { $0.id == id } }
                for gpu in snapshot.gpus {
                    if let reading = value(gpu) { var values = result[gpu.id] ?? []; append(reading, to: &values); result[gpu.id] = values }
                }
                return result
            }
            rendererHistories = additionalHistories(rendererHistories) { $0.renderer }
            tilerHistories = additionalHistories(tilerHistories) { $0.tiler }
            append(snapshot.disk.inPerSecond, to: &diskReadHistory)
            append(snapshot.disk.outPerSecond, to: &diskWriteHistory)
            let drives = Set(snapshot.driveActivity.map(\.id))
            driveReadHistories = driveReadHistories.filter { drives.contains($0.key) }
            driveWriteHistories = driveWriteHistories.filter { drives.contains($0.key) }
            for drive in snapshot.driveActivity {
                var reads = driveReadHistories[drive.id] ?? [], writes = driveWriteHistories[drive.id] ?? []
                append(drive.throughput.inPerSecond, to: &reads); append(drive.throughput.outPerSecond, to: &writes)
                driveReadHistories[drive.id] = reads; driveWriteHistories[drive.id] = writes
            }
        }
        if let processes = snapshot.processes {
            self.processes = processes
            processStatus = .ready
            let cpu = processes.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(5)
            let memory = processes.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(5)
            var seen = Set<Int32>()
            cachedMenuProcesses = (Array(cpu) + Array(memory)).filter { seen.insert($0.pid).inserted }
            menuProcessDate = .now
            // Forget processes that ended, and look again for ones that had no app yet.
            let pids = Set(processes.map(\.pid))
            processApplications.retainDetails(for: pids)
        } else if snapshot.processStatus != .idle {
            processStatus = snapshot.processStatus
        }
        if readingDemand.preloadsProcesses { releaseUnusedProcessDetails() }
        onSnapshot(snapshot, thermalState)
    }

    /// Save the pending byte totals when sampling stops or the app exits.
    func flushNetworkUsage() {
        guard networkUsageNeedsSave else { return }
        networkUsageStore?.save(networkUsage)
        networkUsageNeedsSave = false
        lastNetworkUsageSave = historyNow()
    }

    /// Totals and charge readings that are no longer being read are saved now, not 5 minutes later.
    private func flushHistoriesNoLongerRead() {
        let demand = readingDemand
        if !demand.network { flushNetworkUsage() }
        if !demand.details { flushBatteryHistory() }
    }

    /// Save new charge readings when detailed readings stop or the app exits.
    func flushBatteryHistory() {
        guard batteryHistoryNeedsSave else { return }
        batteryHistoryStore?.save(chargeHistory.readings)
        batteryHistoryNeedsSave = false
        lastBatteryHistorySave = historyNow()
    }

    /// Each save rewrites CachePop's whole preferences file, so totals and charge readings are
    /// saved at most this often while readings go on, and again when they stop or CachePop quits.
    static let saveInterval: TimeInterval = 300

    private static func isSaveDue(after last: Date?, at now: Date) -> Bool {
        last.map { now.timeIntervalSince($0) >= saveInterval || now < $0 } ?? true
    }

    /// Imports macOS's readings after launch, and after a gap in our own (such as sleep), at most
    /// once an hour. While CachePop records every minute the log has nothing to add, and reading
    /// it takes seconds of CPU time. Never slows the live sampler.
    private func refreshBatteryHistoryIfNeeded() {
        let now = historyNow()
        // The same gap that splits the chart.
        if let last = lastBatteryReading, abs(now.timeIntervalSince(last)) > 90 { batteryHistoryHasGap = true }
        lastBatteryReading = now
        guard let batteryHistoryReader, batteryHistoryHasGap, batteryHistoryTask == nil,
              lastBatteryHistoryRefresh.map({ now.timeIntervalSince($0) >= 3_600 }) ?? true else { return }
        lastBatteryHistoryRefresh = now
        batteryHistoryHasGap = false
        let interval = DateInterval(start: now.addingTimeInterval(-86_400), end: now)
        batteryHistoryTask = Task { [weak self] in
            let readings = await batteryHistoryReader.readings(in: interval)
            guard !Task.isCancelled, let self else { return }
            var restored = self.chargeHistory
            if restored.merge(readings, at: self.historyNow(), calendar: self.historyCalendar) {
                self.chargeHistory = restored
                self.batteryHistoryNeedsSave = true
                self.flushBatteryHistory()
            }
            self.batteryHistoryTask = nil
        }
    }

    func resetMaximums() {
        sensorMaximums = Dictionary((snapshot?.temperatures.sensors ?? []).map { ($0.id, $0.celsius) }, uniquingKeysWith: max)
        peakCPU = snapshot?.cpu.total ?? 0
        peakMemory = snapshot?.memory.usedFraction ?? 0
    }

    func startRecording() {
        guard !isRecording else { return }
        recordingLog.removeAll()
        isRecording = true
        if let snapshot { recordingLog.append(MonitorLogRecord(snapshot: snapshot)) }
        begin("recording")
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        end("recording")
    }

    private func append(_ value: Double, to history: inout [Double]) {
        history.append(value)
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
    }

    /// The charts are drawn as the last two minutes, one reading a second. Readings that stopped
    /// for a while (nothing on screen, the Mac asleep, details not being collected) start their
    /// charts again, so old readings are never drawn as recent ones. The stored battery charge
    /// history and network totals keep their own time and are left alone.
    private func restartChartsAfterGap(for snapshot: SystemSnapshot, at now: Date) {
        func resumes(_ last: inout Date?) -> Bool {
            defer { last = now }
            return last.map { now.timeIntervalSince($0) > Self.chartGap } ?? false
        }
        if resumes(&lastReading) {
            cpuHistory = []; memoryHistory = []; memoryPressureHistory = []; swapHistory = []
        }
        if snapshot.hasLiveTemperatures, resumes(&lastLiveTemperatures) {
            temperatureHistory = []
        }
        if snapshot.hasNetworkReadings, resumes(&lastNetworkRate) {
            networkInHistory = []; networkOutHistory = []
        }
        if snapshot.hasDetailedReadings, resumes(&lastDetailedReading) {
            batteryHistory = []; powerHistory = []
            gpuHistories = [:]; rendererHistories = [:]; tilerHistories = [:]
            diskReadHistory = []; diskWriteHistory = []; driveReadHistories = [:]; driveWriteHistories = [:]
        }
        let performance = snapshot.performance
        if performance.displayFramesPerSecond != nil || performance.neuralWatts != nil, resumes(&lastPerformanceReading) {
            displayFrameHistory = []; neuralPowerHistory = []
        }
    }

    // MARK: Processes

    var topProcesses: [ProcessUsage] {
        let sorted = processSort == .cpu
            ? processes.sorted { $0.cpuPercent > $1.cpuPercent }
            : processes.sorted { $0.memoryBytes > $1.memoryBytes }
        return Array(sorted.prefix(8))
    }

    func canQuit(_ process: ProcessUsage) -> Bool { processApplications.canQuit(pid: process.pid) }

    /// Asks the app to quit normally; native prompts and self-protection belong to the adapter.
    func quit(_ process: ProcessUsage) {
        processApplications.quit(pid: process.pid)
        processToQuit = nil
    }

    // MARK: Text

    var sidebarSummary: String? {
        guard let snapshot else { return nil }
        var parts = ["CPU \(Int((snapshot.cpu.total * 100).rounded()))%"]
        if let chip = snapshot.temperatures.chip { parts.append(Self.temperature(chip)) }
        return parts.joined(separator: " · ")
    }

    var thermalTitle: String {
        switch thermalState {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Hot"
        case .critical: "Very hot"
        @unknown default: "Unknown"
        }
    }

    var isHot: Bool { thermalState == .serious || thermalState == .critical }

    /// nil until a sample is available; a genuine idle reading shows 0%.
    static func menuBarCPUUsage(_ snapshot: SystemSnapshot?) -> String? {
        snapshot.map { percentage($0.cpu.total) }
    }

    static func menuBarMemoryUsage(_ snapshot: SystemSnapshot?) -> String? {
        guard let memory = snapshot?.memory, memory.total > 0 else { return nil }
        return percentage(memory.usedFraction)
    }

    /// Storage occupied, rather than the disk's read/write throughput.
    static func menuBarSSDUsage(_ disk: DiskInfo) -> String? {
        guard disk.totalBytes > 0 else { return nil }
        return percentage(disk.usedFraction)
    }

    private static func percentage(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    /// The temperature menu bar item's text, e.g. "41°C". nil before the first reading, or
    /// without temperature sensors.
    static func menuBarTemperature(_ snapshot: SystemSnapshot?) -> String? {
        snapshot?.temperatures.chip.map(temperature)
    }

    /// The fan speed menu bar item's text: the fastest fan, e.g. "1840 rpm" (no thousands
    /// separator, to keep the item narrow). nil before the first reading, or without fans.
    static func menuBarFanSpeed(_ snapshot: SystemSnapshot?) -> String? {
        snapshot?.fans.map(\.rpm).max().map(menuBarFanSpeed(rpm:))
    }

    static func menuBarFanSpeed(rpm: Double) -> String {
        "\(Int(rpm.rounded()).formatted(.number.grouping(.never))) rpm"
    }

    static func temperature(_ celsius: Double) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .abbreviated, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        ByteSize.rate(bytesPerSecond)
    }
}
