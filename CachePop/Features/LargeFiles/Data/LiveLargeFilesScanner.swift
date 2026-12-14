import Foundation

nonisolated struct LiveLargeFilesScanner: LargeFilesScanning {
    func defaultRoots(home: URL) -> [URL] { LargeFilesScanner.homeFolders(home: home) }
    @concurrent
    func scan(roots: [URL], threshold: Int64, progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult {
        LargeFilesScanner.scan(roots: roots, largeThreshold: threshold, progress: progress)
    }
    @concurrent
    func scan(roots: [URL], threshold: Int64, skipping: [URL],
              progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult {
        LargeFilesScanner.scan(roots: roots, largeThreshold: threshold, skipping: skipping, progress: progress)
    }
    /// Duplicates looks deeper once identical copies are found: copies that are the same photo,
    /// video or document without being the same bytes.
    @concurrent
    func scan(roots: [URL], threshold: Int64, skipping: [URL], finding: FileSearch,
              progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult {
        var result = LargeFilesScanner.scan(roots: roots, largeThreshold: threshold, skipping: skipping, finding: [finding], progress: progress)
        if finding == .duplicates, !Task.isCancelled {
            let likely = await LikelyCopies.find(in: result.copyCandidates, identical: result.duplicates, progress: progress)
            result.duplicates += likely
        }
        result.copyCandidates = []
        return result
    }
}
