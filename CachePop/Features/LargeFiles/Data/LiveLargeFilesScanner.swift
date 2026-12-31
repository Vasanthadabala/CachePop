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
        await scanReportingProgress(roots: roots, threshold: threshold, skipping: skipping, finding: finding, report: { progress($0.detail) })
    }

    @concurrent
    func scanReportingProgress(roots: [URL], threshold: Int64, skipping: [URL], finding: FileSearch,
                               report: @escaping @Sendable (FileScanProgress) -> Void) async -> LargeFilesResult {
        guard finding == .duplicates else {
            return LargeFilesScanner.scan(roots: roots, largeThreshold: threshold, skipping: skipping,
                                          finding: [finding], progress: { report(FileScanProgress(detail: $0)) })
        }

        // Discovery, identical comparisons, then the deeper photo/video/document checks.
        // Their relative costs vary with the files, so each gets a share of the overall estimate.
        report(FileScanProgress(detail: "Looking through your folders…", fraction: 0))
        var result = LargeFilesScanner.scan(roots: roots, largeThreshold: threshold, skipping: skipping, finding: [finding],
                                            discoveryProgress: { report($0.scaled(to: 0...0.2)) },
                                            comparisonProgress: { report($0.scaled(to: 0.2...0.45)) })
        if !Task.isCancelled {
            let likely = await LikelyCopies.find(in: result.copyCandidates, identical: result.duplicates,
                                                progress: { report($0.scaled(to: 0.45...0.99)) })
            result.duplicates += likely
        }
        result.copyCandidates = []
        if !Task.isCancelled {
            report(FileScanProgress(detail: "Scan complete", fraction: 1))
        }
        return result
    }
}
