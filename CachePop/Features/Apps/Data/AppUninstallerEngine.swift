import Foundation
import AppKit
import CoreServices

final class AppUninstallerEngine: ApplicationManaging, Sendable {
    private let home: URL
    private let appDirectories: [String]
    private let processes: any ProcessInspecting
    private let fileActions: any FileActionPerforming
    /// The Library folders' entries, kept from one app's search to the next while they don't change.
    private let listings = LibraryListings()

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, appDirectories: [String]? = nil,
         processes: any ProcessInspecting = LiveProcessInspector(), fileActions: (any FileActionPerforming)? = nil) {
        self.home = home
        self.appDirectories = appDirectories ?? ["/Applications", "/Applications/Utilities", home.appendingPathComponent("Applications").path]
        self.processes = processes
        self.fileActions = fileActions ?? FileActionService.shared
    }

    func scanApplications(onProgress: @escaping @MainActor @Sendable (Double) -> Void) async -> [ApplicationDetails] {
        onProgress(0)
        // Sizing apps walks their folders: on CachePop's own threads, not the ones readings use.
        let work = Task.detached(executorPreference: FolderWalkExecutor.shared, priority: .userInitiated) {
            let fileManager = FileManager.default

            // De-duplicate by path in case directories overlap.
            var seen = Set<String>()
            var paths: [String] = []
            for directory in self.appDirectories {
                guard !Task.isCancelled else { return [ApplicationDetails]() }
                guard let entries = try? fileManager.contentsOfDirectory(atPath: directory) else { continue }
                for entry in entries {
                    let fullPath = "\(directory)/\(entry)"
                    if entry.hasSuffix(".app") {
                        if seen.insert(fullPath).inserted { paths.append(fullPath) }
                    } else if fileManager.isDirectory(URL(fileURLWithPath: fullPath)) {
                        // One level of subfolders, as the app catalog reads them: "Setapp",
                        // "Adobe Photoshop 2026", "Chrome Apps".
                        let nested = (try? fileManager.contentsOfDirectory(atPath: fullPath)) ?? []
                        for name in nested where name.hasSuffix(".app") {
                            let nestedPath = "\(fullPath)/\(name)"
                            if seen.insert(nestedPath).inserted { paths.append(nestedPath) }
                        }
                    }
                }
            }

            // Sizing a bundle walks every file in it, so a few are measured at once: one huge
            // app (Xcode) no longer holds up all the others.
            let width = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount))
            let apps = await withTaskGroup(of: ApplicationDetails?.self, returning: [ApplicationDetails].self) { group in
                var next = 0
                func addNext() {
                    guard !Task.isCancelled, next < paths.count else { return }
                    let path = paths[next]
                    next += 1
                    group.addTask { self.extractAppDetails(at: path) }
                }
                for _ in 0..<width { addNext() }
                var found: [ApplicationDetails] = []
                var completed = 0
                for await app in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    if let app { found.append(app) }
                    completed += 1
                    await onProgress(Double(completed) / Double(max(paths.count, 1)))
                    addNext()
                }
                return found
            }
            if !Task.isCancelled { await onProgress(1) }

            // Order by footprint; ties by path, so the list keeps its order from scan to scan.
            return apps.sorted { $0.sizeBytes != $1.sizeBytes ? $0.sizeBytes > $1.sizeBytes : $0.path < $1.path }
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    /// Reads one app's details. Runs off the main thread; the pool frees the walk's file URLs
    /// and the full-size icon after each app instead of at the end of the whole scan.
    nonisolated private func extractAppDetails(at path: String) -> ApplicationDetails? {
        autoreleasepool { () -> ApplicationDetails? in
            guard !Task.isCancelled else { return nil }
            let url = URL(fileURLWithPath: path)
            // Read from the Info.plist: a `Bundle` for each app would be kept until CachePop quits.
            guard let infoDictionary = BundleInfoReader.info(at: url) else {
                return nil
            }

            let rawName = (infoDictionary["CFBundleDisplayName"] as? String) ??
                          (infoDictionary["CFBundleName"] as? String) ??
                          url.deletingPathExtension().lastPathComponent
            let name = ApplicationDetails.cleanName(rawName) ?? url.deletingPathExtension().lastPathComponent

            let bundleIdentifier = infoDictionary["CFBundleIdentifier"] as? String ?? ""
            let version = (infoDictionary["CFBundleShortVersionString"] as? String) ?? "Unknown"
            let sizeBytes = (try? FileActionService.calculateSize(at: url, isDirectory: true)) ?? 0
            guard !Task.isCancelled else { return nil }

            let lastUsedDate = Self.lastUsedDate(of: url)

            // FinderIcon loads a bounded, display-sized icon only when a row appears.

            return ApplicationDetails(
                id: path,
                name: name,
                path: path,
                bundleIdentifier: bundleIdentifier,
                version: version,
                sizeBytes: sizeBytes,
                lastUsedDate: lastUsedDate,
                addedDate: Self.addedDate(of: url)
            )
        }
    }

    /// Spotlight's "last opened" date, which is what Finder shows; nil when it has none or an
    /// implausible one. A bundle's access date is no substitute: it changes whenever anything
    /// reads the folder, so it would pass an app nobody opened off as used.
    nonisolated static func lastUsedDate(of url: URL) -> Date? {
        let earliestPlausible = Date(timeIntervalSince1970: 978_307_200) // 2001
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL),
              let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date,
              date > earliestPlausible else { return nil }
        return date
    }

    /// When the app arrived in its folder (Finder's "Date Added"), else when it was created.
    nonisolated static func addedDate(of url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
        return values?.addedToDirectoryDate ?? values?.creationDate
    }

    /// The app's files in ~/Library, measured. `installedBundleIDs` (lowercased) keeps files of
    /// other installed apps out, e.g. Chrome Canary's when uninstalling Chrome.
    func findRelatedFiles(for app: ApplicationDetails, installedBundleIDs: Set<String>? = nil,
                          priority: TaskPriority = .userInitiated) async -> [ApplicationRelatedFile] {
        let work = Task.detached(priority: priority) {
            guard !Task.isCancelled else { return [ApplicationRelatedFile]() }
            let others = (installedBundleIDs ?? LiveAppCatalog().installedBundleIDs())
                .subtracting([app.bundleIdentifier.lowercased()])
            let candidates = AppLeftovers.candidates(
                bundleID: app.bundleIdentifier, name: app.name,
                home: self.home, otherBundleIDs: others, listings: self.listings
            )
            return candidates.compactMap { candidate -> ApplicationRelatedFile? in
                guard !Task.isCancelled else { return nil }
                let size = DirectorySizer.size(of: candidate.url)
                return ApplicationRelatedFile(
                    id: candidate.url.path, path: candidate.url.path, sizeBytes: size.bytes,
                    category: candidate.category,
                    // Browser profiles and other apps' data can be closed to CachePop without
                    // Full Disk Access; say so rather than show 0 KB.
                    isReadable: !(size.hasUnreadableParts && size.bytes == 0),
                    isSharedWithAnotherApp: candidate.isSharedWithAnotherApp
                )
            }
            .sorted { $0.sizeBytes > $1.sizeBytes }
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    /// The kept Library listings go: they're made again by the next search.
    @MainActor
    func releaseCaches() { listings.removeAll() }

    @MainActor
    func isRunning(_ app: ApplicationDetails) -> Bool { app.isRunning }

    /// Quits the app if it's running, so its bundle can be trashed cleanly.
    /// Returns true once no running instance remains.
    @MainActor
    func quitIfRunning(_ app: ApplicationDetails) async -> Bool {
        // Only this copy: another one with the same identifier keeps running.
        let running = app.runningInstances
        guard !running.isEmpty else { return true }

        for instance in running {
            instance.terminate()
        }

        // Give the app a moment to shut down before reporting back.
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(300))
            if !app.isRunning {
                return true
            }
        }

        return !app.isRunning
    }

    /// Whether this account may move the bundle: it has to be able to change the bundle itself
    /// (a folder that moves is rewritten) and the folder it sits in. An app installed for all
    /// users belongs to the administrator and fails this. A bundle that has gone passes, so
    /// the move can report that instead.
    @MainActor
    func canMoveToTrash(_ app: ApplicationDetails) -> Bool {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: app.path) else { return true }
        let folder = URL(fileURLWithPath: app.path).deletingLastPathComponent().path
        return fileManager.isWritableFile(atPath: app.path) && fileManager.isWritableFile(atPath: folder)
    }

    /// A link is refused before anything else: the Trash would take the link and leave the app
    /// it points to installed, without the settings it still uses.
    @MainActor
    func moveRefusal(for app: ApplicationDetails) -> UninstallError? {
        if let target = Self.linkTarget(of: app.path) { return .isLink(app.name, target: target) }
        return canMoveToTrash(app) ? nil : .needsAdministrator(app.name)
    }

    /// What the bundle's own path points to when it is a symbolic link, else nil. Read afresh.
    nonisolated static func linkTarget(of path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true else { return nil }
        return url.resolvingSymlinksInPath().path
    }

    /// Whether any running program was started from inside the bundle: a helper, a background
    /// service, or a copy the system started again. App extensions (widgets, share and
    /// notification extensions) don't count: macOS starts and ends those itself, and they go
    /// when their app does. Read-only.
    nonisolated static func hasProcess(inside bundlePath: String, in snapshot: ProcessSnapshot) -> Bool {
        let resolved = URL(fileURLWithPath: bundlePath).resolvingSymlinksInPath().path
        let bundles = Set([bundlePath, resolved]).map { $0.lowercased() }
        func isInside(_ path: String) -> Bool {
            bundles.contains { bundle in
                guard path.hasPrefix(bundle + "/") else { return false }
                let inside = path.dropFirst(bundle.count)
                return !inside.contains(".appex/") && !inside.hasSuffix(".appex")
            }
        }
        // A command line starts with the program's own path.
        return snapshot.commandLines.contains { isInside($0.lowercased()) }
            || snapshot.runningAppPaths.values.contains { paths in paths.contains { isInside($0.lowercased()) } }
    }

    /// Throws while something still runs from inside the bundle. Helpers take a moment to go
    /// after their app quits, so this looks a few times before refusing. Nothing is stopped.
    private func refuseWhileBundleIsInUse(_ app: ApplicationDetails) async throws {
        let looks = 4
        for look in 1...looks {
            let snapshot = await processes.snapshot()
            guard snapshot.commandLinesAvailable else { throw UninstallError.runningCheckFailed(app.name) }
            guard Self.hasProcess(inside: app.path, in: snapshot) else { return }
            if look < looks { try? await Task.sleep(for: .milliseconds(300)) }
        }
        throw UninstallError.stillRunningInBackground(app.name)
    }

    /// Moves the app bundle and the chosen leftover files to the Trash.
    ///
    /// Nothing is permanently deleted — everything goes to the Trash so the user can restore it.
    /// The app goes first: if it can't be moved it's still installed and still needs its
    /// settings, so the leftovers are left alone and the error is thrown.
    func uninstall(
        app: ApplicationDetails,
        removing relatedFiles: [ApplicationRelatedFile]
    ) async throws -> UninstallResult {
        guard !app.isProtected else {
            throw UninstallError.appIsProtected(app.name)
        }

        if let refusal = moveRefusal(for: app) {
            throw refusal
        }

        guard !app.isRunning else {
            throw UninstallError.appIsRunning(app.name)
        }

        try await refuseWhileBundleIsInUse(app)

        let bundleResult = await fileActions.moveToTrash(paths: [app.path], reviewed: [:])
        if let error = bundleResult.errors.first {
            throw UninstallError.appNotMoved(app.name, detail: Self.detail(for: error))
        }

        let leftoverPaths = relatedFiles.map(\.path)
        let leftoverResult = await fileActions.moveToTrash(paths: leftoverPaths, reviewed: [:])

        // Quitting an app often tidies its own caches and saved state away: already gone
        // isn't a failure.
        let failedPaths = leftoverResult.errors
            .filter {
                if case .notFound = $0 { return false }
                return true
            }
            .map(\.path)
            .filter { !$0.isEmpty }

        return UninstallResult(
            app: app,
            bytesFreed: leftoverResult.bytesFreed + bundleResult.bytesFreed,
            filesRemoved: leftoverResult.itemsRemoved + bundleResult.itemsRemoved,
            failedPaths: failedPaths,
            trashed: bundleResult.trashed + leftoverResult.trashed
        )
    }

    /// What to do when the app itself didn't move. macOS asks for App Management before one app
    /// may move or delete another, and refuses without it.
    nonisolated static func detail(for error: FileActionError) -> String {
        switch error {
        case .failed(_, let message):
            message
        case .notFound:
            "It's no longer where it was. Scan again."
        case .permissionDenied:
            "Allow CachePop in System Settings › Privacy & Security › App Management, or drag it to the Trash in Finder."
        default:
            "Scan again, or drag it to the Trash in Finder."
        }
    }
}
