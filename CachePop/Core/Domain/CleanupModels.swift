import Foundation

// MARK: - Groups

/// The headings a scan's findings are grouped under, in the order they're shown.
nonisolated enum CleanupGroupKind: String, CaseIterable, Identifiable, Sendable {
    case xcode
    case simulators
    case developerCaches
    case projects
    case assistants
    case devices
    case leftovers
    case general
    case downloads

    var id: String { rawValue }

    var title: String {
        switch self {
        case .xcode:           "Xcode"
        case .simulators:      "Simulators & emulators"
        case .developerCaches: "Developer caches"
        case .projects:        "Project builds"
        case .assistants:      "AI tool history"
        case .devices:         "iPhone & iPad"
        case .leftovers:       "Deleted apps & projects"
        case .general:         "App caches, logs & Trash"
        case .downloads:       "Downloads"
        }
    }

    var symbolName: String {
        switch self {
        case .xcode:           "hammer"
        case .simulators:      "iphone"
        case .developerCaches: "shippingbox"
        case .projects:        "folder.badge.gearshape"
        case .assistants:      "bubble.left.and.text.bubble.right"
        case .devices:         "ipad.and.iphone"
        case .leftovers:       "app.dashed"
        case .general:         "archivebox"
        case .downloads:       "arrow.down.circle"
        }
    }

    /// What the scanner looks at, in plain words — shown while scanning and on the start screen.
    var scanDescription: String {
        switch self {
        case .xcode:           "Derived data, extra app builds, test runners, device support, Xcode caches and old archives"
        case .simulators:      "Simulators, test clones, runtimes and Android emulators"
        case .developerCaches: "npm, Gradle, SwiftPM, CocoaPods, Homebrew, Docker, local AI models and other tool caches. Only the clang, SwiftPM and pip caches start ticked"
        case .projects:        "Build output inside your project folders: Xcode derived data, node_modules, SwiftPM, Gradle and Cargo builds. Never ticked for you"
        case .assistants:      "Codex and Claude Code conversations, and images Codex generated, that are over a month old. Never ticked for you"
        case .devices:         "Device backups and iOS update files"
        case .leftovers:       "Data and broken login items left by apps you've deleted, and coding tools' data for projects you've removed"
        case .general:         "App and macOS caches, Safari's cache, Mail attachments, old logs, Time Machine snapshots and the Trash"
        case .downloads:       "Every file and folder in your Downloads folder, largest first. Never ticked for you"
        }
    }

    /// The same on one line, for the start page's cards; `scanDescription` is their tooltip.
    var scanSummary: String {
        switch self {
        case .xcode:           "Derived data, test runners, device support, archives."
        case .simulators:      "Simulators, test clones, runtimes, Android emulators."
        case .developerCaches: "npm, Gradle, SwiftPM, Homebrew, Docker, AI models."
        case .projects:        "node_modules, Xcode, Gradle and Cargo build output."
        case .assistants:      "Codex and Claude Code chats over a month old."
        case .devices:         "Device backups and iOS update files."
        case .leftovers:       "Files left by apps and projects you've deleted."
        case .general:         "App, browser and macOS caches, old logs, the Trash."
        case .downloads:       "Everything in your Downloads folder, largest first."
        }
    }
}

// MARK: - What happens to the data afterwards

/// Whether the data comes back on its own once it has been removed.
nonisolated enum Regeneration: Sendable, Hashable {
    /// Re-created by the tool as soon as it needs it (a cache, derived data).
    case automatic
    /// Downloaded again when needed — costs bandwidth and time, nothing is lost.
    case redownloaded
    /// Copied again from a device the next time it is connected.
    case onDeviceConnect
    /// Moved to the Trash, so it can still be put back.
    case movedToTrash
    /// Already unusable (e.g. a simulator whose runtime is gone) — nothing of value is lost.
    case unusable
    /// Gone for good.
    case permanent

    var label: String {
        switch self {
        case .automatic:       "Comes back automatically"
        case .redownloaded:    "Downloaded again when needed"
        case .onDeviceConnect: "Copied again when the device connects"
        case .movedToTrash:    "Moved to the Trash"
        case .unusable:        "Can't be used anyway"
        case .permanent:       "Doesn't come back"
        }
    }

    var symbolName: String {
        switch self {
        case .automatic:       "arrow.clockwise"
        case .redownloaded:    "arrow.down.circle"
        case .onDeviceConnect: "cable.connector"
        case .movedToTrash:    "trash"
        case .unusable:        "xmark.circle"
        case .permanent:       "exclamationmark.triangle"
        }
    }

    /// Only data that can't be recovered deserves a warning colour.
    var isLossy: Bool { self == .permanent }

    /// Moving to the Trash doesn't free space until the Trash is emptied.
    var freesSpaceNow: Bool { self != .movedToTrash }
}

// MARK: - Operations

/// A command-line tool invocation, e.g. `simctl delete unavailable`.
nonisolated struct ToolCommand: Sendable, Equatable, Hashable {
    let executable: URL
    let arguments: [String]
    var environment: [String: String] = [:]

    /// Human-readable form for logs and the confirmation sheet, e.g. `simctl delete unavailable`.
    var displayString: String {
        ([executable.lastPathComponent] + arguments).joined(separator: " ")
    }
}

/// The concrete thing the cleaner does for one item. Every file operation is checked by
/// `PathSafety` again right before it runs.
nonisolated enum CleanupOperation: Sendable, Equatable {
    /// Permanently remove these files or folders.
    case delete([URL])
    /// Permanently remove everything inside these folders, keeping the folders themselves.
    case deleteContents([URL])
    /// Move these files or folders to the Trash.
    case moveToTrash([URL])
    /// Run a command-line tool.
    case command(ToolCommand)
}

/// One way of dealing with an item. Most items have exactly one; a simulator can be
/// erased (kept, but emptied) or deleted.
nonisolated struct CleanupAction: Identifiable, Sendable, Equatable {
    let id: String
    /// Verb shown in pickers, e.g. "Erase" or "Delete".
    let title: String
    let operation: CleanupOperation
    let regeneration: Regeneration
    /// What this action does, in one sentence.
    let explanation: String
}

// MARK: - In use

/// What to re-check right before cleaning, so nothing in use is touched even if it started
/// after the scan.
nonisolated enum InUseCheck: Sendable, Equatable {
    case none
    /// A compiler or `xcodebuild` is running.
    case buildTools
    /// An extra app build: check both build tools and this specific copy of the app.
    case appBuild(bundleID: String, path: String)
    /// A Gradle daemon is running.
    case gradleDaemon
    /// An app whose bundle identifier equals a prefix or is its dot-separated child is open, or one of
    /// these command-line tools is running (the Codex app and the `codex` CLI).
    case runningApp(bundleIDPrefixes: [String], executableNames: [String] = [], name: String)
    /// This simulator is booted.
    case simulator(udid: String)
    /// Any simulator in this device set is booted.
    case simulatorSet(SimulatorDeviceSet)
    /// Any simulator at all is booted.
    case anySimulator
    /// Per folder: skip the caches of apps that are open.
    case appCacheOwners
    /// The caches of an app that was open during the scan. They stay blocked while any of
    /// these folders (named as `AppCacheOwnership` names them) belongs to an open app.
    case openAppCaches(ownerFolders: [String])
    /// This Android emulator is running.
    case androidEmulator(name: String)
    /// Build output inside this project folder: no build may be running, nothing may be running
    /// from the project (a dev server, `cargo`), and each folder is checked again to still be
    /// what the scan took it for.
    case projectBuilds(folder: String)

    /// Answered from the open apps alone, so the review keeps it up to date as apps open and quit.
    var followsOpenApps: Bool {
        switch self {
        case .runningApp, .openAppCaches: true
        default: false
        }
    }

    /// Whether its answer depends on which apps and tools are running.
    var readsProcesses: Bool {
        switch self {
        case .none, .simulator, .simulatorSet, .anySimulator: false
        case .buildTools, .appBuild, .gradleDaemon, .runningApp, .appCacheOwners, .openAppCaches, .androidEmulator, .projectBuilds: true
        }
    }

    /// The simulator sets its answer depends on.
    var simulatorSets: [SimulatorDeviceSet] {
        switch self {
        case .simulator: [.standard]
        case .simulatorSet(let set): [set]
        case .anySimulator: [.standard, .testing, .previews]
        default: []
        }
    }

    /// Build output in a project folder, which `PathSafety` recognises again before each move.
    var isProjectBuilds: Bool {
        if case .projectBuilds = self { true } else { false }
    }

    /// Each cache folder's app is checked again right before that folder is emptied.
    var checksCacheOwners: Bool {
        switch self {
        case .appCacheOwners, .openAppCaches: true
        default: false
        }
    }
}

// MARK: - Items

/// What a file looked like when the scan picked it, so a later change is noticed before it's
/// deleted. For a folder: the newest change and the total size of everything inside.
nonisolated struct FileStamp: Sendable, Equatable {
    let modified: Date?
    let bytes: Int64
}

/// One independently selectable part of a cleanup item, captured by the scan.
/// Related files share an entry so a database, model or app cache stays consistent.
nonisolated struct CleanupEntry: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    var detail: String? = nil
    /// Nil when the owning tool cannot measure this entry independently.
    let sizeBytes: Int64?
    /// Scoped versions of the parent item's actions, keyed by the same action IDs.
    let operations: [String: CleanupOperation]
    var location: URL? = nil
    /// The parent item's `changeStamps` for this entry's files, by path.
    var changeStamps: [String: FileStamp] = [:]
    /// What keeps this entry alone in use, apart from its item: its browser, for one browser's
    /// caches listed with the others under Browser caches. Checked again before it's cleaned.
    var inUseCheck: InUseCheck = .none
    /// Set while that is in use: the entry stays unticked and isn't cleaned, while the rest of
    /// its item can be.
    var blockedReason: String? = nil

    var isBlocked: Bool { blockedReason != nil }
}

/// One line in the review list.
nonisolated struct CleanupItem: Identifiable, Sendable, Equatable {
    let id: String
    let group: CleanupGroupKind
    let title: String
    /// What it is and why it's safe (or not) to remove — one or two plain sentences.
    let explanation: String
    /// Extra facts such as "iOS 27.0 · Shutdown" or "Largest: Google 1.3 GB".
    var detail: String? = nil
    /// Measured size in bytes. For cloned simulator data this is an upper bound.
    let sizeBytes: Int64
    /// True when files may share storage (APFS clones, hard links) so the size can overcount.
    var sizeIsUpperBound = false
    let actions: [CleanupAction]
    /// Preselected only when the data is safe to regenerate.
    var isRecommended: Bool
    /// A caution shown next to the item, e.g. for archives.
    var warning: String? = nil
    /// A neutral note, e.g. why a safe item still starts unticked.
    var note: String? = nil
    /// Set when the item is in use (booted simulator, running build) or unreadable.
    var blockedReason: String? = nil
    /// Shown when blocked only because Full Disk Access is missing.
    var needsFullDiskAccess = false
    var inUseCheck: InUseCheck = .none
    var entries: [CleanupEntry] = []
    /// Retained on an individually selected tool operation for Never Clean checks.
    var parentID: String? = nil
    /// Folders a tool-run action removes data from (a simulator's folder, Homebrew's cache).
    /// A tool can't be told to leave part of them alone, so the Never Clean list covers the
    /// whole item.
    var affectedFolders: [URL] = []
    /// For files picked by a rule at the scan (old logs, unedited attachments, conversations
    /// nobody has continued): what each one looked like then, by path. One that has changed by
    /// the time of the clean is kept, whether it was to be deleted or moved to the Trash.
    var changeStamps: [String: FileStamp] = [:]
    /// The app whose data this is, when it is one app's and the scan knows where that app is:
    /// its bundle path, for showing the app's own icon.
    var appPath: String? = nil
    /// Pages, scripts and images a browser or a web-based app keeps, and what belongs with
    /// them. Smart Scan shows these together as web caches.
    var isWebCache = false

    /// The item's stamps and its entries', which carry them when only some entries are cleaned.
    var allChangeStamps: [String: FileStamp] {
        entries.reduce(into: changeStamps) { all, entry in
            all.merge(entry.changeStamps) { scanned, _ in scanned }
        }
    }

    var isBlocked: Bool { blockedReason != nil }
    var defaultAction: CleanupAction { actions[0] }

    /// Entries locked on their own while the rest of the item can be cleaned.
    var lockedEntries: [CleanupEntry] { entries.filter(\.isBlocked) }

    /// What can be cleaned now: the item's size without its locked entries.
    var availableBytes: Int64 {
        max(sizeBytes - entries.reduce(Int64(0)) { $0 + ($1.isBlocked ? $1.sizeBytes ?? 0 : 0) }, 0)
    }

    /// Whether some of its entries follow the open apps on their own (Browser caches).
    var hasEntryLocks: Bool { entries.contains { $0.inUseCheck.followsOpenApps } }

    func action(withID id: String?) -> CleanupAction {
        actions.first { $0.id == id } ?? defaultAction
    }

    /// Atomic items still have a useful details sheet and one selection control.
    var inspectionEntries: [CleanupEntry] {
        guard entries.isEmpty else { return entries }
        return [CleanupEntry(id: id, title: title, detail: detail, sizeBytes: sizeBytes,
                             operations: Dictionary(uniqueKeysWithValues: actions.map { ($0.id, $0.operation) }))]
    }
}

nonisolated struct CleanupGroup: Identifiable, Sendable, Equatable {
    let kind: CleanupGroupKind
    var items: [CleanupItem]
    /// Plain notes about the scan of this group, e.g. "Xcode isn't installed".
    var notes: [String] = []

    var id: CleanupGroupKind { kind }

    /// What can be cleaned now: neither locked items nor locked entries count.
    var totalBytes: Int64 {
        items.filter { !$0.isBlocked }.reduce(0) { $0 + $1.availableBytes }
    }

    /// Adds the findings of a second scanner that reports under the same heading.
    func appending(_ other: CleanupGroup, sortRecommendedFirst: Bool) -> CleanupGroup {
        let combined = items + other.items
        return CleanupGroup(
            kind: kind,
            items: sortRecommendedFirst ? recommendedFirst(combined) : combined,
            notes: notes + other.notes
        )
    }
}

nonisolated struct CleanupScanResult: Sendable, Equatable {
    var groups: [CleanupGroup]

    var allItems: [CleanupItem] { groups.flatMap(\.items) }

    var reclaimableBytes: Int64 { groups.reduce(0) { $0 + $1.totalBytes } }

    var needsFullDiskAccess: Bool { allItems.contains(where: \.needsFullDiskAccess) }

    static let empty = CleanupScanResult(groups: [])
}

// MARK: - Default selection

/// Rules for what starts ticked, applied to every scan result in one place.
nonisolated enum RecommendationPolicy {
    /// Data that has to be downloaded again and is bigger than this starts unticked: clearing
    /// it costs a long re-download the next time a project builds. 100 MB as Finder counts it.
    static let largeDownloadThreshold: Int64 = 100_000_000

    /// The developer caches that start ticked, whatever their size. They sit in macOS's own
    /// cache folders beside apps' caches, so they're treated like app caches: clang's is built
    /// again, and SwiftPM and pip download theirs again.
    static let tickedDeveloperCaches: Set<String> = ["dev.clangModules", "dev.swiftpm", "dev.pip"]

    /// `threshold` comes from Settings; nil skips the size rule. The other developer caches,
    /// project builds, AI tool history and downloads always require manual selection.
    static func apply(to item: CleanupItem, threshold: Int64? = largeDownloadThreshold) -> CleanupItem {
        var item = item
        if tickedDeveloperCaches.contains(item.id) {
            item.isRecommended = true
            return item
        }
        if [.developerCaches, .downloads, .projects, .assistants].contains(item.group) {
            item.isRecommended = false
            return item
        }
        guard let threshold,
              item.isRecommended,
              item.defaultAction.regeneration == .redownloaded,
              item.sizeBytes > threshold else { return item }
        item.isRecommended = false
        item.note = "Unticked because it's over \(ByteSize.string(threshold)) to download again. Tick it when you need the space."
        return item
    }

    static func apply(to group: CleanupGroup, threshold: Int64? = largeDownloadThreshold) -> CleanupGroup {
        let updated = group.items.map { apply(to: $0, threshold: threshold) }
        guard updated != group.items else { return group }
        var group = group
        // Keep ticked items first; the simulators group has its own order and no such items.
        group.items = group.kind == .simulators ? updated : recommendedFirst(updated)
        return group
    }
}

// MARK: - Results

nonisolated enum CleanupOutcome: Sendable, Equatable {
    /// Removed; `bytes` is the size measured during the scan.
    case removed(bytes: Int64)
    /// Moved to the Trash; space comes back once the Trash is emptied.
    case movedToTrash(bytes: Int64)
    /// Not touched, with the reason (booted simulator, running build…).
    case skipped(reason: String)
    /// Some or all of it failed.
    case failed(message: String, removedBytes: Int64)

    var estimatedFreedBytes: Int64 {
        switch self {
        case .removed(let bytes):               bytes
        case .failed(_, let removedBytes):      removedBytes
        case .movedToTrash, .skipped:           0
        }
    }
}

nonisolated struct CleanupItemReport: Identifiable, Sendable, Equatable {
    let item: CleanupItem
    let action: CleanupAction
    let outcome: CleanupOutcome
    /// Where each file went in the Trash, so it can be put back.
    var trashed: [TrashedItem] = []
    /// When only part of the item could be moved to the Trash: the size of what was moved.
    var partlyTrashedBytes: Int64 = 0

    var id: String { item.id }
}

/// A file or folder CachePop moved to the Trash, and where it came from.
nonisolated struct TrashedItem: Sendable, Equatable, Hashable {
    let original: URL
    let trashed: URL
}

nonisolated struct CleanupReport: Sendable, Equatable {
    var entries: [CleanupItemReport]
    /// Free space on the volume (important-usage capacity) right before cleaning.
    var availableBefore: Int64?
    /// Free space after APFS settled.
    var availableAfter: Int64?

    /// The real number: how much the volume's available capacity grew. Zero when nothing was
    /// deleted, because free space also changes on its own while a clean runs.
    var measuredFreedBytes: Int64? {
        guard let availableBefore, let availableAfter else { return nil }
        guard removedSomething else { return 0 }
        return max(availableAfter - availableBefore, 0)
    }

    /// True when at least one item was deleted, wholly or in part. Moves to the Trash don't
    /// count: their space comes back when the Trash is emptied.
    var removedSomething: Bool {
        entries.contains { entry in
            switch entry.outcome {
            case .removed: true
            case .failed(_, let removedBytes): removedBytes > 0
            case .movedToTrash, .skipped: false
            }
        }
    }

    /// Sum of scanned sizes for everything that was removed. Can overcount clones.
    var estimatedFreedBytes: Int64 {
        entries.reduce(0) { $0 + $1.outcome.estimatedFreedBytes }
    }

    var movedToTrashBytes: Int64 {
        entries.reduce(0) { total, entry in
            if case .movedToTrash(let bytes) = entry.outcome { return total + bytes }
            // Part of an item can reach the Trash before something else in it fails.
            return total + entry.partlyTrashedBytes
        }
    }

    var skipped: [CleanupItemReport] {
        entries.filter { if case .skipped = $0.outcome { return true } else { return false } }
    }

    var failed: [CleanupItemReport] {
        entries.filter { if case .failed = $0.outcome { return true } else { return false } }
    }

    /// Everything this clean moved to the Trash, for Put Back.
    var trashedItems: [TrashedItem] { entries.flatMap(\.trashed) }
}

// MARK: - Settings the engine follows

/// The user's choices from Settings that change what a scan offers and what a clean touches.
nonisolated struct CleanupSettings: Sendable, Equatable {
    /// Re-downloads bigger than this start unticked; nil skips this size rule.
    var largeDownloadThreshold: Int64? = RecommendationPolicy.largeDownloadThreshold
    /// Logs younger than this are kept.
    var logAge: TimeInterval = 7 * 86_400
    /// Folders and items CachePop must never clean.
    var neverClean = NeverCleanList()
    /// How much the scan looks at.
    var scope: CleanupScanScope = .everything

    static let standard = CleanupSettings()
}

/// How much a scan looks at.
nonisolated enum CleanupScanScope: Sendable, Equatable {
    /// Every category.
    case everything
    /// App caches and logs only: what apps and macOS make or download again by themselves. It's
    /// quick to measure and needs no decisions, so nothing that goes for good (the Trash) and no
    /// other category is part of it.
    case quick

    /// The categories this scope scans, in the order they're shown.
    var kinds: [CleanupGroupKind] {
        switch self {
        case .everything: CleanupGroupKind.allCases
        case .quick:      [.general]
        }
    }

    /// Whether an item the scanners found belongs in a scan of this scope.
    func includes(_ item: CleanupItem) -> Bool {
        switch self {
        case .everything:
            true
        case .quick:
            // Mail's copies of opened attachments aren't a cache: they're left to a full scan.
            item.id != "general.mailAttachments"
                && item.actions.allSatisfy { $0.regeneration == .automatic || $0.regeneration == .redownloaded }
        }
    }
}

// MARK: - Formatting

nonisolated enum ByteSize {
    // Made once: a formatter costs far more to create than to use, and these run for every size
    // on screen on every redraw. Sizes are formatted off the main thread too, hence the lock.
    private static let lock = NSLock()

    nonisolated(unsafe) private static let memoryFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    nonisolated(unsafe) private static let rateFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    nonisolated(unsafe) private static let fileFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    /// RAM in binary units, as Apple sells it: 16 GB, not 17.18 GB.
    static func memory(_ bytes: Int64) -> String {
        lock.withLock { memoryFormatter.string(fromByteCount: max(bytes, 0)) }
    }

    /// A transfer rate, never smaller than kilobytes: "0.5 KB/s", "12.3 MB/s".
    static func rate(_ bytesPerSecond: Double) -> String {
        lock.withLock { rateFormatter.string(fromByteCount: Int64(max(bytesPerSecond, 0))) } + "/s"
    }

    static func string(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        return lock.withLock { fileFormatter.string(fromByteCount: bytes) }
    }
}

/// Recommended items first, then by size.
nonisolated func recommendedFirst(_ items: [CleanupItem]) -> [CleanupItem] {
    items.sorted { lhs, rhs in
        if lhs.isRecommended != rhs.isRecommended { return lhs.isRecommended }
        return lhs.sizeBytes > rhs.sizeBytes
    }
}

