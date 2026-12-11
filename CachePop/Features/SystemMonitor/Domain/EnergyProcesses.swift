import Foundation

nonisolated struct EnergyProcessUsage: Identifiable, Sendable, Equatable {
    let pid: Int32
    let name: String
    /// macOS top's relative POWER score, not watts.
    let impact: Double
    var id: Int32 { pid }
    static func parse(_ output: String) -> [Self] {
        var rows: [Int32: Self] = [:]
        // top prints two samples; keeping the last row for each PID uses its measured interval.
        for line in output.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.first == "PID", fields.contains("POWER") { rows.removeAll(keepingCapacity: true); continue }
            guard fields.count >= 3, let pid = Int32(fields[0]), pid > 0,
                  let impact = Double(fields.last!), impact.isFinite, impact >= 0 else { continue }
            let name = fields.dropFirst().dropLast().joined(separator: " ")
            // `top` is the tool taking this measurement, and always scores itself near the top.
            guard name != "top" else { continue }
            rows[pid] = Self(pid: pid, name: name, impact: impact)
        }
        return Array(rows.values.sorted { $0.impact == $1.impact ? $0.pid < $1.pid : $0.impact > $1.impact }.prefix(8))
    }
}

nonisolated struct MonitorReadRequest: Sendable {
    var processes: Bool
    var details: Bool
    var gpuProcesses = false
    var driveProcesses = false
    var energyProcesses = false
    var network = false
    /// The SMC's GPU temperatures without the other details: Auto Boost's GPU and hottest-sensor
    /// rules need them while only the fan heat check is reading.
    var gpuTemperatures = false
    /// Something on screen shows CPU frequencies, power or display activity (IOReport). Otherwise
    /// they're only sampled every `backgroundInterval`, so a popup that opens can show them at once.
    var performance = true
    /// Something on screen, or the fan heat check, uses temperatures each second. Otherwise they're
    /// read every `backgroundInterval` and the last reading is reused in between.
    var temperatures = true
    /// Drive health, which only the Drive popup and System Monitor show.
    var environment = true
    /// The mounted volumes too, which only System Monitor shows. Each one's free space asks macOS
    /// what's purgeable, about 5 ms of CPU time a volume.
    var volumes = true
    /// How often to start the commands behind the process and energy lists. Each launch costs far
    /// more than every other reading, so they run less often while nobody can see their lists.
    var processInterval: Duration = Self.visibleProcessInterval
    var energyInterval: Duration = Self.visibleEnergyInterval
    /// How often to read every GPU client's counters. The GPU item keeps a recent list for its popup.
    var gpuProcessInterval: Duration = Self.visibleProcessInterval

    static let visibleProcessInterval: Duration = .seconds(1)
    /// Well within the 10 seconds a menu bar item's saved rows stay usable.
    static let backgroundProcessInterval: Duration = .seconds(5)
    static let visibleEnergyInterval: Duration = .seconds(5)
    static let backgroundEnergyInterval: Duration = .seconds(60)
    /// For readings nothing on screen shows: recent enough for a popup's first reading, as the
    /// rates and deltas behind them use readings up to 10 seconds apart.
    static let backgroundInterval: Duration = .seconds(5)
}
