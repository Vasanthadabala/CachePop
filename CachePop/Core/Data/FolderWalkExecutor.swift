import Foundation

/// Threads of CachePop's own for scans that walk folders without pausing.
///
/// Swift's shared threads are as many as the Mac has cores, and the menu bar's readings, the fan
/// heat check and everything else awaited run on them. A walk holds its thread until it's done,
/// which can take minutes. Clean Up runs nine scanners side by side and a walk for each project:
/// with 20 projects, a reading due every second waited over 4 seconds.
///
/// Use it with `withTaskExecutorPreference`: child tasks follow, and cancelling still works.
nonisolated final class FolderWalkExecutor: TaskExecutor {
    static let shared = FolderWalkExecutor()

    private let queue = OperationQueue()

    /// `width` walks at a time; the rest wait their turn. More would only share the same disk.
    init(width: Int = max(4, min(ProcessInfo.processInfo.activeProcessorCount, 8))) {
        queue.name = "CachePop.folderWalks"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = width
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.addOperation { job.runSynchronously(on: executor) }
    }
}
