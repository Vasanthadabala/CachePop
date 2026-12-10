import SwiftUI

@Observable
@MainActor
final class PhotosViewModel {
    enum Phase { case start, scanning, results }

    enum Tab: String, CaseIterable, Identifiable {
        case similar, blurry, dark, overexposed
        var id: String { rawValue }

        var issue: PhotoIssue? {
            switch self {
            case .similar:     nil
            case .blurry:      .blurry
            case .dark:        .dark
            case .overexposed: .overexposed
            }
        }

        var title: String { issue?.title ?? "Similar" }
    }

    /// Set without `withAnimation`; the page animates it. Inside `withAnimation`, after other changes,
    /// SwiftUI could redraw the sidebar before the new phase was stored and leave its spinner running.
    private(set) var phase: Phase = .start
    var scope: PhotoScope = .both
    var tab: Tab = .similar
    private(set) var result: PhotoScanResult = .empty {
        didSet {
            photosByID = Dictionary(result.allPhotos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            updateSelection()
        }
    }
    private(set) var measured = 0
    private(set) var total = 0
    var selectedIDs: Set<String> = [] {
        didSet { updateSelection() }
    }
    /// The ticked photos, added up when the ticks or results change. The page reads this many
    /// times per tick, and going through a large library each time made ticking slow.
    private(set) var selection = Selection()
    @ObservationIgnored private var photosByID: [String: AnalyzedPhoto] = [:]

    /// The ticked photos that are still listed.
    struct Selection: Equatable {
        var libraryCount = 0
        var fileCount = 0
        /// The size of the files; the Photos library doesn't say.
        var bytes: Int64 = 0
        var count: Int { libraryCount + fileCount }
    }
    var isConfirming = false
    private(set) var isRemoving = false
    var message: String?
    /// True when `message` says some ticked photos stayed where they were.
    private(set) var messageIsWarning = false
    /// Set when the library was part of the scope but Photos access is off.
    private(set) var libraryAccessDenied = false
    /// The library was the only place to look, and Photos access is off: nothing was checked.
    var nothingWasChecked: Bool { libraryAccessDenied && !scope.includesFolders }

    /// The last folder photos moved to the Trash, so they can be put back: where they went,
    /// every photo that left the lists with them, and the lists as they were.
    private(set) var lastMove: (trashed: [TrashedItem], removed: Set<String>, previous: PhotoScanResult)?

    /// Called after files are moved, so the app can refresh its free-space figure.
    var onSpaceChanged: () -> Void = {}
    /// Hands freed pages back to the system after a scan; `AppModel` wires it.
    var releaseUnusedMemory: () async -> Void = {}

    /// The folders on the Never Clean list. They are not looked in, and no photo in them is moved.
    var neverCleanFolders: () -> [URL] = { [] }

    private let scanner: any PhotoScanning
    private let library: any PhotoLibraryManaging
    private let fileActions: any FileActionPerforming
    private let restorer: any TrashRestoring
    private let desktop: any DesktopInteracting
    private let clearThumbnails: () -> Void
    let home: URL
    /// False in demo mode, which must never read the real Photos library.
    let allowsLibrary: Bool
    private var task: Task<Void, Never>?
    @ObservationIgnored private var scanRevision = UUID()
    @ObservationIgnored private var resetWhenIdle = false

    init(home: URL, allowsLibrary: Bool, scanner: any PhotoScanning, library: any PhotoLibraryManaging,
         fileActions: any FileActionPerforming, restorer: any TrashRestoring,
         desktop: any DesktopInteracting, clearThumbnails: @escaping () -> Void) {
        self.home = home
        self.allowsLibrary = allowsLibrary
        self.scanner = scanner
        self.library = library
        self.fileActions = fileActions
        self.restorer = restorer
        self.desktop = desktop
        self.clearThumbnails = clearThumbnails
        if !allowsLibrary { scope = .folders }
    }

    isolated deinit { task?.cancel() }

    var scopes: [PhotoScope] { allowsLibrary ? PhotoScope.allCases : [.folders] }

    // MARK: Scan

    func scan() {
        guard !isRemoving else { return }
        task?.cancel()
        scanRevision = UUID()
        let revision = scanRevision
        result = .empty
        clearThumbnails()
        selectedIDs = []
        message = nil
        lastMove = nil
        isConfirming = false
        measured = 0
        total = 0
        libraryAccessDenied = false
        let scope = scope
        let folders = scope.includesFolders ? scanner.folders(home: home) : []
        let skipped = neverCleanFolders()
        phase = .scanning

        let allowsLibrary = allowsLibrary
        task = Task { [weak self, scanner, library] in
            var includeLibrary = false
            if scope.includesLibrary && allowsLibrary {
                includeLibrary = await library.requestAccess()
                guard let self, !Task.isCancelled, self.scanRevision == revision else { return }
                self.libraryAccessDenied = !includeLibrary
            }
            guard !Task.isCancelled else { return }
            let result = await scanner.scan(folders: folders, includeLibrary: includeLibrary, skipping: skipped) { [weak self] done, total in
                Task { @MainActor [weak self] in
                    guard let self, self.scanRevision == revision else { return }
                    self.measured = done
                    self.total = total
                }
            }
            guard let self, !Task.isCancelled, self.scanRevision == revision else { return }
            self.result = result
            self.tab = Self.firstTab(with: result)
            self.phase = .results
            // Decoding and comparing photos leaves freed image buffers that the allocator keeps
            // resident until asked.
            await self.releaseUnusedMemory()
        }
    }

    static func firstTab(with result: PhotoScanResult) -> Tab {
        Tab.allCases.first { count(in: $0, of: result) > 0 } ?? .similar
    }

    func cancelScan() {
        scanRevision = UUID()
        task?.cancel()
        task = nil
        phase = .start
    }

    func startOver() {
        guard !isRemoving else { return }
        scanRevision = UUID()
        task?.cancel()
        task = nil
        result = .empty
        clearThumbnails()
        selectedIDs = []
        message = nil
        lastMove = nil
        isConfirming = false
        measured = 0
        total = 0
        libraryAccessDenied = false
        phase = .start
    }

    func resetForNavigation() {
        isConfirming = false
        guard !isRemoving else {
            resetWhenIdle = true
            return
        }
        resetWhenIdle = false
        startOver()
        tab = .similar
        scope = allowsLibrary ? .both : .folders
    }

    var progress: Double? { total > 0 ? Double(measured) / Double(total) : nil }

    // MARK: Lists

    static func count(in tab: Tab, of result: PhotoScanResult) -> Int {
        if let issue = tab.issue { return result.photos(with: issue).count }
        return result.similar.count
    }

    func count(in tab: Tab) -> Int { Self.count(in: tab, of: result) }

    // MARK: Selection

    var selectedPhotos: [AnalyzedPhoto] {
        result.allPhotos.filter { selectedIDs.contains($0.id) }
    }

    private func updateSelection() {
        var updated = Selection()
        for id in selectedIDs {
            guard let photo = photosByID[id] else { continue }
            if photo.isInLibrary { updated.libraryCount += 1 } else { updated.fileCount += 1 }
            updated.bytes += photo.bytes ?? 0
        }
        selection = updated
    }

    var selectedBytes: Int64 { selection.bytes }

    func toggle(_ photo: AnalyzedPhoto) {
        if selectedIDs.contains(photo.id) { selectedIDs.remove(photo.id) } else { selectedIDs.insert(photo.id) }
    }

    /// Ticks every shot but the best in each similar group. Favourites stay unticked.
    func selectAllButBest() {
        // As one change, so the selection is added up once.
        selectedIDs.formUnion(result.similar.flatMap(\.suggestedExtras).map(\.id))
    }

    func selectAll(_ issue: PhotoIssue) {
        selectedIDs.formUnion(result.photos(with: issue).map(\.id))
    }

    func deselectAll() { selectedIDs = [] }

    /// True when every shot of a group is ticked — worth a warning, since none would be left.
    func allSelected(_ group: SimilarGroup) -> Bool {
        group.photos.allSatisfy { selectedIDs.contains($0.id) }
    }

    // MARK: Remove

    var selectedLibraryCount: Int { selection.libraryCount }
    var selectedFileCount: Int { selection.fileCount }

    /// Files go to the Trash; library photos go to Photos' Recently Deleted after Photos asks.
    func removeSelected() {
        let photos = selectedPhotos
        guard !photos.isEmpty, !isRemoving else { return }
        isConfirming = false
        isRemoving = true
        let previous = result
        // Read now, not at the scan: a folder may have been added to the list since.
        let neverClean = NeverCleanList(folders: neverCleanFolders())

        Task {
            defer { finishRemoval() }
            var removed = Set<String>()
            var trashed: [TrashedItem] = []
            var lines: [String] = []
            // Photos removed or deleted since the scan: they leave the lists, and aren't failures.
            var gone = 0

            let selectedFiles = photos.compactMap { photo in photo.fileURL.map { (photo.id, $0) } }
            let protectedURLs = await neverClean.protected(among: selectedFiles.map(\.1))
            let protected = Set(selectedFiles.filter { protectedURLs.contains($0.1) }.map(\.0))
            var keptSome = !protected.isEmpty
            let files = selectedFiles.filter { !protected.contains($0.0) }
            if !files.isEmpty {
                let reviewed = Dictionary(photos.compactMap { photo -> (String, FileReviewIdentity)? in
                    guard let url = photo.fileURL, let identity = photo.identity else { return nil }
                    return (url.path, identity)
                }, uniquingKeysWith: { first, _ in first })
                let outcome = await fileActions.moveToTrash(paths: files.map(\.1.path), reviewed: reviewed)
                let missingFiles = outcome.errors.filter(\.isNotFound).count
                let failures = outcome.errors.filter { !$0.isNotFound }
                let failed = Set(failures.map(\.path))
                removed.formUnion(files.filter { !failed.contains($0.1.path) }.map(\.0))
                trashed = outcome.trashed
                gone += missingFiles
                keptSome = keptSome || !failures.isEmpty
                if !failures.isEmpty {
                    lines.append("Moved \(outcome.itemsRemoved) of \(files.count - missingFiles) photos to the Trash. Some couldn't be moved.")
                } else if outcome.itemsRemoved > 0 {
                    lines.append("Moved \(outcome.itemsRemoved) \(outcome.itemsRemoved == 1 ? "photo" : "photos") (\(ByteSize.string(outcome.bytesFreed))) to the Trash.")
                }
                if failures.contains(where: \.changedSinceScan) {
                    lines.append("Photos changed since the scan were kept. Check Photos again before removing them.")
                }
            }
            if !protected.isEmpty {
                let one = protected.count == 1
                lines.append("\(protected.count) \(one ? "photo is" : "photos are") in a Never Clean folder and \(one ? "was" : "were") kept.")
            }

            let library = photos.filter(\.isInLibrary)
            if !library.isEmpty {
                let identifiers = library.compactMap(\.libraryIdentifier)
                // Favourites at the scan were ticked on purpose; one made since stays.
                let scanFavourites = Set(library.filter(\.isFavorite).compactMap(\.libraryIdentifier))
                do {
                    let removal = try await self.library.delete(identifiers, scanFavourites: scanFavourites)
                    let left = removal.deleted.union(removal.missing)
                    removed.formUnion(library.filter { photo in
                        photo.libraryIdentifier.map { left.contains($0) } ?? false
                    }.map(\.id))
                    gone += removal.missing.count
                    let deleted = removal.deleted.count
                    if deleted > 0 {
                        lines.append("Moved \(deleted) \(deleted == 1 ? "photo" : "photos") to Recently Deleted in Photos, where they stay for 30 days.")
                    }
                    if !removal.kept.isEmpty {
                        let one = removal.kept.count == 1
                        lines.append("\(removal.kept.count) \(one ? "photo became a favourite" : "photos became favourites") since the scan and \(one ? "was" : "were") kept.")
                        keptSome = true
                    }
                } catch {
                    lines.append("Photos in your library weren't removed.")
                    keptSome = true
                }
            }
            if gone > 0 {
                lines.append("\(gone) \(gone == 1 ? "photo was" : "photos were") already gone.")
            }

            result.remove(removed)
            selectedIDs.subtract(removed)
            if !trashed.isEmpty {
                lastMove = (trashed, removed, previous)
            } else {
                // Nothing went to the Trash this time: the last removal can still be put back,
                // without bringing back what has left the lists since.
                lastMove?.removed.formUnion(removed)
            }
            message = lines.joined(separator: " ")
            messageIsWarning = keptSome
            if !files.isEmpty { onSpaceChanged() }
        }
    }

    // MARK: Put Back

    var canPutBack: Bool { lastMove != nil && !isRemoving }

    /// Moves the folder photos from the last removal back out of the Trash.
    func putBack() {
        guard !isRemoving, let lastMove else { return }
        isRemoving = true
        Task {
            defer { finishRemoval() }
            let outcome = await restorer.restore(lastMove.trashed)
            self.lastMove = nil
            let restored = Set(outcome.restored.map { "file:" + $0.original.path })
            var previous = lastMove.previous
            // Everything shown before the removal comes back, except what is still gone. A
            // group's kept shot left the list with its extras, and returns with them.
            previous.remove(lastMove.removed.subtracting(restored))
            previous.refreshRestoredIdentities(outcome.identities)
            result = previous
            message = outcome.failures.isEmpty
                ? "Put back \(outcome.restored.count) \(outcome.restored.count == 1 ? "photo" : "photos") from the Trash."
                : "Put back \(outcome.restored.count) of \(lastMove.trashed.count). \(outcome.failures[0])"
            messageIsWarning = !outcome.failures.isEmpty
            onSpaceChanged()
        }
    }

    private func finishRemoval() {
        isRemoving = false
        if resetWhenIdle { resetForNavigation() }
    }

    func openPhotosSettings() {
        desktop.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
    }
}
