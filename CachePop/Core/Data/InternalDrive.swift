import Foundation

/// Whether a folder is on one of this Mac's internal drives. CachePop only looks through the
/// internal drive: external disks, network shares and disk images are left alone, even when a
/// tool has recorded a project there or a folder there is chosen to scan.
nonisolated enum InternalDrive {
    /// False for a folder on an external, network or disk-image volume, and when its volume
    /// can't be told. A path that doesn't exist is judged by the nearest folder above it that does.
    static func contains(_ url: URL) -> Bool {
        var probe = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            guard parent.path != probe.path else { return false }
            probe = parent
        }
        guard let values = try? probe.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsLocalKey]) else { return false }
        return values.volumeIsLocal == true && values.volumeIsInternal == true
    }
}
