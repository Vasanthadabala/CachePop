import Foundation

nonisolated protocol PhotoScanning: Sendable {
    func folders(home: URL) -> [URL]
    func scan(folders: [URL], includeLibrary: Bool, progress: @escaping @Sendable (Int, Int) -> Void) async -> PhotoScanResult
    /// The same scan, leaving out the `skipping` folders and everything inside them.
    func scan(folders: [URL], includeLibrary: Bool, skipping: [URL],
              progress: @escaping @Sendable (Int, Int) -> Void) async -> PhotoScanResult
}

nonisolated extension PhotoScanning {
    /// Scanners with nothing to leave out only need the plain scan.
    func scan(folders: [URL], includeLibrary: Bool, skipping: [URL],
              progress: @escaping @Sendable (Int, Int) -> Void) async -> PhotoScanResult {
        await scan(folders: folders, includeLibrary: includeLibrary, progress: progress)
    }
}
nonisolated protocol PhotoLibraryManaging: Sendable {
    func requestAccess() async -> Bool
    func delete(_ identifiers: [String]) async throws
}
