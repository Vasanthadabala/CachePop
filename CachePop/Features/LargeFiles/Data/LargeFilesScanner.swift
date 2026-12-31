import CryptoKit
import Foundation

/// What kind of file something is, for the Large Files filter.
/// Finds big files and exact duplicates in user folders. Read-only: the view model moves the
/// files the user picks to the Trash.
nonisolated enum LargeFilesScanner {
    /// Decimal megabytes, the way sizes are shown: 100 MB is 100,000,000 bytes.
    static let largeFileThreshold: Int64 = 100 * 1_000_000
    /// Smaller copies aren't worth the user's attention. Low enough for Word documents, which
    /// are often 15–60 KB; only the kinds below are compared, so it stays quick.
    static let duplicateMinimumSize: Int64 = 10_000
    /// Duplicates compares only videos, photos, installers, PDFs and Word documents. Photos are
    /// the formats the Photos section reads; videos are found by type, as Large Files' Videos
    /// filter finds them.
    static let duplicateExtensions: Set<String> = PhotoScanner.imageExtensions
        .union(["dmg", "pkg", "mpkg", "xip", "iso"])
        .union(["pdf", "doc", "docx"])

    static func isDuplicateKind(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        // To macOS ".ts" is a video, but on a developer's Mac it's nearly always TypeScript.
        return duplicateExtensions.contains(ext) || (ext != "ts" && FileKind.of(url) == .videos)
    }
    static let fileLimit = 300_000

    /// Build output and dependency folders: big, regenerable, and not the user's files.
    static let skippedFolderNames: Set<String> = [
        ".build", ".dart_tool", ".gradle", ".idea", ".next", ".nuxt", ".svelte-kit", ".swiftpm",
        ".venv", "build", "coverage", "deriveddata", "dist", "node_modules", "pods", "target",
        "vendor", "venv", "carthage"
    ]

    /// Names from the list above that ordinary folders have too ("Vendor", "Build"). These are
    /// only skipped inside a project.
    static let projectOnlyFolderNames: Set<String> = [
        "build", "carthage", "coverage", "dist", "pods", "target", "vendor", "venv"
    ]

    /// A folder holding one of these is a source-code project, or for `pyvenv.cfg` a Python
    /// environment, and is left alone.
    static let projectMarkers = [
        ".git", "Package.swift", "package.json", "build.gradle", "Cargo.toml", "go.mod", "pubspec.yaml", "pyvenv.cfg"
    ]

    static func homeFolders(home: URL) -> [URL] {
        ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public"]
            .map { home.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func scan(
        roots: [URL],
        largeThreshold: Int64 = largeFileThreshold,
        maximumFiles: Int = fileLimit,
        skipping: [URL] = [],
        isOnInternalDrive: (URL) -> Bool = { InternalDrive.contains($0) },
        finding: Set<FileSearch> = [.largeFiles, .duplicates],
        progress: @Sendable (String) -> Void = { _ in },
        discoveryProgress: @Sendable (FileScanProgress) -> Void = { _ in },
        comparisonProgress: @Sendable (FileScanProgress) -> Void = { _ in }
    ) -> LargeFilesResult {
        let findsLarge = finding.contains(.largeFiles)
        let findsCopies = finding.contains(.duplicates)
        var result = LargeFilesResult()
        var bySize: [Int64: [FoundFile]] = [:]
        // A file with two names (hard links) is one large file, not two.
        var largeStorage = Set<FileReviewIdentity.Storage>()
        let skipped = SkippedFolders(skipping)
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey, .totalFileSizeKey,
            .contentModificationDateKey, .mayShareFileContentKey
        ]

        let folders = distinctRoots(roots)
        for (index, root) in folders.enumerated() {
            if Task.isCancelled { return result }
            // The number of files in a folder is unknown until it has been walked.
            let discovered = Double(index) / Double(folders.count)
            discoveryProgress(FileScanProgress(detail: root.path, fraction: discovered))
            // Only the internal drive is scanned. Said in the results, like the Never Clean list.
            guard isOnInternalDrive(root) else {
                result.externalRoots.append(root)
                continue
            }
            // Said in the results: otherwise a folder on the list would only show as "nothing found".
            if skipped.covers(root) {
                result.skippedRoots.append(root)
                continue
            }
            progress(root.path)
            guard FileManager.default.fileExists(atPath: root.path) else {
                result.unreadableCount += 1
                continue
            }
            var unreadable = 0
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in
                    unreadable += 1
                    return true
                }
            ) else { continue }

            var done = false
            while !done {
                if Task.isCancelled { return result }
                autoreleasepool {
                    guard var url = enumerator.nextObject() as? URL else { done = true; return }
                    guard result.scannedFileCount < maximumFiles else {
                        result.wasLimited = true
                        done = true
                        return
                    }
                    guard let values = try? url.resourceValues(forKeys: keys) else {
                        unreadable += 1
                        return
                    }
                    if values.isDirectory == true {
                        if shouldSkip(url) || skipped.contains(url) { enumerator.skipDescendants() }
                        return
                    }
                    guard values.isRegularFile == true else { return }

                    result.scannedFileCount += 1
                    if result.scannedFileCount.isMultiple(of: 2_000) {
                        let path = url.deletingLastPathComponent().path
                        progress(path)
                        discoveryProgress(FileScanProgress(detail: path, fraction: discovered))
                    }

                    let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                    let isLarge = findsLarge && size >= largeThreshold
                    let mayBeCopy = findsCopies && size >= duplicateMinimumSize && isDuplicateKind(url)
                    guard isLarge || mayBeCopy else { return }
                    let modified = values.contentModificationDate
                    let logicalSize = Int64(values.fileSize ?? 0)
                    // Only the data fork is hashed. A file with nothing in it, or with a resource
                    // fork as well, could match another file without being the same.
                    let hashCoversContents = logicalSize > 0
                        && Int64(values.totalFileSize ?? values.fileSize ?? 0) == logicalSize
                    let sharesStorage = values.mayShareFileContent == true
                    // Results need the path, not the enumerator's cached metadata dictionaries.
                    url.removeAllCachedResourceValues()
                    guard let identity = FileReviewIdentity.read(url) else { unreadable += 1; return }
                    let file = FoundFile(url: url, size: size, modified: modified, identity: identity,
                                         sharesStorage: sharesStorage)
                    if isLarge, largeStorage.insert(identity.storage).inserted {
                        result.largeFiles.append(file)
                    }
                    if mayBeCopy, hashCoversContents {
                        bySize[logicalSize, default: []].append(file)
                    }
                }
            }
            result.unreadableCount += unreadable
            if result.wasLimited { break }
        }

        result.largeFiles.sort { $0.size > $1.size }
        if findsCopies {
            progress("Comparing files with the same size…")
            comparisonProgress(FileScanProgress(detail: "Comparing files with the same size…", fraction: 0))
            result.duplicates = duplicateSets(bySize.values.filter { $0.count > 1 }, progress: comparisonProgress)
            result.copyCandidates = bySize.values.flatMap { $0 }
            if !Task.isCancelled {
                comparisonProgress(FileScanProgress(detail: "Comparing files with the same size…", fraction: 1))
            }
        }
        return result
    }

    /// `roots` without any that is the same folder as, or inside, another (Settings allows adding
    /// both ~/Documents and ~/Documents/Work). Walking a file twice would list it as its own
    /// duplicate, and trashing the "extra copy" would trash the only one.
    static func distinctRoots(_ roots: [URL]) -> [URL] {
        let paths = roots.map { PathSafety.canonicalPath($0) ?? $0.standardizedFileURL.path }
        var kept: [Int] = []
        // Shortest first, so a folder is kept before anything inside it.
        for index in paths.indices.sorted(by: { paths[$0].count < paths[$1].count }) {
            let path = paths[index]
            let isCovered = kept.contains { parent in
                let parentPath = paths[parent]
                return path == parentPath || path.hasPrefix(parentPath.hasSuffix("/") ? parentPath : parentPath + "/")
            }
            if !isCovered { kept.append(index) }
        }
        return kept.sorted().map { roots[$0] }
    }

    static func shouldSkip(_ directory: URL) -> Bool {
        if isBuildFolder(directory) { return true }
        if directory.pathExtension == "xcodeproj" || directory.pathExtension == "xcworkspace" { return true }
        return hasProjectMarker(directory)
    }

    /// True for build output and dependency folders. A name ordinary folders have too, such as
    /// "Build" or "Vendor", only counts when the folder around it is a project.
    static func isBuildFolder(_ directory: URL) -> Bool {
        let name = directory.lastPathComponent.lowercased()
        guard skippedFolderNames.contains(name) else { return false }
        return !projectOnlyFolderNames.contains(name) || hasProjectMarker(directory.deletingLastPathComponent())
    }

    static func hasProjectMarker(_ directory: URL) -> Bool {
        // For every folder in the scan, so without making a URL for each name: that more than
        // doubled the time a scan spends on a folder.
        let path = directory.path
        return projectMarkers.contains { access("\(path)/\($0)", F_OK) == 0 }
    }

    /// Same size → same first and last 64 KB → same SHA-256. Each step only reads files that
    /// still have a match, so most files are never read at all.
    static func duplicateSets(_ sameSizeGroups: [[FoundFile]], progress: @Sendable (FileScanProgress) -> Void = { _ in }) -> [DuplicateSet] {
        var sets: [DuplicateSet] = []
        let total = sameSizeGroups.count
        for (index, group) in sameSizeGroups.enumerated() {
            if Task.isCancelled { break }
            if index.isMultiple(of: max(total / 100, 1)) {
                progress(.counted("Comparing files with the same size…", completed: index, total: total))
            }
            // Hard links are names for the same storage, not extra duplicate copies.
            var seenStorage = Set<FileReviewIdentity.Storage>()
            let distinct = group.filter { file in
                guard let identity = file.identity else { return true }
                return seenStorage.insert(identity.storage).inserted
            }
            let byQuickHash = Dictionary(grouping: distinct) { quickHash($0.url) ?? "unreadable-\($0.id)" }
            guard !Task.isCancelled else { return [] }
            for candidates in byQuickHash.values where candidates.count > 1 {
                guard !Task.isCancelled else { return [] }
                let byFullHash = Dictionary(grouping: candidates) { fullHash($0.url) ?? "unreadable-\($0.id)" }
                for (hash, files) in byFullHash where files.count > 1 && !hash.hasPrefix("unreadable-") {
                    sets.append(DuplicateSet(id: hash, files: files.sorted(by: isKeptBefore)))
                }
            }
        }
        return sets.sorted { $0.extraBytes > $1.extraBytes }
    }

    /// Newest first: the first copy is the one kept. Finder keeps the date when it copies a
    /// file, so equal dates are common. Then the name without a copy suffix comes first, then
    /// the shorter path, then path order.
    static func isKeptBefore(_ first: FoundFile, _ second: FoundFile) -> Bool {
        let firstDate = first.modified ?? .distantPast
        let secondDate = second.modified ?? .distantPast
        if firstDate != secondDate { return firstDate > secondDate }
        let firstIsCopy = hasCopySuffix(first.url)
        let secondIsCopy = hasCopySuffix(second.url)
        if firstIsCopy != secondIsCopy { return !firstIsCopy }
        let firstPath = first.url.path
        let secondPath = second.url.path
        if firstPath.count != secondPath.count { return firstPath.count < secondPath.count }
        return firstPath < secondPath
    }

    /// "Report copy.pdf", "Report copy 2.pdf", "Report (1).pdf" and "Report 2.pdf".
    static func hasCopySuffix(_ url: URL) -> Bool {
        url.deletingPathExtension().lastPathComponent
            .range(of: "( copy( [0-9]+)?| \\([0-9]+\\)| [0-9]+)$", options: .regularExpression) != nil
    }

    /// Bytes read from each end of a file for `quickHash`.
    static let quickHashChunkSize = 65_536

    /// SHA-256 of the first and last 64 KB (the whole file when smaller), read with `pread` into
    /// one buffer. `FileHandle` returned each read as autoreleased data, and the scan has no pool
    /// to drain until it ends: 128 KB stayed in memory for every file compared, 126 MB for 1,000.
    static func quickHash(_ url: URL) -> String? {
        guard !Task.isCancelled else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        let chunk = quickHashChunkSize
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: 16)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        let end = Int64(info.st_size)
        guard let head = readFully(descriptor, into: buffer, at: 0) else { return nil }
        hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<head]))
        if end > Int64(chunk) {
            guard let tail = readFully(descriptor, into: buffer, at: end - Int64(chunk)) else { return nil }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<tail]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Reads from `offset` until `buffer` is full or the file ends. The bytes read, or nil when a
    /// read fails.
    private static func readFully(_ descriptor: Int32, into buffer: UnsafeMutableRawBufferPointer, at offset: Int64) -> Int? {
        var filled = 0
        while filled < buffer.count {
            let count = pread(descriptor, buffer.baseAddress! + filled, buffer.count - filled, off_t(offset) + off_t(filled))
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { break }
            filled += count
        }
        return filled
    }

    /// Bytes read at a time when hashing a whole file.
    static let hashChunkSize = 512 * 1_024

    /// Reads into one buffer, reused for the whole file. A new 4 MB chunk for every read left
    /// freed multi-megabyte blocks that the allocator kept resident after the scan.
    static func fullHash(_ url: URL) -> String? {
        guard !Task.isCancelled else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: hashChunkSize, alignment: 16)
        defer { buffer.deallocate() }
        return digest { hasher in
            var count: Int
            repeat { count = read(descriptor, buffer.baseAddress, buffer.count) } while count < 0 && errno == EINTR
            guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard count > 0 else { return false }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
            return true
        }
    }

    /// Feeds `hasher` one chunk at a time until `readChunk` returns false at the end. Nil when a
    /// read fails or the scan is cancelled: a partial digest must never identify two files as
    /// duplicates.
    static func digest(_ readChunk: (inout SHA256) throws -> Bool) -> String? {
        var hasher = SHA256()
        do {
            while true {
                if Task.isCancelled { return nil }
                guard try readChunk(&hasher) else { break }
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Folders a scan leaves alone: the user's Never Clean folders, and media that other apps manage.
nonisolated struct SkippedFolders: Sendable {
    private let list: NeverCleanList
    private let keys: Set<String>
    private let names: Set<String>

    init(_ folders: [URL]) {
        list = NeverCleanList(folders: folders)
        keys = Set(folders.map(NeverCleanFolders.key))
        names = Set(folders.map { $0.lastPathComponent.lowercased() })
    }

    /// True when `url` is one of the folders, or inside one.
    func covers(_ url: URL) -> Bool { list.protects(url) }

    /// True when `directory` is one of the folders. A walk never enters a skipped folder, so it
    /// only meets them from outside, and the name check spares a path lookup for every other one.
    func contains(_ directory: URL) -> Bool {
        names.contains(directory.lastPathComponent.lowercased()) && keys.contains(NeverCleanFolders.key(directory))
    }
}
