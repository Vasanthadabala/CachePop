import Foundation
import Observation

/// Smart Scan: one button for a quick scan of app caches and logs, the things apps and macOS
/// make again by themselves. Nothing deep: Xcode data, project builds, downloads and large files
/// belong to their own sections.
///
/// It keeps no results of its own. Clean Up holds what its quick scan found, so everything here
/// is worked out from that, and nothing is cleaned except through Clean Up's own confirmation.
/// What a tile found opens in place, on this page.
@Observable
@MainActor
final class SmartScanViewModel {
    enum Phase: Equatable {
        case idle
        case scanning
        case results
        case cleaning
        case done
    }

    /// The four things a quick scan looks at, in the order shown. Everything it finds belongs
    /// to one of them, so nothing it would clean is out of sight.
    enum Category: String, CaseIterable, Identifiable {
        case apps, web, macOS, logs

        var id: String { rawValue }

        var title: String {
            switch self {
            case .apps:  "App caches"
            case .web:   "Web caches"
            case .macOS: "macOS caches"
            case .logs:  "Old logs"
            }
        }

        var symbolName: String {
            switch self {
            case .apps:  "square.stack.3d.up.fill"
            case .web:   "globe"
            case .macOS: "macwindow"
            case .logs:  "doc.text.fill"
            }
        }

        /// Under the title before a scan.
        var caption: String {
            switch self {
            case .apps:  "Files apps keep to load faster"
            case .web:   "Pages saved by browsers and web apps"
            case .macOS: "Map tiles, Help pages and the like"
            case .logs:  "Crash reports and old logs"
            }
        }

        /// At the top of its details.
        var explanation: String {
            switch self {
            case .apps:
                "Temporary files apps keep so they load faster. Apps make what they need again; the first launch afterwards may be a little slower."
            case .web:
                "Pages, scripts and images that Safari, other browsers and web-based apps keep so sites load faster. They're saved again as you browse. History, bookmarks and sign-ins aren't touched."
            case .macOS:
                "Caches macOS keeps for its own apps, such as map tiles and Help pages. macOS makes them again when it needs them."
            case .logs:
                "Crash reports and old logs. They only matter while looking into a recent problem; apps and macOS write new ones."
            }
        }
    }

    /// One of the four, as a tile on the page.
    struct Tile: Identifiable, Equatable {
        enum State: Equatable {
            /// No scan yet.
            case waiting
            case scanning
            /// Found, with details to open.
            case found
            /// Found, but all of it belongs to open apps or macOS keeps it private.
            case locked
            /// Scanned, and there was nothing.
            case nothing
        }

        let category: Category
        var caption: String
        /// What can be cleaned now; when all of it is locked, what's there.
        var bytes: Int64 = 0
        var state: State = .waiting
        var selection: SelectionState = .off

        var id: String { category.rawValue }
        var title: String { category.title }
        var symbolName: String { category.symbolName }
        var hasDetails: Bool { state == .found || state == .locked }
    }

    private let cleanUp: CleanUpViewModel
    /// The tile whose details are showing: a `Category`'s raw value.
    var openedTileID: String?

    init(cleanUp: CleanUpViewModel) {
        self.cleanUp = cleanUp
    }

    // MARK: State

    /// Clean Up's own scan of everything isn't this page's, so it reads as idle here and in the
    /// sidebar. Its clean still shows: it may have been started before coming here.
    var phase: Phase {
        let isQuick = cleanUp.scope == .quick
        switch cleanUp.phase {
        case .start:    return .idle
        case .scanning: return isQuick ? .scanning : .idle
        case .review:   return isQuick ? .results : .idle
        case .cleaning: return .cleaning
        case .done:     return .done
        }
    }

    /// Whether ticks can change: only while the results wait to be cleaned. During and after a
    /// clean, a tile's details are for reading.
    var canChoose: Bool { phase == .results }

    /// Which of the four an item belongs to. Web caches say so themselves; anything unexpected
    /// counts as an app's.
    static func category(of item: CleanupItem) -> Category {
        switch item.id {
        case "general.logs":        .logs
        case "general.macOSCaches": .macOS
        default:                    item.isWebCache ? .web : .apps
        }
    }

    /// What Clean Up's quick scan found. A full scan started in Clean Up (and still cleaning
    /// when this page is opened) found things that aren't shown here.
    private var quickItems: [CleanupItem] {
        let phase = phase
        guard cleanUp.scope == .quick, phase == .results || phase == .cleaning || phase == .done else { return [] }
        return cleanUp.result.allItems
    }

    /// What can be cleaned first, then what's locked, each largest first.
    private func items(in category: Category) -> [CleanupItem] {
        quickItems.filter { Self.category(of: $0) == category }.sorted {
            ($0.isBlocked ? 1 : 0, -$0.sizeBytes, $0.title) < ($1.isBlocked ? 1 : 0, -$1.sizeBytes, $1.title)
        }
    }

    /// The four tiles, filled in from what Clean Up's scan found.
    var tiles: [Tile] {
        let phase = phase
        let isQuick = cleanUp.scope == .quick
        return Category.allCases.map { category in
            var tile = Tile(category: category, caption: category.caption)
            switch phase {
            case .idle:
                break
            case .scanning:
                if isQuick { tile.state = .scanning }
            case .results, .cleaning, .done:
                if isQuick { fill(&tile, from: items(in: category)) }
            }
            return tile
        }
    }

    private func fill(_ tile: inout Tile, from items: [CleanupItem]) {
        let cleanable = items.filter { !$0.isBlocked }
        let locked = items.filter(\.isBlocked)
        // Open browsers locked inside Browser caches, which can still be cleaned for the rest.
        let lockedCount = locked.count + cleanable.reduce(0) { $0 + $1.lockedEntries.count }
        guard !items.isEmpty else {
            tile.state = .nothing
            tile.caption = "Nothing found"
            return
        }
        guard !cleanable.isEmpty else {
            tile.state = .locked
            tile.bytes = locked.reduce(0) { $0 + $1.sizeBytes }
            tile.caption = locked.count == 1 ? (locked[0].blockedReason ?? "") : "\(locked.count) locked. Open to see why."
            return
        }

        tile.state = .found
        tile.bytes = cleanable.reduce(0) { $0 + $1.availableBytes }
        let states = cleanable.map { cleanUp.selectionState(for: $0) }
        tile.selection = states.allSatisfy { $0 == .on } ? .on : states.allSatisfy { $0 == .off } ? .off : .mixed

        var parts: [String] = []
        if cleanable.count == 1 {
            // "12 apps · Largest: …" → "12 apps".
            let detail = cleanable[0].detail?.components(separatedBy: " · ").first ?? ""
            parts.append(detail.isEmpty ? cleanUp.action(for: cleanable[0]).regeneration.label : detail)
        } else {
            parts.append("\(cleanable.count) items")
        }
        if lockedCount > 0 { parts.append("\(lockedCount) locked") }
        tile.caption = parts.joined(separator: " · ")
    }

    var openedCategory: Category? {
        openedTileID.flatMap(Category.init(rawValue:))
    }

    /// What the open tile found, while it's still in the results.
    var openedItems: [CleanupItem] {
        openedCategory.map(items(in:)) ?? []
    }

    // MARK: Figures

    /// Everything the quick scan found that can be cleaned now.
    var junkFoundBytes: Int64 { cleanUp.result.reclaimableBytes }

    /// What's ticked: it starts as everything that comes back by itself.
    var safeToCleanBytes: Int64 { cleanUp.selectedBytes }

    var safeToCleanCount: Int { cleanUp.selections.count }

    /// Found, but not ticked.
    var notTickedBytes: Int64 { max(junkFoundBytes - safeToCleanBytes, 0) }

    /// What the last clean freed, measured from the disk when that was possible.
    var freedBytes: Int64 {
        cleanUp.report.map { $0.measuredFreedBytes ?? $0.estimatedFreedBytes } ?? 0
    }

    var movedToTrashBytes: Int64 { cleanUp.report?.movedToTrashBytes ?? 0 }

    /// How far the quick scan has got, from 0 to 1.
    var scanProgress: Double { cleanUp.scanProgress }

    /// Found, but locked: open apps' caches, or ones macOS keeps private.
    var lockedCount: Int {
        quickItems.reduce(0) { $0 + ($1.isBlocked ? 1 : $1.lockedEntries.count) }
    }

    /// What the last clean left alone (in use, changed since the scan, or stopped).
    var skippedCount: Int { cleanUp.report?.skipped.count ?? 0 }

    /// What the last clean couldn't finish.
    var failedCount: Int { cleanUp.report?.failed.count ?? 0 }

    /// The last clean removed nothing and moved nothing to the Trash.
    var removedNothing: Bool {
        guard let report = cleanUp.report else { return false }
        return report.entries.allSatisfy { entry in
            guard entry.trashed.isEmpty else { return false }
            switch entry.outcome {
            case .removed, .movedToTrash: return false
            case .failed(_, let removedBytes): return removedBytes == 0
            case .skipped: return true
            }
        }
    }

    // MARK: Actions

    /// Starts the quick scan. Does nothing during a scan or a clean, Clean Up's own included.
    func scan() {
        guard cleanUp.phase != .scanning, cleanUp.phase != .cleaning else { return }
        openedTileID = nil
        cleanUp.quickScan()
    }

    func stop() {
        cleanUp.cancelScan()
    }

    /// Shows what a tile found. Only a tile with something behind it opens.
    func open(_ tile: Tile) {
        guard tile.hasDetails else { return }
        openedTileID = tile.id
    }

    /// Back to the empty page. A clean in progress, or one being put back, finishes first.
    func startOver() {
        openedTileID = nil
        cleanUp.startOver()
    }
}
