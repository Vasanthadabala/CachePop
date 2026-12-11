import Foundation
import Synchronization

/// Lists a folder's contents for Disk Usage. Read-only.
nonisolated enum DiskUsageScanner {
    static func entries(in folder: URL, adding extra: [UsageEntry] = []) -> [UsageEntry] {
        var seen = Set(extra.map(\.id))
        return extra + FileManager.default.children(of: folder).compactMap { child in
            guard !Task.isCancelled, seen.insert(child.path).inserted else { return nil }
            var url = child
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey])
            guard values?.isSymbolicLink != true else { return nil }
            // The listing keeps the URL for as long as the folder can be shown: not its metadata.
            url.removeAllCachedResourceValues()
            return UsageEntry(url: url, isDirectory: values?.isDirectory == true && values?.isPackage != true)
        }
    }

    /// Measures every entry, at most `width` at a time, reporting each as it finishes.
    ///
    /// Off the caller's actor, and `onMeasured` with it: it runs once for every entry, so it
    /// shouldn't go to the main actor each time (a folder of 50,000 files was 50,000 jobs there).
    @concurrent
    static func measure(
        _ entries: [UsageEntry],
        width: Int = 4,
        onMeasured: @escaping @Sendable (UsageEntry) async -> Void
    ) async {
        await withTaskGroup(of: UsageEntry.self) { group in
            var remaining = entries.makeIterator()
            for _ in 0..<width {
                if let entry = remaining.next() { group.addTask { await measuredAside(entry) } }
            }
            while let result = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }
                await onMeasured(result)
                if let entry = remaining.next() { group.addTask { await measuredAside(entry) } }
            }
        }
    }

    static func measured(_ entry: UsageEntry) -> UsageEntry {
        measured(entry, isCancelled: { Task.isCancelled })
    }

    static func measured(_ entry: UsageEntry, isCancelled: () -> Bool) -> UsageEntry {
        // A URL of its own: measuring caches metadata on the URL it reads, and the listing keeps
        // the entry's URL.
        let size = DirectorySizer.size(of: URL(fileURLWithPath: entry.url.path, isDirectory: entry.isDirectory),
                                       isCancelled: isCancelled)
        var result = entry
        result.bytes = size.bytes
        result.hasUnreadableParts = size.hasUnreadableParts
        return result
    }

    /// Folder walks run here rather than on Swift's shared threads, which are as many as the Mac
    /// has cores. A walk can take minutes, and the overview and every folder opened walk four at a
    /// time: on an 8-core Mac, the overview and one open folder held every shared thread, so the
    /// menu bar's readings, icons and anything else awaited stopped until a walk ended.
    private static let walks = DispatchQueue(label: "CachePop.DiskUsage.walks", qos: .userInitiated,
                                             attributes: .concurrent, autoreleaseFrequency: .workItem)

    /// `measured(entry)`, with a folder (a package too) walked on `walks`. A file is one quick
    /// read, so it stays where it is.
    static func measuredAside(_ entry: UsageEntry) async -> UsageEntry {
        var info = stat()
        guard lstat(entry.url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return measured(entry) }
        let cancellation = WalkCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UsageEntry, Never>) in
                walks.async {
                    continuation.resume(returning: measured(entry, isCancelled: { cancellation.isCancelled }))
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }
}

/// Tells a walk on a dispatch queue that its task was cancelled.
nonisolated final class WalkCancellation: Sendable {
    private let cancelled = Atomic<Bool>(false)

    var isCancelled: Bool { cancelled.load(ordering: .relaxed) }
    func cancel() { cancelled.store(true, ordering: .relaxed) }
}
