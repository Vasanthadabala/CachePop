import Foundation

nonisolated enum LargeFilePolicy {
    /// Decimal megabytes, the way sizes are shown: 100 MB is 100,000,000 bytes.
    static let defaultThreshold: Int64 = 100 * 1_000_000

    /// Where the Music and TV apps keep the media in their libraries. Moving a file out of one
    /// leaves a broken entry in the app, so these folders are not looked in.
    static func managedMediaFolders(home: URL) -> [URL] {
        ["Music/Music", "Music/iTunes", "Movies/TV"].map { home.appendingPathComponent($0, isDirectory: true) }
    }
}
/// What a scan of the user's folders looks for. Large Files and Duplicates are two sections,
/// and each runs its own scan.
nonisolated enum FileSearch: Sendable, Hashable {
    case largeFiles
    case duplicates
}

nonisolated protocol LargeFilesScanning: Sendable {
    func defaultRoots(home: URL) -> [URL]
    func scan(roots: [URL], threshold: Int64, progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult
    /// The same scan, leaving out the `skipping` folders and everything inside them.
    func scan(roots: [URL], threshold: Int64, skipping: [URL],
              progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult
    /// The same, looking only for `finding`: large files skip comparing files, duplicates skip
    /// listing large ones.
    func scan(roots: [URL], threshold: Int64, skipping: [URL], finding: FileSearch,
              progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult
}

nonisolated extension LargeFilesScanning {
    /// Scanners with nothing to leave out only need the plain scan.
    func scan(roots: [URL], threshold: Int64, skipping: [URL],
              progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult {
        await scan(roots: roots, threshold: threshold, progress: progress)
    }

    /// Scanners that always find both are used as they are.
    func scan(roots: [URL], threshold: Int64, skipping: [URL], finding: FileSearch,
              progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult {
        await scan(roots: roots, threshold: threshold, skipping: skipping, progress: progress)
    }
}

nonisolated protocol FileClassifying: Sendable {
    func kind(of url: URL) -> FileKind
}

@MainActor
protocol LargeFilePreferencesProviding {
    var largeFileFolders: [String] { get }
    var largeFileThreshold: Int64 { get }
    /// Folders on the Never Clean list. They are not looked in, and nothing in them is moved.
    var neverCleanFolders: [URL] { get }
}
