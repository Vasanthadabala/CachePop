import Foundation

nonisolated struct CleanupSelection: Sendable, Equatable {
    let item: CleanupItem
    let action: CleanupAction
}

nonisolated protocol CleanupServicing: Sendable {
    func scan(settings: CleanupSettings, onGroup: @escaping @Sendable (CleanupGroup) async -> Void) async -> CleanupScanResult
    /// The same, saying how far the scan has got, from 0 to 1, where it can.
    func scan(settings: CleanupSettings, onProgress: @escaping @Sendable (Double) -> Void,
              onGroup: @escaping @Sendable (CleanupGroup) async -> Void) async -> CleanupScanResult
    func refreshRunningApps(in result: CleanupScanResult) async -> CleanupScanResult
    func clean(_ selections: [CleanupSelection], neverClean: NeverCleanList,
               onProgress: @escaping @Sendable (Int, CleanupItem) async -> Void) async -> CleanupReport
}

nonisolated extension CleanupServicing {
    /// Services that can't say how far they've got report nothing until they're done.
    func scan(settings: CleanupSettings, onProgress: @escaping @Sendable (Double) -> Void,
              onGroup: @escaping @Sendable (CleanupGroup) async -> Void) async -> CleanupScanResult {
        await scan(settings: settings, onGroup: onGroup)
    }
}
