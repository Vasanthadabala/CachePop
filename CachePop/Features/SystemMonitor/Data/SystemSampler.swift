import Foundation

actor SystemSampler: SystemSampling {
    /// Replaces the SMC as the source of fan readings (demo mode).
    private let fanSource: (@Sendable () -> [FanSample])?
    private var temperatureReader: TemperatureReader?
    private var smc: SMC?
    /// The SMC's memory sensors, looked for on the first reading.
    private var memoryKeys: [String]?
    private var cpuTemperatureSensors: [CPUTemperature.Sensor] = []
    private var availableSMCKeys: Set<String> = []
    private var gpuTemperatureKeys: [String] = []
    /// Kept once made, even while nothing needs it: making one takes over 250 ms of CPU time,
    /// and letting it go gives almost none of its few megabytes back.
    private var telemetry: PerformanceTelemetry?
    /// When IOReport was last sampled, read or only as a baseline.
    private var lastPerformanceSample: ContinuousClock.Instant?
    /// The last temperature reading, reused while nothing shows temperatures each second.
    private var cachedTemperatures: TemperatureSample?
    private var lastTemperatureRead: ContinuousClock.Instant?
    private var gpuProcessReader: GPUProcessReader?
    private var gpuProcesses: [GPUProcessUsage] = []
    private var lastGPUProcessRead: ContinuousClock.Instant?
    private var driveProcessReader: DriveProcessReader?
    private var energyTask: Task<Void, Never>?
    private var lastEnergyRefresh: ContinuousClock.Instant?
    private var energyProcesses: [EnergyProcessUsage] = []
    private var lastTicks: [CPUTicks] = []
    private var lastDisk: ByteCounters?
    private var lastDriveCounters: [String: ByteCounters] = [:]
    private var lastNetwork: NetworkReading?
    private var lastNetworkTime: Date?
    private var lastTime: Date?
    private var lastIOTime: Date?
    /// The rates last worked out, for a reading that follows too soon to work out its own.
    private var lastRates: (cpu: CPUSample, disk: Throughput, drives: [String: Throughput], network: Throughput?)?
    /// Entering a page or opening a popup restarts the reading loop, which reads at once. Over a
    /// few milliseconds a rate means nothing: at 5 ms, the CPU of a Mac at 19% read up to 81%.
    static let shortestInterval: TimeInterval = 0.25
    private let runner: any CommandRunning
    private let batteryHealthSource: @Sendable () async -> Double?
    private var processTask: Task<Void, Never>?
    private var batteryHealthTask: Task<Void, Never>?
    private var lastProcessRefresh: ContinuousClock.Instant?
    private var lastBatteryHealthRefresh: ContinuousClock.Instant?
    private var pendingProcesses: [ProcessUsage]?
    private var processStatus: ProcessReadStatus = .idle
    private var batteryHealth: Double?
    private var environment = MonitorEnvironment()
    /// Whether `environment` lists the volumes, rather than only drive health.
    private var environmentHasVolumes = false
    private var environmentTask: Task<Void, Never>?
    private var lastEnvironmentRefresh: ContinuousClock.Instant?
    /// Reads drive health, and the mounted volumes when asked.
    private let environmentSource: @Sendable (_ includesVolumes: Bool) async -> MonitorEnvironment

    init(fanSource: (@Sendable () -> [FanSample])? = nil,
         runner: any CommandRunning = ProcessCommandRunner(stopsWhenCancelled: true),
         batteryHealthSource: @escaping @Sendable () async -> Double? = { await BatteryHealthReader.maximumCapacity() },
         environmentSource: @escaping @Sendable (_ includesVolumes: Bool) async -> MonitorEnvironment = {
             MonitorEnvironmentReader.read(includesVolumes: $0)
         }) {
        self.fanSource = fanSource
        self.runner = runner
        self.batteryHealthSource = batteryHealthSource
        self.environmentSource = environmentSource
    }

    deinit {
        processTask?.cancel()
        batteryHealthTask?.cancel()
        environmentTask?.cancel()
        energyTask?.cancel()
    }

    func cancelPendingReadings() async {
        processTask?.cancel()
        processTask = nil
        pendingProcesses = nil
        energyTask?.cancel()
        energyTask = nil
        lastEnergyRefresh = nil
        energyProcesses = []
        gpuProcessReader = nil
        gpuProcesses = []
        lastGPUProcessRead = nil
        driveProcessReader = nil
        processStatus = .idle
        environmentTask?.cancel()
        lastProcessRefresh = nil
        if batteryHealthTask != nil {
            batteryHealthTask?.cancel()
            batteryHealthTask = nil
            lastBatteryHealthRefresh = nil
        }
    }

    func sample(includeProcesses: Bool, includeDetails: Bool = true) async -> SystemSnapshot {
        await sample(request: MonitorReadRequest(processes: includeProcesses, details: includeDetails))
    }

    func sample(request: MonitorReadRequest) async -> SystemSnapshot {
        let includeProcesses = request.processes
        let includeDetails = request.details
        guard !Task.isCancelled else { return SystemSnapshot() }
        // Warm the process list while the first CPU baseline is being measured.
        refreshProcessesIfNeeded(requested: includeProcesses, interval: request.processInterval)
        refreshEnergyProcessesIfNeeded(requested: request.energyProcesses, interval: request.energyInterval)
        if temperatureReader == nil { temperatureReader = TemperatureReader() }
        if smc == nil { smc = SMC() }

        // The first reading would show no CPU use at all, and one after a pause (nothing on screen)
        // the average over the whole pause: take a fresh baseline a moment before instead.
        if lastTime.map({ Date().timeIntervalSince($0) > 10 }) ?? true {
            lastTicks = CPUReader.ticks()
            if includeDetails {
                lastDisk = DiskIOReader.counters()
                // Each drive's own counters start afresh too: kept from before the pause, they
                // would turn everything a drive did during it into the next reading's rate.
                lastDriveCounters = Dictionary(DiskIOReader.devices().map { ($0.id, $0.counters) }, uniquingKeysWith: { first, _ in first })
                lastIOTime = Date()
            }
            if includeDetails || request.network {
                lastNetwork = NetworkReader.reading()
                lastNetworkTime = Date()
            }
            lastTime = Date()
            try? await Task.sleep(for: .seconds(1))
        }
        guard !Task.isCancelled else { return SystemSnapshot() }

        let now = Date()
        var snapshot = SystemSnapshot()
        snapshot.hasDetailedReadings = includeDetails

        // Too soon after the last reading: show its rates again, and leave the baselines alone.
        let repeated = lastTime.flatMap { (0..<Self.shortestInterval).contains(now.timeIntervalSince($0)) ? lastRates : nil }
        if let repeated {
            snapshot.cpu = repeated.cpu
        } else {
            let ticks = CPUReader.ticks()
            snapshot.cpu = CPUSample.between(lastTicks, ticks)
            lastTicks = ticks
        }
        snapshot.loadAverage = CPUReader.loadAverage()
        snapshot.memory = MemoryReader.read()
        if includeDetails || includeProcesses {
            if telemetry == nil { telemetry = PerformanceTelemetry() }
            let clock = ContinuousClock.now
            if request.performance {
                snapshot.performance = telemetry?.read(at: clock) ?? PerformanceSample()
                lastPerformanceSample = clock
            } else if Self.isDue(lastPerformanceSample, every: MonitorReadRequest.backgroundInterval, at: clock) {
                // Nothing shows these now. A recent sample lets a popup that opens show them at once.
                telemetry?.keepBaseline(at: clock)
                lastPerformanceSample = clock
            }
        }

        if includeDetails {
            let seconds = lastIOTime.map { now.timeIntervalSince($0) } ?? 0
            // Only if the last reading had them too: otherwise this one starts their baseline.
            let repeated = lastIOTime == lastTime ? repeated : nil
            let devices = DiskIOReader.devices()
            let disk = devices.reduce(into: ByteCounters()) { total, device in total.read &+= device.counters.read; total.written &+= device.counters.written }
            snapshot.diskTotals = disk
            snapshot.driveActivity = devices.map { device in
                DriveActivity(id: device.id, counters: device.counters,
                              throughput: repeated != nil ? repeated?.drives[device.id] ?? Throughput() : seconds > 0 && seconds <= 10 ? lastDriveCounters[device.id].map { Throughput.between($0, device.counters, seconds: seconds) } ?? Throughput() : Throughput())
            }
            if let repeated {
                snapshot.disk = repeated.disk
            } else {
                lastDriveCounters = Dictionary(devices.map { ($0.id, $0.counters) }, uniquingKeysWith: { first, _ in first })
                if seconds > 0, seconds <= 10 {
                    if let lastDisk { snapshot.disk = Throughput.between(lastDisk, disk, seconds: seconds) }
                }
                lastDisk = disk
                lastIOTime = now
            }
            refreshBatteryHealthIfNeeded()
            snapshot.battery = BatteryReader.read(maximumCapacity: batteryHealth)
            snapshot.gpus = GPUReader.read()
            if request.environment { refreshEnvironmentIfNeeded(volumes: request.volumes) }
            snapshot.environment = environment
        }
        if includeDetails || request.network {
            let reading = NetworkReader.reading()
            snapshot.networkReading = reading
            let seconds = lastNetworkTime.map { now.timeIntervalSince($0) } ?? 0
            let repeated = lastNetworkTime == lastTime ? repeated : nil
            if repeated != nil {
                // Its totals are read either way; only the rate waits.
                if let rate = repeated?.network { snapshot.network = rate; snapshot.hasNetworkReadings = true }
            } else if let reading, let lastNetwork, seconds > 0, seconds <= 10 {
                let delta = reading.bytes(since: lastNetwork)
                snapshot.network = Throughput(inPerSecond: Double(delta.read) / seconds,
                                              outPerSecond: Double(delta.written) / seconds)
                snapshot.hasNetworkReadings = true
            }
            if repeated == nil {
                lastNetwork = reading
                lastNetworkTime = now
            }
        }
        if repeated == nil {
            lastRates = (snapshot.cpu, snapshot.disk,
                         Dictionary(snapshot.driveActivity.map { ($0.id, $0.throughput) }, uniquingKeysWith: { first, _ in first }),
                         snapshot.hasNetworkReadings ? snapshot.network : nil)
        }
        if request.gpuProcesses {
            if gpuProcessReader == nil { gpuProcessReader = GPUProcessReader() }
            // Every GPU client's properties are copied for this, so the GPU item's background
            // list is refreshed less often; its popup and page ask for it each second.
            let clock = ContinuousClock.now
            if Self.isDue(lastGPUProcessRead, every: request.gpuProcessInterval, at: clock) {
                gpuProcesses = gpuProcessReader?.read(at: clock) ?? []
                lastGPUProcessRead = clock
            }
            snapshot.gpuProcesses = gpuProcesses
        } else {
            gpuProcessReader = nil
            gpuProcesses = []
            lastGPUProcessRead = nil
        }
        if request.driveProcesses {
            if driveProcessReader == nil { driveProcessReader = DriveProcessReader() }
            snapshot.driveProcesses = driveProcessReader?.read() ?? []
        } else { driveProcessReader = nil }
        snapshot.energyProcesses = energyProcesses
        if repeated == nil { lastTime = now }

        if memoryKeys == nil {
            let keys = smc?.allKeys() ?? []
            availableSMCKeys = Set(keys)
            gpuTemperatureKeys = ElectricalSensors.gpuKeys(chipName: CPUReader.name, available: availableSMCKeys)
            memoryKeys = MemoryTemperature.keys(in: keys)
            cpuTemperatureSensors = CPUTemperature.sensors(chipName: CPUReader.name, availableKeys: keys)
        }
        // Dozens of HID and SMC calls. While nothing shows temperatures each second (only CPU or
        // network items, say), read them every few seconds and reuse the last reading in between.
        let clock = ContinuousClock.now
        if request.temperatures || cachedTemperatures == nil
            || Self.isDue(lastTemperatureRead, every: MonitorReadRequest.backgroundInterval, at: clock) {
            cachedTemperatures = readTemperatures(includesGPU: includeDetails || request.gpuTemperatures)
            lastTemperatureRead = clock
        }
        snapshot.temperatures = cachedTemperatures ?? TemperatureSample()
        snapshot.hasLiveTemperatures = request.temperatures
        if includeDetails { snapshot.electricalSensors = ElectricalSensors.read(keys: availableSMCKeys) { smc?.number($0) } }
        if let batteryTemperature = snapshot.battery?.temperatureCelsius { snapshot.temperatures.battery = batteryTemperature }
        snapshot.fans = fanSource?() ?? smc?.fans() ?? []

        snapshot.processes = pendingProcesses
        pendingProcesses = nil
        snapshot.processStatus = processStatus
        return snapshot
    }

    /// The HID sensors, then the SMC's CPU, memory and (when asked) GPU sensors.
    private func readTemperatures(includesGPU: Bool) -> TemperatureSample {
        var temperatures = temperatureReader?.read() ?? TemperatureSample()
        temperatures.applyCPU(CPUTemperature.read(cpuTemperatureSensors) { smc?.number($0) })
        var memoryReadings: [Double] = []
        for (index, key) in (memoryKeys ?? []).enumerated() {
            if let value = smc?.number(key), value > 1, value < 130 {
                memoryReadings.append(value)
                temperatures.sensors.append(TemperatureSensor(id: "smc.\(key)", name: "Memory sensor \(index + 1)", group: .memory, celsius: value))
            }
        }
        temperatures.memory = MemoryTemperature.average(memoryReadings)
        if includesGPU {
            let gpu = gpuTemperatureKeys.enumerated().compactMap { index, key -> TemperatureSensor? in
                guard let value = smc?.number(key), value.isFinite, (10...120).contains(value) else { return nil }
                return TemperatureSensor(id: "smc.\(key)", name: "GPU sensor \(index + 1)", group: .gpu, celsius: value)
            }
            temperatures.sensors += gpu
            if !gpu.isEmpty { temperatures.gpu = gpu.map(\.celsius).reduce(0, +) / Double(gpu.count) }
        }
        return temperatures
    }

    private func refreshEnergyProcessesIfNeeded(requested: Bool, interval: Duration) {
        guard requested else {
            energyTask?.cancel(); energyTask = nil; energyProcesses = []; lastEnergyRefresh = nil; return
        }
        let now = ContinuousClock.now
        guard energyTask == nil, Self.isDue(lastEnergyRefresh, every: interval, at: now) else { return }
        lastEnergyRefresh = now
        energyTask = Task.detached(priority: .utility) { [weak self, runner] in
            let command = ToolCommand(executable: URL(fileURLWithPath: "/usr/bin/top"),
                                      arguments: ["-l", "2", "-s", "1", "-n", "8", "-o", "power", "-stats", "pid,command,power"])
            let output = try? await runner.run(command, timeout: 5)
            guard !Task.isCancelled else { return }
            await self?.receivedEnergyProcesses(output)
        }
    }

    private func receivedEnergyProcesses(_ output: CommandOutput?) {
        guard !Task.isCancelled else { return }
        if let output, output.succeeded { energyProcesses = EnergyProcessUsage.parse(output.stdout) }
        energyTask = nil
    }

    /// The Drive item keeps drive health ready for its popup, which shows no volumes: reading
    /// them each time asked macOS for every volume's purgeable space, about 16 ms of CPU time
    /// every 15 seconds, all day. A page that shows them reads them at once, without waiting
    /// out the interval.
    private func refreshEnvironmentIfNeeded(volumes: Bool) {
        let now = ContinuousClock.now
        guard environmentTask == nil,
              (volumes && !environmentHasVolumes)
                || lastEnvironmentRefresh.map({ $0.duration(to: now) >= .seconds(15) }) ?? true else { return }
        lastEnvironmentRefresh = now
        environmentTask = Task.detached(priority: .utility) { [weak self, environmentSource] in
            let reading = await environmentSource(volumes)
            let cancelled = Task.isCancelled
            await self?.receivedEnvironment(reading, includesVolumes: volumes, cancelled: cancelled)
        }
    }

    private func receivedEnvironment(_ reading: MonitorEnvironment, includesVolumes: Bool, cancelled: Bool) {
        environmentTask = nil
        if cancelled {
            lastEnvironmentRefresh = nil
        } else {
            environment = reading
            environmentHasVolumes = includesVolumes
        }
    }

    /// Slow commands run independently: CPU, memory and temperature readings never wait for them.
    private func refreshProcessesIfNeeded(requested: Bool, interval: Duration) {
        guard requested else {
            processTask?.cancel()
            processTask = nil
            pendingProcesses = nil
            lastProcessRefresh = nil
            processStatus = .idle
            return
        }
        let now = ContinuousClock.now
        if processTask == nil, Self.isDue(lastProcessRefresh, every: interval, at: now) {
            if processStatus == .idle { processStatus = .loading }
            lastProcessRefresh = now
            processTask = Task.detached(priority: .utility) { [weak self, runner] in
                // The C locale keeps the decimal point: `ps` prints "1,1" under a comma-decimal
                // locale, which the parser reads as no number at all.
                let command = ToolCommand(executable: URL(fileURLWithPath: "/bin/ps"), arguments: ["-Ao", "pid=,pcpu=,rss=,comm="],
                                          environment: ["LC_ALL": "C"])
                let output = try? await runner.run(command, timeout: 5)
                await self?.finishProcessRefresh(output)
            }
        }
    }

    /// Readings come a moment early or late, so one within 100 ms of its time counts as due:
    /// otherwise every other one could be skipped.
    private static func isDue(_ last: ContinuousClock.Instant?, every interval: Duration,
                              at now: ContinuousClock.Instant) -> Bool {
        last.map { $0.duration(to: now) >= interval - .milliseconds(100) } ?? true
    }

    private func finishProcessRefresh(_ output: CommandOutput?) {
        guard !Task.isCancelled else { return }
        if let output, output.succeeded {
            pendingProcesses = ProcessListParser.parse(output.stdout)
            processStatus = .ready
        } else {
            processStatus = .unavailable
        }
        processTask = nil
    }

    private func refreshBatteryHealthIfNeeded() {
        let now = ContinuousClock.now
        guard batteryHealthTask == nil,
              lastBatteryHealthRefresh.map({ $0.duration(to: now) >= .seconds(1_800) }) ?? true else { return }
        lastBatteryHealthRefresh = now
        batteryHealthTask = Task.detached(priority: .utility) { [weak self, batteryHealthSource] in
            let value = await batteryHealthSource()
            await self?.finishBatteryHealthRefresh(value)
        }
    }

    private func finishBatteryHealthRefresh(_ value: Double?) {
        guard !Task.isCancelled else { return }
        batteryHealth = value
        batteryHealthTask = nil
    }
}
