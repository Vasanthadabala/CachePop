import Foundation
import Observation

/// One section that finds files in the user's folders to review and move to the Trash. The app
/// has two: Large Files (`kind` `.largeFiles`) and Duplicates (`.duplicates`). They share
/// everything about ticking, checking and moving files, and each scans only for its own kind.
@Observable
@MainActor
final class LargeFilesViewModel {
    enum Phase { case start, scanning, results }

    /// Which section this is, and what its scan looks for.
    let kind: FileSearch

    /// Set without `withAnimation`; the page animates it. Inside `withAnimation`, after other changes,
    /// SwiftUI could redraw the sidebar before the new phase was stored and leave its spinner running.
    private(set) var phase: Phase = .start
    /// nil means the standard home folders.
    private(set) var chosenFolder: URL?
    private(set) var result: LargeFilesResult = .empty {
        didSet { updateTotals() }
    }
    private(set) var currentPath = ""
    private(set) var scanProgress: Double?
    var selectedIDs: Set<String> = [] {
        didSet { updateSelection() }
    }
    var isConfirming = false
    private(set) var isMoving = false
    var message: String?
    /// True when `message` says some ticked files stayed where they were.
    private(set) var messageIsWarning = false

    /// Filters for the large files list.
    var kindFilter: FileKind? {
        didSet { updateFilteredFiles() }
    }
    var ageFilter: FileAge = .any {
        didSet { updateFilteredFiles() }
    }
    /// The file Quick Look shows; nil when it's closed.
    var previewURL: URL?
    /// The row last clicked, which Space previews.
    var currentFileID: String?

    // What the page shows, worked out once when the results, filters or ticks change. Working it
    // out each time the page read it took up to 225 ms per tick with thousands of files.

    /// What was found, with a large file that's also an extra copy counted once, as a copy.
    private(set) var reviewBytes: Int64 = 0
    /// The duplicate sets of identical files, and below them the likely copies.
    private(set) var identicalSets: [DuplicateSet] = []
    private(set) var likelySets: [DuplicateSet] = []
    private(set) var largeFilesBytes: Int64 = 0
    private(set) var selection = Selection()
    private(set) var filteredLargeFiles: [FoundFile] = []
    /// Every file Quick Look can step through with the arrow keys.
    private(set) var previewableURLs: [URL] = []
    private var kindCounts: [FileKind: Int] = [:]
    @ObservationIgnored private var filesByID: [String: FoundFile] = [:]
    @ObservationIgnored private var extraCopyIDs: Set<String> = []
    @ObservationIgnored private var likelyCopyIDs: Set<String> = []
    @ObservationIgnored private var otherLargeFileIDs: Set<String> = []

    /// The ticked files that are still listed.
    struct Selection: Equatable {
        var count = 0
        var bytes: Int64 = 0
        /// True when a ticked file may share its storage with a copy, so less than `bytes` may
        /// come back.
        var bytesIsUpperBound = false
        var largeFilesBytes: Int64 = 0
        var extraCopiesBytes: Int64 = 0
        var likelyCopiesBytes: Int64 = 0
        /// Sets with every copy ticked, in either list. The confirmation says so before they go.
        var setsWithEveryCopyTicked = 0
    }

    /// The last move to the Trash, so it can be put back: where the files went, which rows
    /// left the lists, and the lists as they were.
    private(set) var lastMove: (trashed: [TrashedItem], moved: Set<String>, previous: LargeFilesResult)?

    /// Called after files are moved, so the app can refresh its free-space figure.
    var onSpaceChanged: () -> Void = {}
    /// Hands freed pages back to the system after a scan; `AppModel` wires it.
    var releaseUnusedMemory: () async -> Void = {}

    private let classifier: any FileClassifying
    private let scanner: any LargeFilesScanning
    private let fileActions: any FileActionPerforming
    private let restorer: any TrashRestoring
    private let desktop: any DesktopInteracting
    let home: URL
    private let settings: (any LargeFilePreferencesProviding)?
    private var task: Task<Void, Never>?
    @ObservationIgnored private var scanRevision = UUID()
    @ObservationIgnored private var resetWhenIdle = false

    init(home: URL, settings: (any LargeFilePreferencesProviding)?, scanner: any LargeFilesScanning, classifier: any FileClassifying,
         fileActions: any FileActionPerforming, restorer: any TrashRestoring, desktop: any DesktopInteracting,
         kind: FileSearch = .largeFiles) {
        self.kind = kind
        self.home = home
        self.settings = settings
        self.scanner = scanner
        self.classifier = classifier
        self.fileActions = fileActions
        self.restorer = restorer
        self.desktop = desktop
    }

    isolated deinit { task?.cancel() }

    /// Folders from Settings, or the standard home folders.
    private var defaultRoots: [URL] {
        let chosen = (settings?.largeFileFolders ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        // An unavailable custom folder must not silently widen the scan to personal folders.
        return chosen.isEmpty ? scanner.defaultRoots(home: home) : chosen
    }

    var thresholdBytes: Int64 { settings?.largeFileThreshold ?? LargeFilePolicy.defaultThreshold }

    /// "100 MB", for "Anything over 100 MB".
    var thresholdDescription: String {
        let megabytes = Int(thresholdBytes / 1_000_000)
        return megabytes >= 1000 ? "\(megabytes / 1000) GB" : "\(megabytes) MB"
    }

    var defaultScopeTitle: String {
        let folders = settings?.largeFileFolders ?? []
        guard let first = folders.first else { return "Home Folders" }
        return folders.count == 1 ? URL(fileURLWithPath: first).lastPathComponent : "\(folders.count) folders"
    }

    /// Where it looked, short enough for one line under the figure: the chosen folder, the one
    /// folder from Settings, how many there are, or the home folders. `scopeName` lists them.
    var scopeSummary: String {
        if let chosenFolder { return "“\(chosenFolder.lastPathComponent)”" }
        let folders = settings?.largeFileFolders ?? []
        guard !folders.isEmpty else { return "your home folders" }
        return folders.count == 1 ? URL(fileURLWithPath: folders[0]).lastPathComponent : "\(folders.count) folders"
    }

    var scopeName: String {
        if let chosenFolder { return "“\(chosenFolder.lastPathComponent)”" }
        let folders = settings?.largeFileFolders ?? []
        guard !folders.isEmpty else { return "Desktop, Documents, Downloads, Movies, Music, Pictures and Public" }
        return folders.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
    }

    /// Why a folder the user named shows nothing: it's on the Never Clean list, or inside a folder
    /// that is.
    var skippedFoldersNotice: String? {
        let skipped = result.skippedRoots
        guard let first = skipped.first else { return nil }
        return skipped.count == 1
            ? "Never Clean covers “\(first.lastPathComponent)”, so it wasn't checked."
            : "Never Clean covers \(skipped.count) of these folders, so they weren't checked."
    }

    var externalFoldersNotice: String? {
        let external = result.externalRoots
        guard let first = external.first else { return nil }
        return external.count == 1
            ? "“\(first.lastPathComponent)” is on another drive, so it wasn't checked. CachePop only looks through this Mac's internal drive."
            : "\(external.count) of these folders are on another drive, so they weren't checked. CachePop only looks through this Mac's internal drive."
    }

    func chooseFolder() {
        let message = kind == .duplicates ? "Choose a folder to look for duplicate files." : "Choose a folder to look for large files."
        if let url = desktop.chooseFolder(startingAt: chosenFolder ?? home, message: message) {
            chosenFolder = url
        }
    }

    /// Scans `folder` instead of the home folders, as if it were chosen from the folder menu.
    func use(_ folder: URL) { chosenFolder = folder }

    func useHomeFolders() {
        chosenFolder = nil
    }

    func scan() {
        // A move still running would land its results, and a Put Back of the old list, on top
        // of the new scan.
        guard !isMoving else { return }
        task?.cancel()
        scanRevision = UUID()
        let revision = scanRevision
        result = .empty
        previewURL = nil
        currentFileID = nil
        selectedIDs = []
        message = nil
        currentPath = ""
        scanProgress = kind == .duplicates ? 0 : nil
        lastMove = nil
        // A confirmation left open (⌘R while it shows) must not reappear over the new results.
        isConfirming = false
        let roots = chosenFolder.map { [$0] } ?? defaultRoots
        // Media the Music and TV apps manage is left alone, unless that is the folder chosen.
        let managedMedia = LargeFilePolicy.managedMediaFolders(home: home).filter { folder in
            !roots.contains { NeverCleanList(folders: [folder]).protects($0) }
        }
        let skipped = managedMedia + (settings?.neverCleanFolders ?? [])
        let threshold = thresholdBytes
        // Standard home folders on the Never Clean list were left out on purpose; folders the user
        // named are worth a word when they were left out.
        let namedRoots = chosenFolder != nil || !(settings?.largeFileFolders ?? []).isEmpty
        let finding = kind
        phase = .scanning

        task = Task { [weak self, scanner] in
            var result = await scanner.scanReportingProgress(roots: roots, threshold: threshold, skipping: skipped, finding: finding, report: { [weak self] update in
                Task { @MainActor [weak self] in
                    guard let self, self.scanRevision == revision, self.phase == .scanning else { return }
                    if self.kind == .duplicates {
                        if let fraction = update.fraction, fraction.isFinite {
                            let value = min(max(fraction, 0), 1)
                            guard value >= (self.scanProgress ?? 0) else { return }
                            self.scanProgress = value
                        }
                    } else {
                        self.scanProgress = update.fraction
                    }
                    self.currentPath = update.detail
                }
            })
            guard let self, !Task.isCancelled, self.scanRevision == revision else { return }
            if !namedRoots { result.skippedRoots = [] }
            self.result = result
            self.scanProgress = 1
            self.phase = .results
            // The walk's file lists and hash buffers are freed by now, but the allocator keeps
            // their pages resident until asked.
            await self.releaseUnusedMemory()
        }
    }

    func cancelScan() {
        scanRevision = UUID()
        task?.cancel()
        task = nil
        currentPath = ""
        scanProgress = nil
        phase = .start
    }

    func startOver() {
        guard !isMoving else { return }
        scanRevision = UUID()
        task?.cancel()
        task = nil
        result = .empty
        lastMove = nil
        previewURL = nil
        currentFileID = nil
        currentPath = ""
        scanProgress = nil
        selectedIDs = []
        message = nil
        isConfirming = false
        phase = .start
    }

    func resetForNavigation() {
        isConfirming = false
        guard !isMoving else {
            resetWhenIdle = true
            return
        }
        resetWhenIdle = false
        startOver()
        chosenFolder = nil
        kindFilter = nil
        ageFilter = .any
    }

    // MARK: Filters and preview

    private func updateFilteredFiles() {
        filteredLargeFiles = result.largeFiles.filter { file in
            (kindFilter == nil || classifier.kind(of: file.url) == kindFilter) && ageFilter.includes(file)
        }
        previewableURLs = (filteredLargeFiles + result.duplicates.flatMap(\.files)).map(\.url)
    }

    func count(of kind: FileKind) -> Int { kindCounts[kind] ?? 0 }

    private func updateTotals() {
        filesByID = Dictionary(allFiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        extraCopyIDs = Set(result.extraCopies.map(\.id))
        likelyCopyIDs = Set(result.likelyCopies.map(\.id))
        identicalSets = result.duplicates.filter(\.match.isIdentical)
        likelySets = result.duplicates.filter { !$0.match.isIdentical }
        let others = result.otherLargeFiles
        otherLargeFileIDs = Set(others.map(\.id))
        largeFilesBytes = others.reduce(0) { $0 + $1.size }
        reviewBytes = largeFilesBytes + result.duplicateExtraBytes
        kindCounts = result.largeFiles.reduce(into: [:]) { $0[classifier.kind(of: $1.url), default: 0] += 1 }
        updateFilteredFiles()
        updateSelection()
    }

    func preview(_ file: FoundFile) {
        currentFileID = file.id
        previewURL = file.url
    }

    /// Space: preview the row last clicked, or close the preview.
    func togglePreview() {
        if previewURL != nil {
            previewURL = nil
        } else if let id = currentFileID, let file = filesByID[id] {
            previewURL = file.url
        } else if let first = filteredLargeFiles.first ?? result.duplicates.first?.files.first {
            preview(first)
        }
    }

    // MARK: Selection

    private var allFiles: [FoundFile] {
        result.largeFiles + result.duplicates.flatMap(\.files)
    }

    var selectedFiles: [FoundFile] {
        var seen = Set<String>()
        return allFiles.filter { selectedIDs.contains($0.id) && seen.insert($0.id).inserted }
    }

    var selectedBytes: Int64 { selection.bytes }
    var selectedBytesIsUpperBound: Bool { selection.bytesIsUpperBound }

    private func updateSelection() {
        var updated = Selection()
        for id in selectedIDs {
            guard let file = filesByID[id] else { continue }
            updated.count += 1
            updated.bytes += file.size
            if file.sharesStorage { updated.bytesIsUpperBound = true }
            if extraCopyIDs.contains(id) {
                updated.extraCopiesBytes += file.size
            } else if likelyCopyIDs.contains(id) {
                updated.likelyCopiesBytes += file.size
            } else if otherLargeFileIDs.contains(id) {
                updated.largeFilesBytes += file.size
            }
        }
        if updated.count > 1 {
            updated.setsWithEveryCopyTicked = result.duplicates.count { allCopiesSelected($0) }
        }
        selection = updated
    }

    func toggle(_ file: FoundFile) {
        currentFileID = file.id
        if selectedIDs.contains(file.id) { selectedIDs.remove(file.id) } else { selectedIDs.insert(file.id) }
    }

    /// Ticks every copy except the newest in each set of identical files. Likely copies aren't
    /// the same bytes, so they're only ever ticked by hand.
    func selectExtraCopies() {
        // As one change, so the selection is added up once.
        selectedIDs.formUnion(extraCopyIDs)
    }

    /// True when every copy of a set is ticked — worth a warning, since nothing would remain.
    func allCopiesSelected(_ set: DuplicateSet) -> Bool {
        set.files.allSatisfy { selectedIDs.contains($0.id) }
    }

    var setsWithEveryCopyTicked: Int { selection.setsWithEveryCopyTicked }

    /// Ticked copies that must stay where they are: every unticked copy in their set has
    /// changed or gone since the scan, so they may be the last files with those contents.
    nonisolated static func copiesWithoutKeeper(in sets: [DuplicateSet], ticked: Set<String>) -> Set<String> {
        var held = Set<String>()
        for set in sets {
            let tickedCopies = set.files.filter { ticked.contains($0.id) }
            let kept = set.files.filter { !ticked.contains($0.id) }
            // With every copy ticked there is no copy to check, and the confirmation said so.
            guard !tickedCopies.isEmpty, !kept.isEmpty else { continue }
            let hasKeeper = kept.contains { file in file.identity.map { $0.matches(file.url) } ?? true }
            if !hasKeeper { held.formUnion(tickedCopies.map(\.id)) }
        }
        return held
    }

    /// The last checks before files move: which are in Never Clean folders, and which have no
    /// copy left to keep. They read the disk for every file, so not on the main actor.
    @concurrent
    private nonisolated static func keptFiles(
        of files: [FoundFile], duplicates: [DuplicateSet], neverClean: NeverCleanList
    ) async -> (protected: Set<String>, withoutKeeper: Set<String>) {
        let protectedURLs = await neverClean.protected(among: files.map(\.url))
        let protected = Set(files.filter { protectedURLs.contains($0.url) }.map(\.id))
        let withoutKeeper = copiesWithoutKeeper(in: duplicates, ticked: Set(files.map(\.id))).subtracting(protected)
        return (protected, withoutKeeper)
    }

    // MARK: Trash

    func moveSelectedToTrash() {
        let files = selectedFiles
        guard !files.isEmpty, !isMoving else { return }
        isConfirming = false
        isMoving = true

        let previous = result
        // Read now, not at the scan: a folder may have been added to the list since.
        let neverClean = NeverCleanList(folders: settings?.neverCleanFolders ?? [])
        Task {
            defer { finishMove() }
            let (protected, withoutKeeper) = await Self.keptFiles(of: files, duplicates: previous.duplicates,
                                                                  neverClean: neverClean)
            let moving = files.filter { !protected.contains($0.id) && !withoutKeeper.contains($0.id) }
            var lines: [String] = []
            var keptSome = !protected.isEmpty || !withoutKeeper.isEmpty

            if !moving.isEmpty {
                let reviewed = Dictionary(moving.compactMap { file in file.identity.map { (file.url.path, $0) } },
                                          uniquingKeysWith: { first, _ in first })
                let outcome = await fileActions.moveToTrash(paths: moving.map(\.url.path), reviewed: reviewed)
                // Files already gone since the scan leave the lists too; only real failures stay.
                let gone = outcome.errors.filter(\.isNotFound).count
                let failures = outcome.errors.filter { !$0.isNotFound }
                let moved = Set(moving.map(\.id)).subtracting(failures.map(\.path))
                if !outcome.trashed.isEmpty {
                    lastMove = (outcome.trashed, moved, previous)
                } else {
                    // Nothing went to the Trash this time: the last move can still be put back,
                    // without bringing back what has left the lists since.
                    lastMove?.moved.formUnion(moved)
                }
                keptSome = keptSome || !failures.isEmpty
                var remaining = result
                remaining.largeFiles.removeAll { moved.contains($0.id) }
                remaining.duplicates = remaining.duplicates.compactMap { set in
                    let files = set.files.filter { !moved.contains($0.id) }
                    return files.count > 1 ? DuplicateSet(id: set.id, files: files, match: set.match) : nil
                }
                result = remaining
                selectedIDs.subtract(moved)

                let tried = moving.count - gone
                if failures.contains(where: \.changedSinceScan) {
                    lines.append("Moved \(outcome.itemsRemoved) of \(tried) files. Files changed since the scan were kept. Scan again before removing them.")
                } else if !failures.isEmpty {
                    lines.append("Moved \(outcome.itemsRemoved) of \(tried) files to the Trash. Some couldn't be moved — they may be in use or protected.")
                } else if outcome.itemsRemoved > 0 {
                    lines.append("Moved \(outcome.itemsRemoved) \(outcome.itemsRemoved == 1 ? "file" : "files") (\(ByteSize.string(outcome.bytesFreed))) to the Trash. Empty the Trash to free the space.")
                }
                if gone > 0 {
                    lines.append("\(gone) \(gone == 1 ? "file was" : "files were") already gone.")
                }
            }
            if !withoutKeeper.isEmpty {
                let one = withoutKeeper.count == 1
                lines.append("\(withoutKeeper.count) \(one ? "file was" : "files were") kept because the copy to keep changed since the scan. Scan again before removing \(one ? "it" : "them").")
            }
            if !protected.isEmpty {
                let one = protected.count == 1
                lines.append("\(protected.count) \(one ? "file is" : "files are") in a Never Clean folder and \(one ? "was" : "were") kept.")
            }
            message = lines.joined(separator: " ")
            messageIsWarning = keptSome
            onSpaceChanged()
        }
    }

    // MARK: Put Back

    var canPutBack: Bool { lastMove != nil && !isMoving }

    /// Moves the files from the last Trash move back, and lists them again.
    func putBack() {
        guard !isMoving, let lastMove else { return }
        isMoving = true
        Task {
            defer { finishMove() }
            let outcome = await restorer.restore(lastMove.trashed)
            self.lastMove = nil
            let restored = Set(outcome.restored.map(\.original.path))
            // Rows that left with the move and did not come back.
            let lost = lastMove.moved.subtracting(restored)
            func refreshed(_ file: FoundFile) -> FoundFile {
                guard let identity = outcome.identities[file.url.path] else { return file }
                var updated = file
                updated.identity = identity
                return updated
            }
            // Show what was there before, minus anything that couldn't come back.
            var previous = lastMove.previous
            previous.largeFiles = previous.largeFiles.compactMap { lost.contains($0.id) ? nil : refreshed($0) }
            previous.duplicates = previous.duplicates.compactMap { set in
                let files = set.files.compactMap { lost.contains($0.id) ? nil : refreshed($0) }
                return files.count > 1 ? DuplicateSet(id: set.id, files: files, match: set.match) : nil
            }
            result = previous
            message = outcome.failures.isEmpty
                ? "Put back \(outcome.restored.count) \(outcome.restored.count == 1 ? "file" : "files") from the Trash."
                : "Put back \(outcome.restored.count) of \(lastMove.trashed.count). \(outcome.failures[0])"
            messageIsWarning = !outcome.failures.isEmpty
            onSpaceChanged()
        }
    }

    private func finishMove() {
        isMoving = false
        if resetWhenIdle { resetForNavigation() }
    }
}
