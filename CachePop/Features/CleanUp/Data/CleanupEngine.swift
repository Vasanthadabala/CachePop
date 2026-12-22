import Foundation

/// Scans for reclaimable space and removes only what the user confirmed.
///
/// Rules the engine enforces regardless of what the UI passes in:
/// - every path is re-checked by `PathSafety` immediately before it's touched;
/// - anything in use (booted simulator, running build, open app) is re-checked and skipped;
/// - freed space is measured from the volume, not summed from file sizes.
nonisolated struct CleanupEngine: CleanupServicing {
    let env: CleanupEnvironment

    init(env: CleanupEnvironment = .live) {
        self.env = env
    }

    // MARK: Scan

    /// Runs every scanner concurrently and reports each group as soon as it's ready.
    /// `settings` sets the re-download threshold, the log age and the Never Clean list.
    /// `@concurrent` so the work (and the Never Clean sizing) stays off the caller's actor.
    @concurrent
    func scan(
        settings: CleanupSettings = .standard,
        onGroup: @escaping @Sendable (CleanupGroup) async -> Void = { _ in }
    ) async -> CleanupScanResult {
        await scan(settings: settings, onProgress: { _ in }, onGroup: onGroup)
    }

    /// The same, saying how far a quick scan has got, from 0 to 1. A scan of everything runs
    /// its scanners side by side and reports each group as it's ready instead.
    @concurrent
    func scan(
        settings: CleanupSettings,
        onProgress: @escaping @Sendable (Double) -> Void,
        onGroup: @escaping @Sendable (CleanupGroup) async -> Void
    ) async -> CleanupScanResult {
        let reporter = ScanProgressReporter(onProgress)
        reporter.report(0.01)
        let processes = await env.processes.snapshot()
        let tools = await env.tools.locate()
        let context = ScanContext(env: env, processes: processes, tools: tools, settings: settings,
                                  progress: settings.scope == .quick ? reporter : nil)
        reporter.report(0.05)

        // The scanners walk folders without pausing, for minutes on a big disk. On Swift's own
        // threads, one per core, nine of them and a walk per project left none for the menu bar's
        // readings and the fan heat check, which stopped until a walk ended.
        return await withTaskExecutorPreference(FolderWalkExecutor.shared) {
            await scan(context, settings: settings, reporter: reporter, onGroup: onGroup)
        }
    }

    private func scan(_ context: ScanContext, settings: CleanupSettings, reporter: ScanProgressReporter,
                      onGroup: @escaping @Sendable (CleanupGroup) async -> Void) async -> CleanupScanResult {
        // A quick scan runs one scanner and keeps only what comes back by itself.
        if settings.scope == .quick {
            var scanned = GeneralScanner.scan(context)
            scanned.items = scanned.items.filter(settings.scope.includes)
            let tuned = RecommendationPolicy.apply(to: scanned, threshold: settings.largeDownloadThreshold)
            let group = CleanupEntryBuilder.populate(settings.neverClean.apply(to: tuned), neverClean: settings.neverClean)
            reporter.report(1)
            if !Task.isCancelled { await onGroup(group) }
            return CleanupScanResult(groups: [group])
        }

        var groups: [CleanupGroup] = []
        await withTaskGroup(of: CleanupGroup.self) { taskGroup in
            taskGroup.addTask { XcodeScanner.scan(context) }
            taskGroup.addTask {
                let apple = await SimulatorScanner.scan(context)
                return apple.appending(AndroidScanner.scan(context), sortRecommendedFirst: false)
            }
            taskGroup.addTask {
                async let caches = DeveloperCacheScanner.scan(context)
                async let docker = DockerScanner.scan(context)
                return await caches.appending(docker, sortRecommendedFirst: true)
            }
            taskGroup.addTask { await ProjectBuildScanner.scan(context) }
            taskGroup.addTask { AssistantHistoryScanner.scan(context) }
            taskGroup.addTask { DeviceFilesScanner.scan(context) }
            taskGroup.addTask { await LeftoversScanner.scan(context) }
            taskGroup.addTask { DownloadsScanner.scan(context) }
            taskGroup.addTask {
                async let snapshots = TimeMachineScanner.scan(context)
                return GeneralScanner.scan(context).appending(await snapshots, sortRecommendedFirst: true)
            }

            for await scanned in taskGroup {
                let tuned = RecommendationPolicy.apply(to: scanned, threshold: settings.largeDownloadThreshold)
                let group = CleanupEntryBuilder.populate(settings.neverClean.apply(to: tuned), neverClean: settings.neverClean)
                groups.append(group)
                // A cancelled scan's partial groups must not show up in the next scan's list.
                if !Task.isCancelled { await onGroup(group) }
            }
        }

        let order = CleanupGroupKind.allCases
        return CleanupScanResult(groups: groups.sorted {
            order.firstIndex(of: $0.kind)! < order.firstIndex(of: $1.kind)!
        })
    }

    /// Refresh only process-dependent availability; retain the exact scanned paths and sizes.
    @concurrent
    func refreshRunningApps(in result: CleanupScanResult) async -> CleanupScanResult {
        func follows(_ item: CleanupItem) -> Bool {
            !item.needsFullDiskAccess && (item.inUseCheck.followsOpenApps || item.hasEntryLocks)
        }
        guard result.allItems.contains(where: follows) else { return result }
        let processes = await env.processes.snapshot()
        var refreshed = result
        for group in refreshed.groups.indices {
            for index in refreshed.groups[group].items.indices {
                let item = refreshed.groups[group].items[index]
                guard follows(item) else { continue }
                if item.hasEntryLocks {
                    // Browser caches: each browser's entry locks and unlocks on its own.
                    EntryLocks.apply(to: &refreshed.groups[group].items[index], processes: processes)
                } else {
                    refreshed.groups[group].items[index].blockedReason = inUseReason(for: item.inUseCheck, processes: processes)
                }
            }
        }
        return refreshed
    }

    // MARK: Clean

    typealias Selection = CleanupSelection

    static let neverCleanReason = "It's on your Never Clean list."
    static let changedReason = "It changed since the scan, so it was kept."
    /// How old the list of open apps may be when a cache folder's app is checked again.
    static let ownerListAge: Duration = .seconds(1)

    /// Cleans the selections in order. `onProgress` receives the index about to run. Folders on
    /// the Never Clean list are skipped even if they were added after the scan.
    /// `@concurrent` so deleting and re-measuring never block the caller's actor.
    @concurrent
    func clean(
        _ selections: [Selection],
        neverClean: NeverCleanList = NeverCleanList(),
        onProgress: @escaping @Sendable (Int, CleanupItem) async -> Void = { _, _ in }
    ) async -> CleanupReport {
        let availableBefore = env.space.availableBytes()
        let tools = await env.tools.locate()

        var entries: [CleanupItemReport] = []
        for (index, chosen) in selections.enumerated() {
            if Task.isCancelled {
                entries.append(CleanupItemReport(item: chosen.item, action: chosen.action, outcome: .skipped(reason: "Cancelled.")))
                continue
            }

            await onProgress(index, chosen.item)

            // A browser opened since the scan keeps its caches; the other browsers' are cleaned.
            var selection = chosen
            if chosen.item.hasEntryLocks {
                let (rest, skipped) = await withoutEntriesInUse(chosen)
                entries += skipped
                guard let rest else { continue }
                selection = rest
            }

            // A clean may take minutes. Apps, builds and simulators can start after an
            // earlier item finished, so the safety check needs a fresh state for this item.
            // Only what its check reads, though: each list means running a tool or two.
            let check = selection.item.inUseCheck
            let processes = check.readsProcesses ? await processSnapshot() : ProcessSnapshot()
            let simulators = check.simulatorSets.isEmpty
                ? SimulatorStates()
                : await simulatorStates(for: check, tools: tools)

            if let reason = liveBlockReason(for: selection.item, processes: processes, simulators: simulators) {
                entries.append(CleanupItemReport(item: selection.item, action: selection.action, outcome: .skipped(reason: reason)))
            } else if neverClean.skips(selection.item) {
                entries.append(CleanupItemReport(item: selection.item, action: selection.action,
                                                 outcome: .skipped(reason: Self.neverCleanReason)))
            } else if selection.item.affectedFolders.contains(where: neverClean.covers) {
                // A tool can't be told to leave one folder alone, so it isn't run at all.
                entries.append(CleanupItemReport(item: selection.item, action: selection.action,
                                                 outcome: .skipped(reason: "It would change a folder on your Never Clean list.")))
            } else {
                let (outcome, trashed) = await perform(selection, processes: processes, neverClean: neverClean)
                var entry = CleanupItemReport(item: selection.item, action: selection.action, outcome: outcome, trashed: trashed)
                // Only part of the item reached the Trash: count what did, measured where it landed.
                if case .failed = outcome, !trashed.isEmpty {
                    entry.partlyTrashedBytes = await measured(trashed.map(\.trashed))
                }
                entries.append(entry)
            }
        }

        let availableAfter = await settledAvailableBytes(after: availableBefore)
        return CleanupReport(entries: entries, availableBefore: availableBefore, availableAfter: availableAfter)
    }

    /// APFS hands space back a moment after files go. Poll until the figure stops growing.
    func settledAvailableBytes(after before: Int64?) async -> Int64? {
        var latest = env.space.availableBytes()
        guard before != nil else { return latest }

        let deadline = Date().addingTimeInterval(env.settleTimeout)
        var stableReadings = 0
        while Date() < deadline, stableReadings < 2 {
            await pause(env.settleInterval)
            let reading = env.space.availableBytes()
            if let reading, let previous = latest, reading <= previous {
                stableReadings += 1
            } else {
                stableReadings = 0
            }
            latest = reading ?? latest
        }
        return latest
    }

    /// Sleeps even after Stop: the report still needs APFS to settle, and a cancelled
    /// `Task.sleep` returns at once, which would turn the loop above into a busy wait.
    private func pause(_ seconds: TimeInterval) async {
        await Task { _ = try? await Task.sleep(for: .seconds(seconds)) }.value
    }

    // MARK: In use

    /// The selection without the entries whose own check finds them in use now, and a skipped
    /// report for each of those. Nil when nothing is left to clean.
    private func withoutEntriesInUse(_ selection: Selection) async -> (Selection?, [CleanupItemReport]) {
        let processes = await processSnapshot()
        var skipped: [CleanupItemReport] = []
        var kept = Set<String>()
        for entry in selection.item.entries {
            guard entry.inUseCheck.followsOpenApps, let reason = inUseReason(for: entry.inUseCheck, processes: processes) else {
                kept.insert(entry.id)
                continue
            }
            // Its own name and ID: reports that shared the item's showed one of them twice, and
            // left out what was cleaned.
            skipped.append(CleanupItemReport(item: selection.item.item(for: entry, action: selection.action),
                                             action: selection.action, outcome: .skipped(reason: reason)))
        }
        guard !skipped.isEmpty else { return (selection, []) }
        return (selection.item.scopedSelections(entryIDs: kept, actionID: selection.action.id).first, skipped)
    }

    /// What's running now, read in its own task: Stop cancels the clean's task, and a cancelled
    /// read stops `ps`, which would make the item in progress look in use.
    private func processSnapshot() async -> ProcessSnapshot {
        await Task { [env] in await env.processes.snapshot() }.value
    }

    /// Which simulators are booted, read in its own task like `processSnapshot()`. Test clones and
    /// preview simulators are only listed when their folder exists: none can be booted otherwise.
    private func simulatorStates(for check: InUseCheck, tools: ToolPaths) async -> SimulatorStates {
        let home = env.home
        let sets = check.simulatorSets.filter { set in
            guard check == .anySimulator, let folder = SimulatorScanner.folder(of: set, home: home) else { return true }
            return FileManager.default.fileExists(atPath: folder.path)
        }
        return await Task { [env] in await SimulatorStates.load(sets, tools: tools, runner: env.commands) }.value
    }

    func liveBlockReason(for item: CleanupItem, processes: ProcessSnapshot, simulators: SimulatorStates) -> String? {
        if item.needsFullDiskAccess {
            return item.blockedReason ?? "CachePop needs Full Disk Access for this."
        }

        // When simctl couldn't say what's booted, assume something is rather than clean under it.
        let unchecked = "Couldn't check whether a simulator is running. Scan again in a moment."
        switch item.inUseCheck {
        case .simulator(let udid):
            if simulators.uncheckedSets.contains(.standard) { return unchecked }
            if simulators.booted.contains(udid) { return "This simulator is booted. Shut it down first." }
            // Offered because its runtime was gone. Installed since, it has its apps and data back.
            if item.parentID == SimulatorScanner.unavailableID, simulators.usable.contains(udid) {
                return "Its runtime is installed again, so this simulator was kept."
            }
            return nil
        case .simulatorSet(let set):
            if simulators.uncheckedSets.contains(set) { return unchecked }
            if simulators.bootedSets.contains(set) {
                return set == .testing ? "Tests are running on these clones." : "A SwiftUI preview is running."
            }
            return nil
        case .anySimulator:
            // Test clones and preview simulators share the caches too, so a set that couldn't be
            // listed may have one running.
            if !simulators.uncheckedSets.isEmpty { return unchecked }
            return simulators.booted.isEmpty && simulators.bootedSets.isEmpty
                ? nil
                : "A simulator is running. Shut it down, then clean."
        default:
            return inUseReason(for: item.inUseCheck, processes: processes)
        }
    }

    // MARK: Perform

    private func perform(
        _ selection: Selection,
        processes: ProcessSnapshot,
        neverClean: NeverCleanList
    ) async -> (CleanupOutcome, [TrashedItem]) {
        let item = selection.item
        // Looked up again for each item. Every path is still looked up just before it's removed.
        let neverClean = NeverCleanFolders(neverClean)

        switch selection.action.operation {
        case .delete(let urls):
            // Old logs and unedited attachments were picked for what they were at the scan.
            // One that has changed since is kept; one that has gone needs nothing.
            let stamps = item.allChangeStamps
            var changed = 0
            // On the Never Clean list since the scan: kept, and not counted as removed.
            var kept: [URL] = []
            var failures: [String] = []
            for url in urls {
                if neverClean.protects(url) {
                    kept.append(url)
                } else if let scanned = stamps[url.path], let current = FileStamp.read(url), current != scanned {
                    changed += 1
                } else {
                    failures += removeSkipping(neverClean, url)
                }
            }
            if !urls.isEmpty, changed + kept.count == urls.count {
                return (.skipped(reason: changed > 0 ? Self.changedReason : Self.neverCleanReason), [])
            }
            if changed > 0 {
                failures.append("Kept \(changed) \(changed == 1 ? "item" : "items") that changed since the scan.")
            }
            let keptBytes = kept.isEmpty ? 0 : await measured(kept)
            // Re-measuring is only needed to report a partial failure.
            if failures.isEmpty { return (.removed(bytes: max(item.sizeBytes - keptBytes, 0)), []) }
            let left = await measured(urls.filter { exists($0) && !neverClean.protects($0) })
            let keptInside = await measured(urls.flatMap(neverClean.protectedFolders(inside:)))
            let remaining = left - keptInside
            return (outcome(for: item, failures: failures, remaining: SizeInfo(bytes: max(remaining, 0)),
                            alreadyExcluded: keptBytes), [])

        case .deleteContents(let folders):
            var failures: [String] = []
            var skippedOpenApps: [String] = []
            var touched: [URL] = []
            // On the Never Clean list since the scan: kept, and not counted as removed.
            let kept = folders.filter(neverClean.protects)
            if !folders.isEmpty, kept.count == folders.count {
                return (.skipped(reason: Self.neverCleanReason), [])
            }

            // Each folder's app is checked before it's emptied, against a list of what's running
            // read again once it's over a second old. Reading it starts `ps` twice, and App caches
            // can hold hundreds of folders that take a moment each.
            var currentProcesses = processes
            var readAt = ContinuousClock.now
            for folder in folders where !kept.contains(folder) {
                if item.inUseCheck.checksCacheOwners, ContinuousClock.now - readAt > Self.ownerListAge {
                    currentProcesses = await processSnapshot()
                    readAt = .now
                }
                if item.inUseCheck.checksCacheOwners,
                   let owner = AppCacheOwnership.runningOwner(ofFolder: AppCacheOwnership.ownerFolderName(of: folder), processes: currentProcesses) {
                    skippedOpenApps.append(owner)
                    continue
                }
                // An unreadable folder (Full Disk Access revoked since the scan) would otherwise
                // list as empty and be reported as cleaned.
                guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
                    if exists(folder) { failures.append("\(folder.lastPathComponent) couldn't be read.") }
                    continue
                }
                touched.append(folder)
                for child in children {
                    failures += removeSkipping(neverClean, child)
                }
            }

            let keptBytes = kept.isEmpty ? 0 : await measured(kept)
            // Re-measuring (including kept Never Clean folders, which can be large) is only
            // needed to report a partial result.
            if failures.isEmpty, skippedOpenApps.isEmpty { return (.removed(bytes: max(item.sizeBytes - keptBytes, 0)), []) }
            let keptInside = await measured(touched.flatMap(neverClean.protectedFolders(inside:)))
            let left = await measured(touched)
            let remaining = SizeInfo(bytes: max(left - keptInside, 0))
            var skippedBytes: Int64 = 0
            if !skippedOpenApps.isEmpty {
                skippedBytes = await measured(folders.filter { !touched.contains($0) && !kept.contains($0) })
            }
            if !skippedOpenApps.isEmpty, failures.isEmpty {
                let removed = max(item.sizeBytes - keptBytes - skippedBytes - remaining.bytes, 0)
                return (.failed(message: "Skipped caches of apps opened since the scan: \(skippedOpenApps.sorted().joined(separator: ", ")).", removedBytes: removed), [])
            }
            return (outcome(for: item, failures: failures, remaining: remaining, alreadyExcluded: skippedBytes + keptBytes), [])

        case .moveToTrash(let urls):
            // Conversations nobody has continued were picked for what they were at the scan.
            // One that has changed since is in use again, so it's kept.
            let stamps = item.allChangeStamps
            var failures: [String] = []
            var trashed: [TrashedItem] = []
            var moved = 0
            var gone = 0
            var changed = 0
            var kept = 0
            for url in urls {
                // Offered because what it starts was gone. An app updated or put back since needs it.
                if item.id == BrokenLoginItemsScanner.itemID, exists(url), !BrokenLoginItemsScanner.isBroken(url) {
                    changed += 1
                    continue
                }
                // A folder can't be half moved, so anything holding a protected folder stays.
                if neverClean.covers(url) {
                    kept += 1
                    continue
                }
                // Deleted or moved by hand since the scan: nothing to move, and nothing wrong.
                if isGone(url) {
                    gone += 1
                    continue
                }
                if let scanned = stamps[url.path], let current = FileStamp.read(url), current != scanned {
                    changed += 1
                    continue
                }
                var appBuildBundleID: String?
                if case .appBuild(let bundleID, let path) = item.inUseCheck {
                    guard url.resolvingSymlinksInPath().path == path else {
                        failures.append("The app build's location changed. Scan again before cleaning it.")
                        continue
                    }
                    appBuildBundleID = bundleID
                }
                // Build output in a project folder passes only while it's still recognisable as that.
                if let violation = PathSafety.violation(for: url, mode: .trash, home: env.home, appBuildBundleID: appBuildBundleID,
                                                        isProjectBuild: item.inUseCheck.isProjectBuilds) {
                    failures.append(violation)
                    continue
                }
                do {
                    if let destination = try env.trash.moveToTrash(url) {
                        trashed.append(TrashedItem(original: url, trashed: destination))
                    }
                    moved += 1
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if changed + kept > 0, moved == 0, failures.isEmpty {
                return (.skipped(reason: changed > 0 ? Self.changedReason : Self.neverCleanReason), [])
            }
            if changed > 0 {
                failures.append("Kept \(changed) \(changed == 1 ? "item" : "items") that changed since the scan.")
            }
            // What did reach the Trash stays in `trashed` either way, so it can be put back.
            guard failures.isEmpty else { return (.failed(message: summary(failures), removedBytes: 0), trashed) }
            if gone == 0, kept == 0 { return (.movedToTrash(bytes: item.sizeBytes), trashed) }
            if moved == 0 { return (.skipped(reason: "It's no longer there."), []) }
            // The scanned size included what has gone or was kept, so count what was actually moved.
            let movedBytes = await measured(trashed.map(\.trashed))
            return (.movedToTrash(bytes: movedBytes), trashed)

        case .command(let command):
            do {
                // In its own task, so Stop lets the tool finish ("stops after the item in
                // progress") instead of killing it half way.
                let output = try await Task { [env] in try await env.commands.run(command, timeout: 900) }.value
                if output.succeeded { return (.removed(bytes: item.sizeBytes), []) }
                return (.failed(message: "\(command.displayString) failed: \(output.failureSummary)", removedBytes: 0), [])
            } catch CommandError.timedOut {
                return (.failed(message: "\(command.displayString) took too long and was stopped.", removedBytes: 0), [])
            } catch {
                return (.failed(message: "Couldn't run \(command.displayString): \(error.localizedDescription)", removedBytes: 0), [])
            }
        }
    }

    /// Removes `url`, except for folders on the Never Clean list: those are kept, and a folder
    /// holding one is emptied around it instead. Returns failure messages.
    private func removeSkipping(_ neverClean: NeverCleanFolders, _ url: URL) -> [String] {
        let relation = neverClean.relation(to: url)
        if relation.isProtected { return [] }
        guard !relation.inside.isEmpty else {
            return remove(url, mode: .delete).map { [$0] } ?? []
        }
        return FileManager.default.children(of: url).flatMap { removeSkipping(neverClean, $0) }
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// True only when nothing is at `url` any more, not even a broken link. Anything else,
    /// such as a folder that can't be read, is left for the move to report.
    private func isGone(_ url: URL) -> Bool {
        do {
            // Reads a link itself rather than what it points to.
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return false
        } catch {
            return (error as? CocoaError)?.code == .fileReadNoSuchFile
        }
    }

    /// Total size of `urls` now, for reporting a partial result. Measured in its own task:
    /// Stop cancels the clean's task, and `DirectorySizer` returns zero in a cancelled task,
    /// which would report the item in progress as fully removed.
    private func measured(_ urls: [URL]) async -> Int64 {
        await Task { DirectorySizer.size(ofAll: urls).bytes }.value
    }

    private func outcome(for item: CleanupItem, failures: [String], remaining: SizeInfo, alreadyExcluded: Int64 = 0) -> CleanupOutcome {
        if failures.isEmpty { return .removed(bytes: item.sizeBytes) }
        let removed = max(item.sizeBytes - alreadyExcluded - remaining.bytes, 0)
        return .failed(message: summary(failures), removedBytes: removed)
    }

    private func summary(_ failures: [String]) -> String {
        guard let first = failures.first else { return "" }
        return failures.count == 1 ? first : "\(first) (and \(failures.count - 1) more)"
    }

    /// Removes one file or folder permanently, after the safety check. Returns a failure
    /// message, or nil on success. Read-only folders (some package caches) are made writable
    /// and retried once.
    func remove(_ url: URL, mode: PathSafety.Mode) -> String? {
        if let violation = PathSafety.violation(for: url, mode: mode, home: env.home) {
            return violation
        }

        let fileManager = FileManager.default
        do {
            try fileManager.removeItem(at: url)
            return nil
        } catch {
            guard fileManager.fileExists(atPath: url.path) || isSymlink(url) else { return nil }
            makeWritable(url)
            do {
                try fileManager.removeItem(at: url)
                return nil
            } catch {
                return "\(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    private func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    /// Adds owner write permission to folders inside `url` (never following symlinks).
    private func makeWritable(_ url: URL) {
        let fileManager = FileManager.default
        guard fileManager.isDirectory(url), !isSymlink(url) else { return }
        try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) else { return }
        for case let child as URL in enumerator {
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isDirectory == true, values?.isSymbolicLink != true {
                try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: child.path)
            }
        }
    }
}

/// Which simulators are booted right now, across the standard, testing and preview sets.
nonisolated struct SimulatorStates: Sendable, Equatable {
    var booted: Set<String> = []
    var bootedSets: Set<SimulatorControl.DeviceSet> = []
    /// Sets simctl couldn't list, so whether anything in them is booted is unknown.
    var uncheckedSets: Set<SimulatorControl.DeviceSet> = []
    /// The Mac's own simulators that can be used: ones whose runtime is installed.
    var usable: Set<String> = []

    /// The state of `sets` only: listing each one means running `simctl`.
    static func load(_ sets: [SimulatorControl.DeviceSet], tools: ToolPaths,
                     runner: any CommandRunning) async -> SimulatorStates {
        guard let simctl = tools.simctl else {
            return SimulatorStates(uncheckedSets: Set(sets))
        }
        let control = SimulatorControl(simctl: simctl, runner: runner)
        var states = SimulatorStates()
        for set in sets {
            guard let devices = try? await control.devices(in: set) else {
                states.uncheckedSets.insert(set)
                continue
            }
            let booted = devices.filter(\.isBooted)
            if set == .standard {
                states.booted = Set(booted.map(\.udid))
                states.usable = Set(devices.filter(\.available).map(\.udid))
            } else if !booted.isEmpty {
                states.bootedSets.insert(set)
            }
        }
        return states
    }
}
