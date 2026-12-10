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

/// What happened to the library photos a removal asked for, by identifier.
nonisolated struct LibraryRemoval: Sendable, Equatable {
    /// Moved to Recently Deleted.
    var deleted: Set<String> = []
    /// No longer in the library when the removal started.
    var missing: Set<String> = []
    /// Left in the library: made a favourite since the scan.
    var kept: Set<String> = []

    /// What to do with each of `identifiers`, given whether each photo still in the library is a
    /// favourite now (`favouritesNow`). `deleted` holds the ones to delete.
    static func planned(for identifiers: [String], favouritesNow: [String: Bool],
                        scanFavourites: Set<String>) -> LibraryRemoval {
        var removal = LibraryRemoval()
        for identifier in identifiers {
            guard let isFavourite = favouritesNow[identifier] else {
                removal.missing.insert(identifier)
                continue
            }
            if isFavourite && !scanFavourites.contains(identifier) {
                removal.kept.insert(identifier)
            } else {
                removal.deleted.insert(identifier)
            }
        }
        return removal
    }
}

nonisolated protocol PhotoLibraryManaging: Sendable {
    func requestAccess() async -> Bool
    func delete(_ identifiers: [String]) async throws
    /// Moves the photos to Recently Deleted, after Photos asks, except any made a favourite since
    /// the scan. `scanFavourites` are the ones that were favourites at the scan, ticked on purpose.
    func delete(_ identifiers: [String], scanFavourites: Set<String>) async throws -> LibraryRemoval
}

nonisolated extension PhotoLibraryManaging {
    /// Libraries that can't look photos up again delete what they're given.
    func delete(_ identifiers: [String], scanFavourites: Set<String>) async throws -> LibraryRemoval {
        try await delete(identifiers)
        return LibraryRemoval(deleted: Set(identifiers))
    }
}
