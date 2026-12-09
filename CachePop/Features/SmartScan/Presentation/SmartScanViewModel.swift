import Foundation
import Observation

/// Smart Scan: one button that runs the scans which need no choices first, and one page that
/// shows where each section stands.
///
/// It keeps no results of its own. Clean Up, Large Files and Applications hold what their scans
/// found, so opening one shows exactly what this page counted, and everything here is worked
/// out from their state. Nothing is cleaned from here except through Clean Up's own
/// confirmation.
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

    /// One of the scans a Smart Scan runs.
    enum Step: String, CaseIterable, Identifiable {
        case junk
        case apps
        case largeFiles

        var id: String { rawValue }

        var activity: String {
            switch self {
            case .junk:       "Looking for caches, logs and leftovers"
            case .apps:       "Measuring your apps"
            case .largeFiles: "Finding large files and duplicates"
            }
        }
    }

    /// What one section has to say on the page.
    struct Summary: Equatable {
        /// The figure or short phrase worth reading first, e.g. "9.2 GB" or "3 unused".
        var headline: String?
        var caption: String
        var isBusy = false
        /// True when the scan found something to act on.
        var hasFindings = false
    }

    private let cleanUp: CleanUpViewModel
    private let largeFiles: LargeFilesViewModel
    private let apps: AppsViewModel
    private let canScanPersonalFolders: () -> Bool
    /// Whether the last scan looked through personal folders. Decided when it starts.
    private(set) var includesLargeFiles = false

    init(cleanUp: CleanUpViewModel, largeFiles: LargeFilesViewModel, apps: AppsViewModel,
         canScanPersonalFolders: @escaping () -> Bool) {
        self.cleanUp = cleanUp
        self.largeFiles = largeFiles
        self.apps = apps
        self.canScanPersonalFolders = canScanPersonalFolders
    }

    // MARK: State

    private var isScanningApps: Bool { apps.isScanning && !apps.hasScanned }

    func isRunning(_ step: Step) -> Bool {
        switch step {
        case .junk:       cleanUp.phase == .scanning
        case .apps:       isScanningApps
        case .largeFiles: largeFiles.phase == .scanning
        }
    }

    var phase: Phase {
        switch cleanUp.phase {
        case .cleaning: return .cleaning
        case .done:     return .done
        case .scanning: return .scanning
        case .review, .start:
            if isScanningApps || largeFiles.phase == .scanning { return .scanning }
            let found = cleanUp.phase == .review || apps.hasScanned || largeFiles.phase == .results
            return found ? .results : .idle
        }
    }

    /// The scans this Smart Scan runs, in the order their results are shown.
    var steps: [Step] {
        includesLargeFiles ? [.junk, .apps, .largeFiles] : [.junk, .apps]
    }

    /// How far the scan has got, from each step's own progress. Large Files can't say how far
    /// along it is, so it counts once it's done.
    var progress: Double {
        let parts: [Double] = steps.map { step in
            switch step {
            case .junk:
                cleanUp.phase == .scanning
                    ? Double(cleanUp.finishedGroups.count) / Double(max(CleanupGroupKind.allCases.count, 1))
                    : (cleanUp.phase == .start ? 0 : 1)
            case .apps:
                apps.hasScanned ? 1 : (apps.isScanning ? apps.scanProgress : 0)
            case .largeFiles:
                largeFiles.phase == .results ? 1 : 0
            }
        }
        guard !parts.isEmpty else { return 0 }
        return min(max(parts.reduce(0, +) / Double(parts.count), 0), 1)
    }

    /// What the scan is doing right now, naming the first step still running.
    var activity: String {
        steps.first(where: isRunning)?.activity ?? "Finishing up"
    }

    // MARK: Figures

    /// Everything Clean Up found that can be cleaned now.
    var junkFoundBytes: Int64 { cleanUp.result.reclaimableBytes }

    /// What starts ticked in Clean Up: only data that comes back by itself.
    var safeToCleanBytes: Int64 { cleanUp.selectedBytes }

    var safeToCleanCount: Int { cleanUp.selections.count }

    /// Found, but left for the user to decide: unticked junk, large files and unused apps.
    var toReviewBytes: Int64 {
        max(junkFoundBytes - safeToCleanBytes, 0) + largeFiles.reviewBytes + unusedAppBytes
    }

    var unusedApps: [ApplicationDetails] { apps.applications.filter(\.isUnused) }

    var unusedAppBytes: Int64 { unusedApps.reduce(0) { $0 + $1.totalSizeBytes } }

    /// What the last clean freed, measured from the disk when that was possible.
    var freedBytes: Int64 {
        cleanUp.report.map { $0.measuredFreedBytes ?? $0.estimatedFreedBytes } ?? 0
    }

    var movedToTrashBytes: Int64 { cleanUp.report?.movedToTrashBytes ?? 0 }

    // MARK: Sections

    func summary(for section: AppSection) -> Summary {
        switch section {
        case .cleanUp:
            switch cleanUp.phase {
            case .start:
                return Summary(caption: "Caches, logs and leftovers")
            case .scanning:
                let done = cleanUp.finishedGroups.count
                return Summary(caption: "Scanning · \(done) of \(CleanupGroupKind.allCases.count)", isBusy: true)
            case .review:
                guard junkFoundBytes > 0 else { return Summary(headline: "All clean", caption: "Nothing to clean right now") }
                let count = cleanUp.result.allItems.count
                return Summary(headline: ByteSize.string(junkFoundBytes),
                               caption: "\(count) \(count == 1 ? "item" : "items") · \(ByteSize.string(safeToCleanBytes)) ticked",
                               hasFindings: true)
            case .cleaning:
                return Summary(caption: "Cleaning…", isBusy: true)
            case .done:
                return Summary(headline: ByteSize.string(freedBytes), caption: "Freed just now")
            }

        case .largeFiles:
            switch largeFiles.phase {
            case .start:
                return Summary(caption: "Big files and exact duplicates")
            case .scanning:
                return Summary(caption: "Scanning your folders…", isBusy: true)
            case .results:
                let result = largeFiles.result
                guard largeFiles.reviewBytes > 0 else { return Summary(headline: "None", caption: "No large files or duplicates") }
                let files = result.otherLargeFiles.count
                let sets = result.duplicates.count
                var parts: [String] = []
                if files > 0 { parts.append("\(files) large \(files == 1 ? "file" : "files")") }
                if sets > 0 { parts.append("\(sets) duplicate \(sets == 1 ? "set" : "sets")") }
                return Summary(headline: ByteSize.string(largeFiles.reviewBytes), caption: parts.joined(separator: " · "),
                               hasFindings: true)
            }

        case .apps:
            if isScanningApps { return Summary(caption: "Measuring apps…", isBusy: true) }
            guard apps.hasScanned else { return Summary(caption: "Uninstall apps completely") }
            let unused = unusedApps.count
            let total = apps.applications.count
            guard unused > 0 else {
                return Summary(headline: "\(total) \(total == 1 ? "app" : "apps")", caption: "All opened recently")
            }
            return Summary(headline: "\(unused) unused",
                           caption: "\(ByteSize.string(unusedAppBytes)) not opened for 60 days",
                           hasFindings: true)

        case .photos:
            return Summary(caption: "Similar, blurry and dark shots")
        case .loginItems:
            return Summary(caption: "Choose what starts with your Mac")
        case .maintenance:
            return Summary(caption: "Fixes for search, previews and DNS")
        case .diskUsage:
            return Summary(caption: "See what's taking up space")
        case .systemMonitor:
            return Summary(caption: "CPU, memory, battery and heat")
        case .smartScan, .settings:
            return Summary(caption: "")
        }
    }

    // MARK: Actions

    /// Starts every scan at once. Does nothing during a clean, which the other sections also
    /// refuse to scan over.
    func scan() {
        guard phase != .scanning, cleanUp.phase != .cleaning else { return }
        includesLargeFiles = canScanPersonalFolders()
        cleanUp.scan()
        apps.scan()
        if includesLargeFiles { largeFiles.scan() }
    }

    func stop() {
        cleanUp.cancelScan()
        largeFiles.cancelScan()
        if isScanningApps { apps.resetForNavigation() }
    }

    /// Back to the empty page. A clean in progress, or one being put back, finishes first.
    func startOver() {
        cleanUp.startOver()
        largeFiles.startOver()
        apps.resetForNavigation()
    }
}
