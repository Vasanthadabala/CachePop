import SwiftUI

/// Drives the core flow: scan → review → confirm → clean → see what was freed.
@Observable
@MainActor
final class CleanUpViewModel {
    enum Phase: Equatable {
        case start
        case scanning
        case review
        case cleaning
        case done
    }

    /// Set without `withAnimation`; the page animates it. Inside `withAnimation`, after other changes,
    /// SwiftUI could redraw the sidebar before the new phase was stored and leave its spinner running.
    private(set) var phase: Phase = .start
    private(set) var result: CleanupScanResult = .empty {
        didSet {
            savedSelections = nil
            wholeItems = [:]
            partItems = [:]
        }
    }
    /// Groups that have finished scanning, for the live scanning list.
    private(set) var finishedGroups: [CleanupGroupKind: CleanupGroup] = [:]
    /// How far a quick scan has got, from 0 to 1, for Smart Scan's ring.
    private(set) var scanProgress: Double = 0
    /// What the scan on screen looked at: every category, or only what a quick scan covers.
    private(set) var scope: CleanupScanScope = .everything

    /// Where Clean Up's own scan stands. Smart Scan's quick scan runs through this model but
    /// belongs to Smart Scan, so Clean Up's sidebar row and the menu bar don't show it.
    var ownPhase: Phase { scope == .quick ? .start : phase }

    private(set) var selectedIDs: Set<String> = [] {
        didSet { savedSelections = nil }
    }
    /// Remembered per item even while unticked, so switching Erase/Delete isn't lost.
    private(set) var chosenActionIDs: [String: String] = [:] {
        didSet { savedSelections = nil }
    }
    /// Missing means all entries when the parent is selected; an empty set selects none.
    private(set) var selectedEntryIDs: [String: Set<String>] = [:] {
        didSet {
            savedSelections = nil
            partItems = [:]
        }
    }
    /// `selections`, until something it depends on changes. The page reads it over a dozen times
    /// per tick, and with thousands of old logs ticked, building it each time took 100 ms.
    @ObservationIgnored private var savedSelections: [CleanupSelection]?
    /// What an item ticked whole comes to, by item and action ID, until the result changes. Every
    /// row, tile and the page's bar read it on each redraw, and an item can hold tens of
    /// thousands of entries, such as old logs.
    @ObservationIgnored private var wholeItems: [String: WholeItem] = [:]
    /// The same for an item ticked in part, until its ticks or the result change. Its row reads
    /// it three times a redraw, and its category's row and dialog, the page's bar and Smart
    /// Scan's tile once each: one tick in an item with tens of thousands of entries, such as old
    /// logs, went through all of them about ten times.
    @ObservationIgnored private var partItems: [String: WholeItem] = [:]

    private struct WholeItem {
        /// Each entry can be cleaned with the action.
        let supportsEveryEntry: Bool
        /// How many can.
        let count: Int
        /// The entries that can, together.
        let bytes: Int64
    }

    var isConfirming = false
    /// The category whose dialog is open.
    var openedGroup: CleanupGroupKind?

    private(set) var cleaningIndex = 0
    private(set) var cleaningTotal = 0
    private(set) var cleaningTitle = ""
    private(set) var report: CleanupReport?
    /// What happened when the user put Trash moves back, shown on the result screen.
    private(set) var putBackMessage: String?
    private(set) var isPuttingBack = false

    /// The user's Settings: re-download threshold, log age, Never Clean list.
    var settingsProvider: () -> CleanupSettings = { .standard }
    /// Called after a clean with its report: records history and refreshes free space.
    var onCleaned: (CleanupReport) -> Void = { _ in }
    /// Called when the user asks to always skip an item.
    var onAlwaysSkip: (CleanupItem) -> Void = { _ in }

    private let engine: any CleanupServicing
    private let restorer: any TrashRestoring
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The Settings the scan on screen was made with.
    @ObservationIgnored private var scannedSettings: CleanupSettings?
    @ObservationIgnored private var scanRevision = UUID()
    @ObservationIgnored private var resetWhenIdle = false
    @ObservationIgnored private var isRefreshingRunningApps = false
    /// An app opened or quit during a refresh, which may have missed it.
    @ObservationIgnored private var needsAnotherRefresh = false

    isolated deinit { task?.cancel() }

    init(engine: any CleanupServicing, restorer: any TrashRestoring) {
        self.engine = engine
        self.restorer = restorer
    }

    // MARK: Scan

    /// Scans every category.
    func scan() {
        scan(.everything)
    }

    /// Smart Scan's scan: app caches and logs only.
    func quickScan() {
        scan(.quick)
    }

    private func scan(_ scope: CleanupScanScope) {
        guard phase != .cleaning, !isPuttingBack else { return }
        self.scope = scope
        task?.cancel()
        let revision = UUID()
        scanRevision = revision
        finishedGroups = [:]
        scanProgress = 0
        result = .empty
        report = nil
        // A dialog left open (⌘R while it shows) must not reappear over the new results.
        isConfirming = false
        openedGroup = nil
        phase = .scanning

        var settings = settingsProvider()
        settings.scope = scope
        scannedSettings = settings
        task = Task { [weak self, engine] in
            let result = await engine.scan(settings: settings, onProgress: { [weak self] fraction in
                Task { @MainActor [weak self] in
                    guard let self, self.scanRevision == revision, self.phase == .scanning else { return }
                    self.scanProgress = max(self.scanProgress, fraction)
                }
            }) { [weak self] group in
                await MainActor.run { [weak self] in
                    // A stopped or replaced scan must not fill in the next one's list.
                    guard let self, self.scanRevision == revision, !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        self.finishedGroups[group.kind] = group
                    }
                }
            }
            guard let self, self.scanRevision == revision, !Task.isCancelled else { return }
            self.task = nil
            self.apply(result)
        }
    }

    func apply(_ result: CleanupScanResult) {
        self.result = result
        scanProgress = 1
        selectedIDs = Set(result.allItems.filter { $0.isRecommended && !$0.isBlocked }.map(\.id))
        chosenActionIDs = [:]
        selectedEntryIDs = [:]
        phase = .review
    }

    /// Call when Settings is left. A result found with another log age or re-download size would
    /// still clean by the old one (Smart Scan keeps it across sections), so it's dropped.
    func discardResultsIfSettingsChanged(_ settings: CleanupSettings) {
        guard phase == .review, let scanned = scannedSettings,
              scanned.logAge != settings.logAge || scanned.largeDownloadThreshold != settings.largeDownloadThreshold
        else { return }
        startOver()
    }

    func cancelScan() {
        guard phase == .scanning else { return }
        scanRevision = UUID()
        task?.cancel()
        task = nil
        phase = .start
    }

    func refreshRunningApps() async {
        guard phase == .review else { return }
        guard !isRefreshingRunningApps else {
            needsAnotherRefresh = true
            return
        }
        isRefreshingRunningApps = true
        defer { isRefreshingRunningApps = false }
        repeat {
            needsAnotherRefresh = false
            await refreshRunningAppsOnce()
        } while needsAnotherRefresh && phase == .review && !Task.isCancelled
    }

    private func refreshRunningAppsOnce() async {
        let revision = scanRevision
        let before = result
        let updated = await engine.refreshRunningApps(in: before)
        guard !Task.isCancelled, phase == .review, scanRevision == revision, result == before else { return }
        guard updated != result else { return }
        let blocked = Set(updated.allItems.filter(\.isBlocked).map(\.id))
        if !selectedIDs.isDisjoint(with: blocked) { isConfirming = false }
        selectedIDs.subtract(blocked)
        keepUnlockedEntriesUnticked(from: before, to: updated)
        result = updated
    }

    /// A browser that quits unlocks its entry in Browser caches. Like a row that unlocks, it
    /// stays unticked until it's ticked: an item ticked whole keeps the entries it had.
    private func keepUnlockedEntriesUnticked(from before: CleanupScanResult, to updated: CleanupScanResult) {
        // One that locks loses its tick, so it can't come back ticked when it unlocks.
        for item in updated.allItems where item.hasEntryLocks {
            guard let ids = selectedEntryIDs[item.id] else { continue }
            let kept = ids.subtracting(item.lockedEntries.map(\.id))
            guard kept.count != ids.count else { continue }
            selectedEntryIDs[item.id] = kept
            // Nothing in it is left to clean.
            if kept.isEmpty { selectedIDs.remove(item.id) }
        }
        for item in updated.allItems where item.hasEntryLocks && isSelected(item) && selectedEntryIDs[item.id] == nil {
            guard let old = before.allItems.first(where: { $0.id == item.id }) else { continue }
            let wasLocked = Set(old.lockedEntries.map(\.id))
            let unlocked = item.entries.filter { wasLocked.contains($0.id) && !$0.isBlocked }
            guard !unlocked.isEmpty else { continue }
            let unlockedIDs = Set(unlocked.map(\.id))
            selectedEntryIDs[item.id] = Set(item.entries.filter { !$0.isBlocked && !unlockedIDs.contains($0.id) }.map(\.id))
        }
        // An entry that locks while the confirmation is open changes what it lists.
        let newlyLocked = updated.allItems.contains { item in
            item.hasEntryLocks && isSelected(item)
                && item.lockedEntries.count > (before.allItems.first { $0.id == item.id }?.lockedEntries.count ?? 0)
        }
        if newlyLocked { isConfirming = false }
    }

    // MARK: Selection

    /// The categories with something in them, one row each.
    var listedGroups: [CleanupGroup] {
        result.groups.filter { !$0.items.isEmpty }
    }

    /// What the scan has to say about categories with nothing to list, such as Xcode not being
    /// installed.
    var unlistedNotes: [String] {
        result.groups.filter(\.items.isEmpty).flatMap(\.notes)
    }

    func isSelected(_ item: CleanupItem) -> Bool {
        selectedIDs.contains(item.id)
    }

    func setSelected(_ item: CleanupItem, _ selected: Bool) {
        guard phase == .review, scannedItem(item.id)?.isBlocked == false else { return }
        selectedEntryIDs.removeValue(forKey: item.id)
        if selected { selectedIDs.insert(item.id) } else { selectedIDs.remove(item.id) }
    }

    func selectionState(for item: CleanupItem) -> SelectionState {
        guard isSelected(item) else { return .off }
        let actionID = action(for: item).id
        guard let ids = selectedEntryIDs[item.id] else {
            return wholeItem(item, actionID: actionID).supportsEveryEntry ? .on : .mixed
        }
        // An item without entries of its own is its only entry. A locked entry can't be ticked.
        return partItem(item, ids: ids, actionID: actionID).count == max(item.entries.count - item.lockedEntries.count, 1) ? .on : .mixed
    }

    private func wholeItem(_ item: CleanupItem, actionID: String) -> WholeItem {
        let key = item.id + "\n" + actionID
        if let known = wholeItems[key] { return known }
        let whole = Self.measure(item, actionID: actionID) { _ in true }
        wholeItems[key] = whole
        return whole
    }

    /// What the entries in `ids`, the item's ticked ones, come to.
    private func partItem(_ item: CleanupItem, ids: Set<String>, actionID: String) -> WholeItem {
        let key = item.id + "\n" + actionID
        if let known = partItems[key] { return known }
        let part = Self.measure(item, actionID: actionID) { ids.contains($0.id) }
        partItems[key] = part
        return part
    }

    private static func measure(_ item: CleanupItem, actionID: String, including isChosen: (CleanupEntry) -> Bool) -> WholeItem {
        var supports = true
        var count = 0
        var bytes: Int64 = 0
        for entry in item.inspectionEntries where isChosen(entry) && !entry.isBlocked {
            if entry.operations[actionID] != nil {
                count += 1
                bytes += entry.sizeBytes ?? 0
            } else {
                supports = false
            }
        }
        return WholeItem(supportsEveryEntry: supports, count: count, bytes: bytes)
    }

    /// The item with this ID in the result, found without copying every item into one list.
    private func scannedItem(_ id: String) -> CleanupItem? {
        for group in result.groups {
            if let item = group.items.first(where: { $0.id == id }) { return item }
        }
        return nil
    }

    /// How many of the item's entries are selected.
    func selectedEntryCount(for item: CleanupItem) -> Int {
        guard isSelected(item) else { return 0 }
        let actionID = action(for: item).id
        guard let ids = selectedEntryIDs[item.id] else { return wholeItem(item, actionID: actionID).count }
        return partItem(item, ids: ids, actionID: actionID).count
    }

    /// The item's selected entries one by one, without copying them into a new list: an item can
    /// hold tens of thousands.
    private func forEachSelectedEntry(of item: CleanupItem, _ body: (CleanupEntry) -> Void) {
        guard isSelected(item) else { return }
        let ids = selectedEntryIDs[item.id]
        let actionID = action(for: item).id
        for entry in item.inspectionEntries where (ids?.contains(entry.id) ?? true) && !entry.isBlocked
            && entry.operations[actionID] != nil {
            body(entry)
        }
    }

    func toggle(_ item: CleanupItem) {
        setSelected(item, selectionState(for: item) != .on)
    }

    func isSelected(_ entry: CleanupEntry, in item: CleanupItem) -> Bool {
        !entry.isBlocked && isSelected(item) && (selectedEntryIDs[item.id]?.contains(entry.id) ?? true)
    }

    func setSelected(_ entry: CleanupEntry, in item: CleanupItem, _ selected: Bool) {
        guard phase == .review, let scanned = scannedItem(item.id), !scanned.isBlocked,
              scanned.inspectionEntries.contains(where: { $0.id == entry.id && !$0.isBlocked }),
              entry.operations[action(for: item).id] != nil else { return }
        // In one pass: unticking one entry of an item ticked whole otherwise copied all of its
        // entries, then their IDs, before hashing each.
        var ids = Set<String>(minimumCapacity: selectedEntryIDs[item.id]?.count ?? item.entries.count)
        forEachSelectedEntry(of: item) { ids.insert($0.id) }
        if selected { ids.insert(entry.id) } else { ids.remove(entry.id) }
        selectedEntryIDs[item.id] = ids
        if ids.isEmpty { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) }
    }

    func selectedBytes(for item: CleanupItem) -> Int64 {
        guard isSelected(item) else { return 0 }
        if item.entries.isEmpty { return item.sizeBytes }
        let actionID = action(for: item).id
        guard let ids = selectedEntryIDs[item.id] else { return wholeItem(item, actionID: actionID).bytes }
        return partItem(item, ids: ids, actionID: actionID).bytes
    }

    func action(for item: CleanupItem) -> CleanupAction {
        item.action(withID: chosenActionIDs[item.id])
    }

    func choose(_ action: CleanupAction, for item: CleanupItem) {
        chosenActionIDs[item.id] = action.id
    }

    func selectableItems(in group: CleanupGroup) -> [CleanupItem] {
        group.items.filter { !$0.isBlocked }
    }

    func setAll(in group: CleanupGroup, selected: Bool) {
        for item in selectableItems(in: group) {
            setSelected(item, selected)
        }
    }

    func selectionState(in group: CleanupGroup) -> SelectionState {
        let items = selectableItems(in: group)
        let selected = items.filter { selectedIDs.contains($0.id) }.count
        if selected == 0 { return .off }
        return selected == items.count && items.allSatisfy { selectionState(for: $0) == .on } ? .on : .mixed
    }

    func toggleAll(in group: CleanupGroup) {
        setAll(in: group, selected: selectionState(in: group) != .on)
    }

    func selectedCount(in group: CleanupGroup) -> Int {
        selectableItems(in: group).filter { selectedIDs.contains($0.id) }.count
    }

    func selectedBytes(in group: CleanupGroup) -> Int64 {
        selectableItems(in: group).reduce(0) { $0 + selectedBytes(for: $1) }
    }

    var selections: [CleanupSelection] {
        // Read even when the answer is saved, so the views that show it still follow them.
        _ = (result, selectedIDs, chosenActionIDs, selectedEntryIDs)
        if let savedSelections { return savedSelections }
        let selections = result.allItems
            .filter { selectedIDs.contains($0.id) && !$0.isBlocked }
            .flatMap { item in
                let actionID = action(for: item).id
                // Ticked whole, as most are: every entry, without hashing each one's ID twice.
                guard let ids = selectedEntryIDs[item.id] else { return item.scopedSelections(actionID: actionID) }
                return item.scopedSelections(entryIDs: ids, actionID: actionID)
            }
        savedSelections = selections
        return selections
    }

    var selectedBytes: Int64 {
        selections.reduce(0) { $0 + $1.item.sizeBytes }
    }

    /// What will actually free space now (Trash moves don't until the Trash is emptied).
    var selectedFreeingBytes: Int64 {
        selections.filter { $0.action.regeneration.freesSpaceNow }.reduce(0) { $0 + $1.item.sizeBytes }
    }

    var selectionHasUpperBound: Bool {
        selections.contains { $0.item.sizeIsUpperBound }
    }

    var selectionHasUnknownSizes: Bool {
        selections.contains { $0.item.entries.contains { $0.sizeBytes == nil } }
    }

    var selectionSummary: String {
        let count = selections.count
        guard count > 0 else { return "Nothing selected" }
        let size = selectionHasUnknownSizes && selectedBytes == 0 ? "Size unavailable" : "\(selectionHasUpperBound ? "up to " : "")\(ByteSize.string(selectedBytes))"
        return "\(count) \(count == 1 ? "item" : "items") · \(size)\(selectionHasUnknownSizes && selectedBytes > 0 ? " + unmeasured" : "")"
    }

    // MARK: Clean

    func requestClean() {
        guard !selections.isEmpty else { return }
        // ⇧⌘⌫ works while a category's dialog is open: the confirmation takes its place.
        openedGroup = nil
        isConfirming = true
    }

    func confirmClean() {
        // Only from review: a second Clean (double click, Return pressed twice while the sheet
        // closes) would start a second clean of the same items that Stop can't reach.
        guard phase == .review else { return }
        let selections = selections
        guard !selections.isEmpty else { return }
        isConfirming = false
        cleaningIndex = 0
        cleaningTotal = selections.count
        cleaningTitle = selections.first?.item.title ?? ""
        phase = .cleaning

        let neverClean = settingsProvider().neverClean
        task = Task { [engine] in
            let report = await engine.clean(selections, neverClean: neverClean) { index, item in
                await MainActor.run {
                    withAnimation(.linear(duration: 0.15)) {
                        self.cleaningIndex = index
                        self.cleaningTitle = item.title
                    }
                }
            }
            self.finishCleaning(report)
        }
    }

    func finishCleaning(_ report: CleanupReport) {
        task = nil
        self.report = report
        putBackMessage = nil
        onCleaned(report)
        phase = .done
        // In another section the result hasn't been seen yet, so it waits here with its
        // Put Back instead of being cleared. Leaving Clean Up after that clears it as usual.
        resetWhenIdle = false
    }

    // MARK: Never Clean

    /// Adds the item to the Never Clean list and takes it out of this review.
    func alwaysSkip(_ item: CleanupItem) {
        onAlwaysSkip(item)
        selectedIDs.remove(item.id)
        selectedEntryIDs.removeValue(forKey: item.id)
        withAnimation(AppTheme.Motion.standard) {
            for index in result.groups.indices {
                result.groups[index].items.removeAll { $0.id == item.id }
            }
            // Nothing is left to show in its dialog.
            if !listedGroups.contains(where: { $0.kind == openedGroup }) { openedGroup = nil }
        }
    }

    // MARK: Put Back

    var canPutBack: Bool {
        !isPuttingBack && putBackMessage == nil && !(report?.trashedItems.isEmpty ?? true)
    }

    /// Moves everything this clean sent to the Trash back where it was.
    func putBack() {
        guard canPutBack, let items = report?.trashedItems, !items.isEmpty else { return }
        isPuttingBack = true
        Task {
            defer {
                isPuttingBack = false
                if resetWhenIdle { resetForNavigation() }
            }
            let outcome = await restorer.restore(items)
            let count = outcome.restored.count
            if outcome.failures.isEmpty {
                putBackMessage = "Put back \(count) \(count == 1 ? "item" : "items") from the Trash."
            } else {
                putBackMessage = "Put back \(count) of \(items.count). \(outcome.failures[0])"
            }
        }
    }

    /// Stops after the item in progress; the rest are reported as skipped.
    func stopCleaning() {
        task?.cancel()
    }

    func startOver() {
        guard phase != .cleaning, !isPuttingBack else { return }
        scanRevision = UUID()
        task?.cancel()
        task = nil
        result = .empty
        finishedGroups = [:]
        report = nil
        putBackMessage = nil
        selectedIDs = []
        chosenActionIDs = [:]
        selectedEntryIDs = [:]
        openedGroup = nil
        isConfirming = false
        cleaningIndex = 0
        cleaningTotal = 0
        cleaningTitle = ""
        scope = .everything
        scannedSettings = nil
        phase = .start
    }

    /// Back on Clean Up while a clean or Put Back is still running: what it shows when it
    /// finishes stays on screen.
    func cancelPendingReset() {
        resetWhenIdle = false
    }

    /// A clean or restoration must finish before its report and recovery data are released.
    func resetForNavigation() {
        isConfirming = false
        openedGroup = nil
        guard phase != .cleaning, !isPuttingBack else {
            resetWhenIdle = true
            return
        }
        resetWhenIdle = false
        startOver()
    }

    var cleaningProgress: Double {
        guard cleaningTotal > 0 else { return 0 }
        return Double(cleaningIndex) / Double(cleaningTotal)
    }
}
