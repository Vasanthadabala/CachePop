import AppKit
import SwiftUI

extension PhotoIssue {
    var symbolName: String {
        switch self {
        case .blurry: "camera.aperture"
        case .dark: "moon.fill"
        case .overexposed: "sun.max.fill"
        }
    }
}

extension MemoryPressure {
    @MainActor var color: Color {
        switch self {
        case .normal: AppTheme.Status.success
        case .warning: AppTheme.Status.warning
        case .critical: AppTheme.Palette.red.solid
        }
    }
}

extension MonitorStatus.Level {
    @MainActor var color: Color {
        switch self {
        case .normal: AppTheme.Status.success
        case .warning: AppTheme.Status.warning
        case .unavailable: AppTheme.Colors.textSecondary
        }
    }
}

/// Shared data colors keep each metric consistent between main pages and popup charts.
/// Menu bar values stay white; network arrows use their traffic colors.
/// Gray also identifies inactive and unavailable data.
enum Metric {
    static let cpu = AppTheme.Palette.blue
    static let gpu = AppTheme.Palette.violet
    static let memory = AppTheme.Palette.turquoise
    static let drive = AppTheme.Palette.blue
    static let battery = AppTheme.Palette.green
    static let temperature = AppTheme.Palette.orange
    static let fans = AppTheme.Palette.turquoise
    static let power = AppTheme.Palette.orange
    static let incoming = AppTheme.Palette.blue
    static let outgoing = AppTheme.Palette.red
    static let cpuSystem = AppTheme.Palette.red
    static let idle = Hue(.lightGray)
    // Core types use the turquoise and violet-blue from the reference chart.
    static let efficiency = AppTheme.Palette.turquoise
    static let performance = AppTheme.Palette.violet
    static let wired = AppTheme.Palette.orange
    static let compressed = AppTheme.Palette.violet
    static let cached = Hue(.lightGray)

    static let renderer = AppTheme.Palette.blue
    static let tiler = AppTheme.Palette.turquoise

    static func core(_ kind: CPUCoreKind?) -> Hue {
        switch kind {
        case .efficiency: efficiency
        case .performance: performance
        case nil: cpu
        }
    }

    static func batteryCharge(percent: Int, isCharging: Bool) -> Color {
        if isCharging || percent > 20 { return battery.solid }
        return percent > 10 ? AppTheme.Status.warning : AppTheme.Palette.red.solid
    }
}

extension SensorGroup {
    @MainActor var hue: Hue {
        switch self {
        case .cpu: Metric.cpu
        case .gpu: Metric.gpu
        case .memory: Metric.memory
        case .drive: Metric.drive
        case .battery: Metric.battery
        case .other: Metric.temperature
        }
    }
}

extension PhotoIssue {
    @MainActor var hue: Hue {
        switch self {
        case .blurry: AppTheme.Palette.turquoise
        case .dark: AppTheme.Palette.violet
        case .overexposed: AppTheme.Palette.orange
        }
    }
}

/// Each section's own colour, for its icon, figures and primary action.
extension AppSection {
    var style: ModuleStyle {
        switch self {
        case .smartScan:     AppTheme.Modules.smartScan
        case .cleanUp:       AppTheme.Modules.cleanUp
        case .largeFiles:    AppTheme.Modules.largeFiles
        case .duplicates:    AppTheme.Modules.duplicates
        case .organize:      AppTheme.Modules.organize
        case .photos:        AppTheme.Modules.photos
        case .systemMonitor: AppTheme.Modules.systemMonitor
        case .diskUsage:     AppTheme.Modules.diskUsage
        case .apps:          AppTheme.Modules.apps
        case .loginItems:    AppTheme.Modules.loginItems
        case .maintenance:   AppTheme.Modules.maintenance
        case .settings:      AppTheme.Modules.settings
        }
    }
}

/// Each Clean Up category's icon, drawn like a sidebar icon: white on a coloured tile, in the
/// sidebar's own colours. Only the icons carry these; the bar, ticks and figures on Clean Up's
/// pages stay in its one colour.
extension CleanupGroupKind {
    var style: ModuleStyle {
        switch self {
        case .xcode:           AppTheme.Modules.smartScan
        case .simulators:      AppTheme.Modules.maintenance
        case .developerCaches: AppTheme.Modules.largeFiles
        case .projects:        AppTheme.Modules.apps
        case .assistants:      AppTheme.Modules.photos
        case .devices:         AppTheme.Modules.systemMonitor
        case .leftovers:       AppTheme.Modules.diskUsage
        case .general:         AppTheme.Modules.cleanUp
        case .downloads:       AppTheme.Modules.loginItems
        }
    }

    /// The same symbol, filled where it has a filled form: for a white glyph on a colour tile.
    var tileSymbolName: String {
        switch self {
        case .xcode:           "hammer.fill"
        case .simulators:      "iphone"
        case .developerCaches: "shippingbox.fill"
        case .projects:        "folder.fill.badge.gearshape"
        case .assistants:      "bubble.left.and.text.bubble.right.fill"
        case .devices:         "ipad.and.iphone"
        case .leftovers:       "app.dashed"
        case .general:         "archivebox.fill"
        case .downloads:       "arrow.down.circle.fill"
        }
    }
}
