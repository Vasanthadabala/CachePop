import Foundation
import Observation
import Synchronization
import SwiftUI

/// Drives Disk Usage: the whole-disk overview, then any folder the user opens.
@Observable
@MainActor
final class DiskUsageViewModel {
    enum Phase { case start, measuring, ready }

    /// Set without `withAnimation`; the page animates it. Inside `withAnimation`, after other changes,
    /// SwiftUI could redraw the sidebar before the new phase was stored and leave its spinner running.
    private(set) var phase: Phase = .start
    /// The folders opened so far; empty means the overview.
    private(set) var path: [URL] = [] {
        didSet { showListings() }
    }
    /// Measured contents, by folder path. The page reads `currentEntries` and `overviewEntries`,
    /// so a folder measuring out of sight doesn't redraw the one on screen, or the sidebar.
    private(set) var listings: [String: [UsageEntry]] = [:] {
        didSet { showListings() }
    }
    /// The folder on screen, largest first: sorted when its listing changes, not on each read.
    private(set) var currentEntries: [UsageEntry] = []
    /// The overview's listing: home folder contents plus Applications.
    private(set) var overviewEntries: [UsageEntry] = []
    /// The listing `currentEntries` was sorted from.
    @ObservationIgnored private var shownListing: [UsageEntry] = []
    /// Folders still being measured.
    private(set) var measuringFolders: Set<String> = []

    private let measurer: any DiskUsageMeasuring
    let home: URL
    let applications: URL
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    /// Listings of folders left behind are kept, so going back to one is instant, up to this many
    /// rows in all (a few MB). Past it the least recently shown go, and are measured again if
    /// opened. The overview, the folders in the path and folders being measured always stay.
    @ObservationIgnored var keptRowBudget = 20_000
    /// Listed folders, least recently shown first.
    @ObservationIgnored private var shownKeys: [String] = []

    init(home: URL, applications: URL, measurer: any DiskUsageMeasuring) {
        self.measurer = measurer
        self.home = home
        self.applications = applications
    }

    isolated deinit { tasks.values.forEach { $0.cancel() } }

    /// Key for the overview listing (home folder contents plus Applications).
    static let overviewKey = "overview"

    var currentKey: String { path.last?.path ?? Self.overviewKey }
    var isMeasuringCurrent: Bool { measuringFolders.contains(currentKey) }

    var applicationsBytes: Int64 { overviewEntries.first { $0.url == applications }?.bytes ?? 0 }
    var homeBytes: Int64 { overviewEntries.filter { $0.url != applications }.reduce(0) { $0 + ($1.bytes ?? 0) } }
    var hasUnreadableParts: Bool { currentEntries.contains(where: \.hasUnreadableParts) }

    /// Copies what the page shows out of `listings` when it changed. A listing that didn't change
    /// is the same array, which compares equal at once.
    private func showListings() {
        let overview = listings[Self.overviewKey] ?? []
        if overview != overviewEntries { overviewEntries = overview }
        let current = listings[currentKey] ?? []
        guard current != shownListing else { return }
        shownListing = current
        currentEntries = current.sorted { ($0.bytes ?? -1) > ($1.bytes ?? -1) }
    }

    // MARK: Actions

    func start() {
        phase = .measuring
        measure(home, key: Self.overviewKey, adding: [UsageEntry(url: applications, isDirectory: true)])
    }

    func rescan() {
        cancel()
        listings = [:]
        shownKeys = []
        path = []
        start()
    }

    /// Measures the folder shown again, staying in it; on the overview, measures everything again.
    /// The folders above it in the path include it, so they're measured again when shown. The
    /// overview keeps its figures until it is measured again.
    func remeasureCurrent() {
        guard let folder = path.last else {
            rescan()
            return
        }
        for url in path {
            tasks[url.path]?.cancel()
            tasks[url.path] = nil
            measuringFolders.remove(url.path)
            listings[url.path] = nil
        }
        measure(folder, key: folder.path)
    }

    func open(_ entry: UsageEntry) {
        guard entry.isDirectory else { return }
        withAnimation(AppTheme.Motion.quick) { path.append(entry.url) }
        if listings[entry.url.path] == nil {
            measure(entry.url, key: entry.url.path)
        }
        noteShown(entry.url.path)
    }

    /// Goes back to the overview (`index` nil) or to the folder at `index` in the path.
    func goBack(to index: Int?) {
        let kept = index.map { Array(path.prefix($0 + 1)) } ?? []
        // Folders left before they finished stop measuring (four tree walks each, competing with
        // the folder now shown) and are measured afresh if opened again.
        for url in path.dropFirst(kept.count) where measuringFolders.contains(url.path) {
            tasks[url.path]?.cancel()
            tasks[url.path] = nil
            measuringFolders.remove(url.path)
            listings[url.path] = nil
        }
        withAnimation(AppTheme.Motion.quick) { path = kept }
        // A listing released to save memory while its folder was still in the path is measured
        // again, instead of showing that folder as empty.
        if let shown = kept.last, listings[shown.path] == nil, !measuringFolders.contains(shown.path) {
            measure(shown, key: shown.path)
        }
        noteShown(currentKey)
    }

    func cancel() {
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        measuringFolders = []
    }

    func resetForNavigation() {
        cancel()
        listings = [:]
        shownKeys = []
        path = []
        phase = .start
    }

    /// Older drill-down listings are rebuildable. Keep the current view, overview
    /// and work in progress so background trimming never discards a measurement.
    func releaseInactiveListings() {
        let retained = measuringFolders.union([Self.overviewKey, currentKey])
        listings = listings.filter { retained.contains($0.key) }
    }

    private func noteShown(_ key: String) {
        shownKeys.removeAll { $0 == key }
        shownKeys.append(key)
        trimLeftListings()
    }

    /// Keeps the listings of folders left behind within `keptRowBudget`, most recently shown first.
    /// Without a limit, every folder opened stayed in memory until the window closed.
    private func trimLeftListings() {
        let active = measuringFolders.union(path.map(\.path)).union([Self.overviewKey])
        var rows = 0
        for key in shownKeys.reversed() where !active.contains(key) {
            guard let count = listings[key]?.count else { continue }
            rows += count
            if rows > keptRowBudget { listings[key] = nil }
        }
        shownKeys.removeAll { listings[$0] == nil }
    }

    /// Lists `folder` (after `extra`) and measures every entry, both off the main actor.
    private func measure(_ folder: URL, key: String, adding extra: [UsageEntry] = []) {
        guard tasks[key] == nil else { return }
        listings[key] = extra
        measuringFolders.insert(key)
        tasks[key] = Task { [weak self, measurer] in
            let entries = await measurer.entries(in: folder, adding: extra)
            guard !Task.isCancelled else { return }
            self?.listings[key] = entries
            let pending = PendingSizes(entries)
            await withTaskCancellationHandler {
                await measurer.measure(entries) { [weak self] measured in
                    // Off the main actor, once per entry. Sizes that arrive between updates are
                    // shown soon after, rather than waiting for the next folder to finish, which
                    // can take minutes; nothing wakes the main actor until there's one to show.
                    guard let delay = pending.add(measured) else { return }
                    Task { @MainActor [weak self] in
                        if delay > .zero { try? await Task.sleep(for: delay) }
                        self?.apply(pending, to: key)
                    }
                }
            } onCancel: {
                // A cancelled pass (Measure Again) must not write into the new listing.
                pending.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            self.apply(pending, to: key)
            self.measuringFolders.remove(key)
            self.tasks[key] = nil
            if key == Self.overviewKey { self.phase = .ready }
        }
    }

    /// Writes the sizes measured since the last update into the listing, as one change.
    private func apply(_ pending: PendingSizes, to key: String) {
        let measured = pending.take()
        guard !measured.isEmpty, var listing = listings[key] else { return }
        for entry in measured {
            guard let index = pending.positions[entry.id], listing.indices.contains(index),
                  listing[index].id == entry.id else { continue }
            listing[index] = entry
        }
        withAnimation(AppTheme.Motion.standard) { listings[key] = listing }
    }
}


/// Sizes measured but not shown yet. Updating per entry copied, re-sorted and redrew a folder's
/// whole list once for each of its items; batching updates it a few times a second instead.
///
/// Filled off the main actor as entries are measured. `add` asks for one update at a time, so
/// the main actor hears of a batch when it's due, and not at all while nothing is measured: it
/// used to check 6.7 times a second for as long as a folder was measuring.
nonisolated final class PendingSizes: Sendable {
    /// Where each entry sits in the listing.
    let positions: [String: Int]
    private let state = Mutex(State())

    nonisolated private struct State {
        var measured: [UsageEntry] = []
        var lastTaken = ContinuousClock.now
        /// An update has been asked for and hasn't taken the batch yet.
        var isUpdateDue = false
        var isCancelled = false
    }

    init(_ entries: [UsageEntry]) {
        positions = Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    static let interval: Duration = .milliseconds(150)

    /// Adds a measured entry. Returns how long to wait before updating the list when an update
    /// is to be asked for; nil when one already has been, or the pass was cancelled.
    func add(_ entry: UsageEntry) -> Duration? {
        state.withLock { state in
            guard !state.isCancelled else { return nil }
            state.measured.append(entry)
            guard !state.isUpdateDue else { return nil }
            state.isUpdateDue = true
            let waited = ContinuousClock.now - state.lastTaken
            return waited >= Self.interval ? .zero : Self.interval - waited
        }
    }

    /// The sizes measured since the last update; none once the pass is cancelled.
    func take() -> [UsageEntry] {
        state.withLock { state in
            let measured = state.isCancelled ? [] : state.measured
            state.measured = []
            state.isUpdateDue = false
            state.lastTaken = .now
            return measured
        }
    }

    func cancel() {
        state.withLock { state in
            state.isCancelled = true
            state.measured = []
        }
    }
}
