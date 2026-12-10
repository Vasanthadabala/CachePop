import Foundation
import Observation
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
    private(set) var path: [URL] = []
    /// Measured contents, by folder path.
    private(set) var listings: [String: [UsageEntry]] = [:]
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
    var currentEntries: [UsageEntry] {
        (listings[currentKey] ?? []).sorted { ($0.bytes ?? -1) > ($1.bytes ?? -1) }
    }
    var isMeasuringCurrent: Bool { measuringFolders.contains(currentKey) }

    var overviewEntries: [UsageEntry] { listings[Self.overviewKey] ?? [] }
    var applicationsBytes: Int64 { overviewEntries.first { $0.url == applications }?.bytes ?? 0 }
    var homeBytes: Int64 { overviewEntries.filter { $0.url != applications }.reduce(0) { $0 + ($1.bytes ?? 0) } }
    var hasUnreadableParts: Bool { (listings[currentKey] ?? []).contains(where: \.hasUnreadableParts) }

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
            // Sizes that arrive between updates are shown soon after, rather than waiting for the
            // next folder to finish, which can take minutes.
            let flush = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: PendingSizes.interval) } catch { return }
                    if pending.isDue { self?.apply(pending, to: key) }
                }
            }
            await withTaskCancellationHandler {
                await measurer.measure(entries) { [weak self] measured in
                    await MainActor.run { [weak self] in
                        // A cancelled pass (Measure Again) must not write into the new listing.
                        guard !Task.isCancelled else { return }
                        pending.add(measured)
                        if pending.isDue { self?.apply(pending, to: key) }
                    }
                }
            } onCancel: {
                flush.cancel()
            }
            flush.cancel()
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
private final class PendingSizes {
    /// Where each entry sits in the listing.
    let positions: [String: Int]
    private var measured: [UsageEntry] = []
    private var lastTaken = ContinuousClock.now

    init(_ entries: [UsageEntry]) {
        positions = Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    static let interval: Duration = .milliseconds(150)

    var isDue: Bool { !measured.isEmpty && ContinuousClock.now - lastTaken >= Self.interval }

    func add(_ entry: UsageEntry) {
        measured.append(entry)
    }

    func take() -> [UsageEntry] {
        defer {
            measured = []
            lastTaken = .now
        }
        return measured
    }
}
