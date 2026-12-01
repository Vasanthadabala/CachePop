import Foundation

/// One row in Disk Usage: a folder or file and how much space it takes.
nonisolated struct UsageEntry: Identifiable, Sendable, Equatable {
    let url: URL
    let isDirectory: Bool
    /// nil while it's being measured.
    var bytes: Int64?
    var hasUnreadableParts = false

    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

nonisolated enum DiskUsagePolicy {
    /// Rows smaller than this are folded into one "Other items" row.
    static let minimumRowBytes: Int64 = 1_000_000
}

/// The overview's four parts, which always add up to the disk's size.
///
/// Measured folder sizes count shared storage once per copy (APFS clones, a file hard-linked
/// from two folders), so Applications and Home can come to more than the disk has in use.
/// Home is then capped at what is left of the used space.
nonisolated struct DiskBreakdown: Sendable, Equatable {
    let applications: Int64
    let home: Int64
    /// Used space that is neither Applications nor Home: macOS, other users, other volumes.
    let other: Int64
    let free: Int64

    init(disk: DiskInfo, applicationsBytes: Int64, homeBytes: Int64) {
        let used = disk.usedBytes
        applications = min(max(applicationsBytes, 0), used)
        home = min(max(homeBytes, 0), used - applications)
        other = used - applications - home
        free = max(disk.totalBytes - used, 0)
    }
}
