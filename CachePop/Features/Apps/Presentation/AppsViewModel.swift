import Foundation
import Observation

enum AppSortOrder: String, CaseIterable, Identifiable {
    case size
    case name
    case lastUsed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .size:     "Size"
        case .name:     "Name"
        case .lastUsed: "Last Used"
        }
    }
}

enum AppFilter: String, CaseIterable {
    case all
    case unused
    case large

    var title: String {
        switch self {
        case .all:    "All"
        case .unused: "Unused"
        case .large:  "Large"
        }
    }
}

@Observable
@MainActor
final class AppsViewModel {
    private let engine: any ApplicationManaging
    private let catalog: any AppCataloging
    private let restorer: any TrashRestoring

    init(engine: any ApplicationManaging, catalog: any AppCataloging, restorer: any TrashRestoring) {
        self.engine = engine
        self.catalog = catalog
        self.restorer = restorer
    }
    isolated deinit {
        scanTask?.cancel()
        relatedFilesTask?.cancel()
    }
    private(set) var applications: [ApplicationDetails] = []
    private(set) var isScanning = false
    private(set) var scanProgress: Double = 0
    private(set) var hasScanned = false

    var selectedAppID: String? {
        didSet {
            if !isScanning, let selectedAppID, selectedAppID != oldValue { loadRelatedFiles(for: selectedAppID) }
        }
    }
    private(set) var relatedFiles: [ApplicationRelatedFile] = []
    var selectedRelatedFileIDs = Set<String>()
    /// The selected app's files the Never Clean list keeps: listed, but never ticked or moved.
    private(set) var neverCleanFileIDs = Set<String>()
    private(set) var isLoadingRelatedFiles = false
    /// True during the second scan phase, while app data in the Library is being measured.
    private(set) var isMeasuringLibraries = false
    /// Library files found per app, so selecting an app doesn't search again.
    private var relatedFilesByApp: [String: [ApplicationRelatedFile]] = [:]
    /// Identifiers of every app macOS has in the usual folders, their subfolders and /System,
    /// including ones this list doesn't show, so leftovers never include their files.
    @ObservationIgnored private var catalogBundleIDs: Set<String> = []
    /// Listed apps macOS knows a second copy of somewhere else (a beta in Downloads, a copy on
    /// another disk). That copy uses the same Library files.
    private var appsWithCopyElsewhere: Set<String> = []

    var sortOrder: AppSortOrder = .size
    var filter: AppFilter = .all

    var isConfirming = false
    /// What the open confirmation lists. Exactly this is removed, whatever is ticked by then.
    private(set) var pendingUninstall: PendingUninstall?
    private(set) var isUninstalling = false
    var lastUninstallResult: UninstallResult?
    var errorMessage: String?
    private(set) var isPuttingBack = false
    /// Said once Put Back has brought everything back.
    var putBackMessage: String?

    var onSpaceChanged: () -> Void = {}
    /// The folders on the Never Clean list, read each time files are listed and again before
    /// they move.
    var neverCleanFolders: () -> [URL] = { [] }

    private var scanTask: Task<Void, Never>?
    private var relatedFilesTask: Task<Void, Never>?
    @ObservationIgnored private var activeScanID: UUID?
    @ObservationIgnored private var resetWhenIdle = false

    /// Apps of 1 GB or more count as "large": decimal, the way sizes are shown.
    private let largeAppThreshold: Int64 = 1_000_000_000

    /// Every app plus its Library files, as far as measured.
    var totalSizeBytes: Int64 { applications.reduce(0) { $0 + $1.totalSizeBytes } }

    var filteredApplications: [ApplicationDetails] {
        var result = applications

        switch filter {
        case .all: break
        case .unused: result = result.filter(\.isUnused)
        case .large: result = result.filter { $0.totalSizeBytes >= largeAppThreshold && !$0.isProtected }
        }

        switch sortOrder {
        case .size:
            result.sort { lhs, rhs in
                lhs.totalSizeBytes != rhs.totalSizeBytes ? lhs.totalSizeBytes > rhs.totalSizeBytes : lhs.path < rhs.path
            }
        case .name: result.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .lastUsed: result.sort { ($0.lastUsedDate ?? .distantPast) > ($1.lastUsedDate ?? .distantPast) }
        }
        return result
    }

    var selectedApp: ApplicationDetails? {
        applications.first { $0.id == selectedAppID }
    }

    var selectedRelatedFiles: [ApplicationRelatedFile] {
        relatedFiles.filter { selectedRelatedFileIDs.contains($0.id) }
    }

    /// The files that can be ticked: all but those the Never Clean list keeps.
    var selectableRelatedFiles: [ApplicationRelatedFile] {
        relatedFiles.filter { !neverCleanFileIDs.contains($0.id) }
    }

    /// Every file that can be ticked is ticked.
    var allRelatedFilesSelected: Bool {
        let selectable = selectableRelatedFiles
        return !selectable.isEmpty && selectable.allSatisfy { selectedRelatedFileIDs.contains($0.id) }
    }

    var relatedBytes: Int64 { relatedFiles.reduce(0) { $0 + $1.sizeBytes } }

    struct PendingUninstall {
        let app: ApplicationDetails
        let files: [ApplicationRelatedFile]
        var bytes: Int64 { app.sizeBytes + files.reduce(0) { $0 + $1.sizeBytes } }
    }

    /// Until an app's Library files are found, uninstalling would leave them all behind, with no
    /// way to list them again once the app is gone.
    var canRequestUninstall: Bool {
        selectedApp?.isProtected == false && !isUninstalling && !isPuttingBack && !isScanning && !isLoadingRelatedFiles
    }

    /// The bundle plus every ticked leftover.
    var pendingReclaimBytes: Int64 {
        (selectedApp?.sizeBytes ?? 0) + selectedRelatedFiles.reduce(0) { $0 + $1.sizeBytes }
    }

    func resetForNavigation() {
        scanTask?.cancel()
        relatedFilesTask?.cancel()
        scanTask = nil
        activeScanID = nil
        relatedFilesTask = nil
        isScanning = false
        scanProgress = 0
        isMeasuringLibraries = false
        isLoadingRelatedFiles = false
        isConfirming = false
        pendingUninstall = nil
        guard !isUninstalling, !isPuttingBack else {
            resetWhenIdle = true
            return
        }
        resetWhenIdle = false
        selectedAppID = nil
        applications = []
        relatedFiles = []
        selectedRelatedFileIDs = []
        neverCleanFileIDs = []
        relatedFilesByApp = [:]
        engine.releaseCaches()
        catalogBundleIDs = []
        appsWithCopyElsewhere = []
        hasScanned = false
        sortOrder = .size
        filter = .all
        lastUninstallResult = nil
        errorMessage = nil
        putBackMessage = nil
    }

    /// Back on Applications while an uninstall or Put Back still runs: the list and what it
    /// finishes with stay on screen. Restart the selected app's search if leaving stopped it.
    func cancelPendingReset() {
        guard resetWhenIdle else { return }
        resetWhenIdle = false
        if let selectedAppID, relatedFilesByApp[selectedAppID] == nil {
            loadRelatedFiles(for: selectedAppID)
        }
    }

    func scan() {
        guard !isScanning, !isUninstalling, !isPuttingBack else { return }
        isScanning = true
        scanProgress = 0
        scanTask?.cancel()
        relatedFilesTask?.cancel()
        let scanID = UUID()
        activeScanID = scanID
        isMeasuringLibraries = false
        isLoadingRelatedFiles = false
        // A confirmation left open (⌘R while it shows) must not act on the new list.
        isConfirming = false
        pendingUninstall = nil

        scanTask = Task { [weak self, engine, catalog] in
            async let catalogIDs = Self.readCatalog(catalog)
            let scanned = await engine.scanApplications { [weak self] fraction in
                guard !Task.isCancelled, fraction.isFinite else { return }
                // Bundle measurements occupy the first half; app data still has to be scanned.
                self?.publishScanProgress(min(max(fraction, 0), 1) * 0.5, for: scanID)
            }
            let identifiers = await catalogIDs
            guard !Task.isCancelled, self?.activeScanID == scanID else { return }

            self?.publishScanProgress(0.5, for: scanID)
            self?.isMeasuringLibraries = !scanned.isEmpty
            let installed = Self.installedBundleIDs(in: scanned, catalogIDs: identifiers)
            async let elsewhere = Self.copiesElsewhere(of: scanned, catalog: catalog)
            var apps = scanned
            var filesByApp: [String: [ApplicationRelatedFile]] = [:]
            for index in apps.indices {
                guard !Task.isCancelled, self?.activeScanID == scanID else { return }
                let app = apps[index]
                let files = await engine.findRelatedFiles(for: app, installedBundleIDs: installed, priority: .userInitiated)
                guard !Task.isCancelled, self?.activeScanID == scanID else { return }
                filesByApp[app.id] = files
                apps[index].librarySizeBytes = files.reduce(0) { $0 + $1.sizeBytes }
                let completed = Double(index + 1) / Double(apps.count)
                self?.publishScanProgress(0.5 + completed * 0.49, for: scanID)
            }

            let copies = await elsewhere
            guard let self, !Task.isCancelled, self.activeScanID == scanID else { return }
            self.catalogBundleIDs = identifiers
            self.appsWithCopyElsewhere = copies
            self.applications = apps
            self.relatedFilesByApp = filesByApp
            if self.selectedApp == nil {
                self.selectedAppID = self.filteredApplications.first?.id
            }
            if let app = self.selectedApp, let files = filesByApp[app.id] {
                self.show(files, for: app)
            } else {
                self.relatedFiles = []
                self.selectedRelatedFileIDs = []
                self.neverCleanFileIDs = []
            }
            self.scanProgress = 1
            self.hasScanned = true
            self.isMeasuringLibraries = false
            self.isScanning = false
            self.activeScanID = nil
            self.scanTask = nil
        }
    }

    private func publishScanProgress(_ value: Double, for scanID: UUID) {
        guard activeScanID == scanID, isScanning, value >= scanProgress,
              Self.changesShownPercent(from: scanProgress, to: value) else { return }
        scanProgress = value
    }

    /// Whether progress moving from `old` to `new` changes the whole percent the ring shows, so
    /// a scan of hundreds of apps redraws the page at most a hundred times.
    nonisolated static func changesShownPercent(from old: Double, to new: Double) -> Bool {
        Int(new * 100) != Int(old * 100)
    }

    @concurrent
    private nonisolated static func readCatalog(_ catalog: any AppCataloging) async -> Set<String> {
        catalog.installedBundleIDs()
    }

    /// The apps macOS has another copy of registered outside the Trash, by app id. Asked off
    /// the main actor: it is one system lookup per app.
    @concurrent
    private nonisolated static func copiesElsewhere(of apps: [ApplicationDetails], catalog: any AppCataloging) async -> Set<String> {
        var found = Set<String>()
        for app in apps where !app.bundleIdentifier.isEmpty {
            guard !Task.isCancelled else { break }
            let own = URL(fileURLWithPath: app.path).resolvingSymlinksInPath().path
            let hasOther = catalog.applicationURLs(bundleID: app.bundleIdentifier).contains { url in
                let path = url.resolvingSymlinksInPath().path
                // Not this bundle or anything inside it, and not a copy in a Trash. (The catalog
                // lists only copies that are still on disk.)
                return path != own && !path.hasPrefix(own + "/")
                    && !path.contains("/.Trash/") && !path.contains("/.Trashes/")
            }
            if hasOther { found.insert(app.id) }
        }
        return found
    }

    /// Every installed app's identifier, so one app's leftovers never include another's files.
    private var installedBundleIDs: Set<String> {
        Self.installedBundleIDs(in: applications, catalogIDs: catalogBundleIDs)
    }

    private static func installedBundleIDs(in apps: [ApplicationDetails], catalogIDs: Set<String>) -> Set<String> {
        Set(apps.map { $0.bundleIdentifier.lowercased() }.filter { !$0.isEmpty }).union(catalogIDs)
    }

    /// Another listed copy of the app (Xcode and Xcode-beta share an identifier), an app of the
    /// same name, or a copy macOS knows somewhere else uses the same Library files.
    private func hasAnotherCopy(_ app: ApplicationDetails) -> Bool {
        let id = app.bundleIdentifier.lowercased()
        let name = app.name.lowercased()
        return appsWithCopyElsewhere.contains(app.id) || applications.contains { other in
            other.id != app.id
                && ((!id.isEmpty && other.bundleIdentifier.lowercased() == id) || other.name.lowercased() == name)
        }
    }

    /// The selected app's Library files are shared with another copy, so they start unticked.
    var selectedAppHasAnotherCopy: Bool {
        selectedApp.map(hasAnotherCopy) ?? false
    }

    /// Some of the selected app's files are also another installed app's (every Firefox edition
    /// keeps its profiles in one folder), so those start unticked.
    var selectedAppSharesFiles: Bool {
        relatedFiles.contains(where: \.isSharedWithAnotherApp)
    }

    /// Leftovers are ticked by default — removing them is the point of a clean uninstall —
    /// unless another copy of the app, or another app, still uses them.
    private func defaultSelection(_ files: [ApplicationRelatedFile], for app: ApplicationDetails) -> Set<String> {
        hasAnotherCopy(app) ? [] : Set(files.filter { !$0.isSharedWithAnotherApp }.map(\.id))
    }

    /// Stores found Library files and the app's Library size.
    private func record(_ filesByApp: [String: [ApplicationRelatedFile]]) {
        for (appID, files) in filesByApp where applications.contains(where: { $0.id == appID }) {
            relatedFilesByApp[appID] = files
            if let index = applications.firstIndex(where: { $0.id == appID }) {
                applications[index].librarySizeBytes = files.reduce(0) { $0 + $1.sizeBytes }
            }
        }
    }

    /// Measurements stay on the app rows; only the selected app needs cached paths. The
    /// engine's kept Library listings go too.
    func releaseRelatedFileCache() {
        relatedFilesByApp = relatedFilesByApp.filter { $0.key == selectedAppID }
        engine.releaseCaches()
    }

    private func loadRelatedFiles(for appID: String) {
        guard let app = applications.first(where: { $0.id == appID }) else { return }

        relatedFilesTask?.cancel()

        // Already measured during the scan: show it straight away.
        if let cached = relatedFilesByApp[appID] {
            show(cached, for: app)
            return
        }

        relatedFiles = []
        selectedRelatedFileIDs = []
        neverCleanFileIDs = []
        isLoadingRelatedFiles = true

        let installed = installedBundleIDs
        relatedFilesTask = Task { [weak self, engine] in
            let files = await engine.findRelatedFiles(for: app, installedBundleIDs: installed, priority: .userInitiated)
            guard let self, !Task.isCancelled else { return }
            self.record([appID: files])
            guard self.selectedAppID == appID else { return }
            self.show(files, for: app)
        }
    }

    /// Puts an app's Library files on screen, ticked as they start. Files the Never Clean list
    /// keeps are listed but never ticked.
    private func show(_ files: [ApplicationRelatedFile], for app: ApplicationDetails) {
        relatedFiles = files
        neverCleanFileIDs = keptByNeverClean(files)
        selectedRelatedFileIDs = defaultSelection(files, for: app).subtracting(neverCleanFileIDs)
        isLoadingRelatedFiles = false
    }

    /// The files the Never Clean list keeps, by id. Read from the list as it is now.
    private func keptByNeverClean(_ files: [ApplicationRelatedFile]) -> Set<String> {
        let kept = NeverCleanList(folders: neverCleanFolders()).keeps(files.map(\.path))
        return Set(files.filter { kept.contains($0.path) }.map(\.id))
    }

    func toggleRelatedFile(_ file: ApplicationRelatedFile) {
        if selectedRelatedFileIDs.contains(file.id) {
            selectedRelatedFileIDs.remove(file.id)
        } else if !neverCleanFileIDs.contains(file.id) {
            selectedRelatedFileIDs.insert(file.id)
        }
    }

    func toggleAllRelatedFiles() {
        selectedRelatedFileIDs = allRelatedFilesSelected ? [] : Set(selectableRelatedFiles.map(\.id))
    }

    func requestUninstall() {
        guard let app = selectedApp, canRequestUninstall else { return }
        errorMessage = nil
        pendingUninstall = nil
        guard canMove(app) else { return }
        pendingUninstall = PendingUninstall(app: app, files: selectedRelatedFiles)
        isConfirming = true
    }

    /// An app that can't be moved (this account may not, or it's only a link to the app) is left
    /// alone: not quit, none of its files touched. Says why and returns false.
    private func canMove(_ app: ApplicationDetails) -> Bool {
        guard let refusal = engine.moveRefusal(for: app) else { return true }
        errorMessage = refusal.localizedDescription
        return false
    }

    func isRunning(_ app: ApplicationDetails) -> Bool { engine.isRunning(app) }

    /// Removes what the confirmation listed. Without one, there's nothing to remove.
    func confirmUninstall() {
        guard let pending = pendingUninstall, !isUninstalling, !isPuttingBack, !isScanning else { return }
        let app = pending.app
        pendingUninstall = nil
        isConfirming = false
        errorMessage = nil
        // A new uninstall replaces what the last one said, and its Put Back.
        lastUninstallResult = nil
        putBackMessage = nil
        // Checked before the app is quit: quitting one that then can't be moved helps nobody.
        guard canMove(app) else { return }
        isUninstalling = true
        // The Never Clean list is checked again right before anything moves.
        let kept = keptByNeverClean(pending.files)
        let leftovers = pending.files.filter { !kept.contains($0.id) }

        Task {
            defer {
                isUninstalling = false
                if resetWhenIdle { resetForNavigation() }
            }
            if engine.isRunning(app) {
                let quit = await engine.quitIfRunning(app)
                guard quit else {
                    errorMessage = "\(app.name) is still running and couldn't be quit. Quit it, then try again."
                    return
                }
            }

            do {
                let result = try await engine.uninstall(app: app, removing: leftovers)
                lastUninstallResult = result
                applications.removeAll { $0.id == app.id }
                relatedFilesByApp[app.id] = nil
                appsWithCopyElsewhere.remove(app.id)
                if !result.failedPaths.isEmpty {
                    errorMessage = "\(result.failedPaths.count) item(s) couldn't be moved to the Trash. Full Disk Access lets CachePop remove everything."
                }
                // Before another copy's files are shown: it may now be the only copy.
                let copies = await refreshCopies(of: app)
                // Move on from the removed app, but keep another app picked while it was removed.
                if selectedAppID == app.id || selectedApp == nil {
                    selectedAppID = filteredApplications.first?.id
                } else if let selectedAppID, copies.contains(selectedAppID) {
                    loadRelatedFiles(for: selectedAppID)
                }
                onSpaceChanged()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Other copies of a removed app (the same identifier or name) may now be the only one, and
    /// their Library lists may name files that just went to the Trash. Forgets those lists and
    /// asks macOS again which of them still has a copy elsewhere. Returns their ids.
    private func refreshCopies(of removed: ApplicationDetails) async -> Set<String> {
        let id = removed.bundleIdentifier.lowercased()
        let name = removed.name.lowercased()
        let copies = applications.filter { other in
            (!id.isEmpty && other.bundleIdentifier.lowercased() == id) || other.name.lowercased() == name
        }
        guard !copies.isEmpty else { return [] }
        let ids = Set(copies.map(\.id))
        for copy in ids { relatedFilesByApp[copy] = nil }
        let elsewhere = await Self.copiesElsewhere(of: copies, catalog: catalog)
        appsWithCopyElsewhere.subtract(ids)
        appsWithCopyElsewhere.formUnion(elsewhere)
        return ids
    }

    // MARK: Put Back

    /// The last uninstall can be undone while nothing else is moving.
    var canPutBack: Bool {
        !isPuttingBack && !isUninstalling && !isScanning && !(lastUninstallResult?.trashed.isEmpty ?? true)
    }

    /// Moves what the last uninstall sent to the Trash back where it was, and lists the app again.
    func putBack() {
        guard canPutBack, let result = lastUninstallResult else { return }
        isPuttingBack = true
        errorMessage = nil
        putBackMessage = nil

        Task {
            defer {
                isPuttingBack = false
                if resetWhenIdle { resetForNavigation() }
            }
            let outcome = await restorer.restore(result.trashed)
            lastUninstallResult = nil
            let app = result.app
            if outcome.restored.contains(where: { $0.original.path == app.path }),
               !applications.contains(where: { $0.id == app.id }) {
                var restored = app
                // Measured again with its files, which may not all have come back.
                restored.librarySizeBytes = nil
                applications.append(restored)
                relatedFilesByApp[app.id] = nil
                _ = await refreshCopies(of: restored)
                if selectedAppID == app.id {
                    loadRelatedFiles(for: app.id)
                } else {
                    selectedAppID = app.id
                }
            }
            if outcome.failures.isEmpty {
                putBackMessage = "Put back \(app.name) and its files."
            } else {
                errorMessage = "Put back \(outcome.restored.count) of \(result.trashed.count). \(outcome.failures[0])"
            }
            onSpaceChanged()
        }
    }
}
