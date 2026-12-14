import Foundation

/// How old a file must be to show, for the Large Files filter.
nonisolated enum FileAge: Int, CaseIterable, Identifiable, Sendable {
    case any = 0, threeMonths = 90, sixMonths = 180, year = 365

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .any:         "Any date"
        case .threeMonths: "Not changed in 3 months"
        case .sixMonths:   "Not changed in 6 months"
        case .year:        "Not changed in a year"
        }
    }

    func includes(_ file: FoundFile, now: Date = Date()) -> Bool {
        guard self != .any else { return true }
        guard let modified = file.modified else { return true }
        return now.timeIntervalSince(modified) >= TimeInterval(rawValue) * 86_400
    }
}


nonisolated struct FoundFile: Identifiable, Sendable, Hashable {
    /// The file's path. Stored, because making one from a URL takes long enough to slow down
    /// every tick in a list of thousands.
    let id: String
    let url: URL
    let size: Int64
    let modified: Date?
    var identity: FileReviewIdentity?
    /// True when the disk may hold this file's contents once for it and for a copy, as it does
    /// after duplicating a file in Finder. Removing it can then free less than its size.
    var sharesStorage: Bool

    init(url: URL, size: Int64, modified: Date?, identity: FileReviewIdentity? = nil, sharesStorage: Bool = false) {
        id = url.path
        self.url = url
        self.size = size
        self.modified = modified
        self.identity = identity
        self.sharesStorage = sharesStorage
    }

    var name: String { url.lastPathComponent }
}


/// Files with identical contents. Sorted newest first, so the first is the one to keep.
nonisolated struct DuplicateSet: Identifiable, Sendable, Equatable {
    let id: String
    let files: [FoundFile]

    var fileSize: Int64 { files.first?.size ?? 0 }
    /// Space taken by every copy beyond the first.
    var extraBytes: Int64 { fileSize * Int64(max(files.count - 1, 0)) }
    /// False when another copy has the same modification date. The first is then the one kept
    /// because of its name and place, not because it is newer.
    var firstIsNewest: Bool {
        guard files.count > 1 else { return true }
        return (files[0].modified ?? .distantPast) > (files[1].modified ?? .distantPast)
    }
    /// True when a copy may share its storage with another file, so removing the extra copies
    /// can free less than `extraBytes`.
    var mayShareStorage: Bool { files.contains(where: \.sharesStorage) }
}


nonisolated struct LargeFilesResult: Sendable, Equatable {
    var largeFiles: [FoundFile] = []
    var duplicates: [DuplicateSet] = []
    var scannedFileCount = 0
    var unreadableCount = 0
    var wasLimited = false
    /// Folders the scan was pointed at but left out, because each is on the Never Clean list or
    /// inside a folder that is.
    var skippedRoots: [URL] = []
    /// Folders the scan was pointed at but left out because they're on an external, network or
    /// disk-image drive: CachePop only looks through the internal drive.
    var externalRoots: [URL] = []

    var duplicateExtraBytes: Int64 { duplicates.reduce(0) { $0 + $1.extraBytes } }
    var extraCopies: [FoundFile] { duplicates.flatMap { Array($0.files.dropFirst()) } }
    /// Keep the headline and its two categories from counting large duplicate copies twice.
    var otherLargeFiles: [FoundFile] {
        let copies = Set(extraCopies.map(\.id))
        return largeFiles.filter { !copies.contains($0.id) }
    }

    static let empty = LargeFilesResult()
}
