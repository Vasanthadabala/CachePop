import Foundation

/// Everything in the Downloads folder, installers included, each on its own row with the
/// largest first. These are the user's files, so nothing starts ticked and they only go to
/// the Trash.
nonisolated enum DownloadsScanner {
    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip"]

    /// What browsers call a download that hasn't finished.
    static let unfinishedExtensions: Set<String> = ["crdownload", "download", "part", "partial", "opdownload"]

    /// An unfinished download nothing has written to for this long has been given up on, rather
    /// than paused or still arriving. Only then is it listed.
    static let abandonedAfter: TimeInterval = 86_400

    /// Past this many, the smallest downloads share one row.
    static let maximumRows = 200

    /// Starts the ID of a row with one download.
    static let fileIDPrefix = "downloads.file."

    /// Installers used to share a row with this ID. Someone who chose to always skip that row
    /// still has their installers left out.
    static let skippedInstallersID = "general.installers"

    static func scan(_ context: ScanContext) -> CleanupGroup {
        let downloads = downloads(context)
            .map { (url: $0, size: DirectorySizer.size(of: $0)) }
            .filter { $0.size.bytes > 0 }
            .sorted { $0.size.bytes > $1.size.bytes }

        // A skipped download always keeps its own row, which the Never Clean list then hides.
        // Sharing a row, it would be offered again.
        let skippedIDs = context.settings.neverClean.itemIDs
        var items: [CleanupItem] = []
        var smallest: [(url: URL, size: SizeInfo)] = []
        for (index, download) in downloads.enumerated() {
            if index < maximumRows || skippedIDs.contains(fileID(download.url)) {
                items.append(row(download.url, size: download.size))
            } else {
                smallest.append(download)
            }
        }
        if let smaller = smaller(smallest) { items.append(smaller) }
        return CleanupGroup(kind: .downloads, items: items)
    }

    /// The downloads that may be moved to the Trash: finished ones, and unfinished ones their
    /// browser has given up on.
    private static func downloads(_ context: ScanContext) -> [URL] {
        let skipsInstallers = context.settings.neverClean.itemIDs.contains(skippedInstallersID)
        let children = FileManager.default.children(of: context.env.path("Downloads"))
        let names = Set(children.map { $0.lastPathComponent.lowercased() })
        let now = context.env.now()
        return children.filter { url in
            let name = url.lastPathComponent.lowercased()
            let kind = url.pathExtension.lowercased()
            // Firefox writes "film.mkv.part" beside an empty "film.mkv" until it's done.
            guard !name.hasPrefix("."), !names.contains(name + ".part"),
                  !(skipsInstallers && installerExtensions.contains(kind)),
                  (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return false }
            if isUnfinished(url), !isAbandoned(url, now: now) { return false }
            return PathSafety.violation(for: url, mode: .trash, home: context.env.home) == nil
        }
    }

    static func isUnfinished(_ url: URL) -> Bool {
        unfinishedExtensions.contains(url.pathExtension.lowercased())
    }

    /// True when nothing in the unfinished download has changed for `abandonedAfter`. Safari
    /// keeps one as a folder, so the newest change inside it counts. An unreadable date means
    /// it may still be arriving, so it's left alone.
    static func isAbandoned(_ url: URL, now: Date) -> Bool {
        guard let modified = FileStamp.read(url)?.modified else { return false }
        return now.timeIntervalSince(modified) >= abandonedAfter
    }

    private static func fileID(_ url: URL) -> String { fileIDPrefix + url.lastPathComponent }

    private static func row(_ url: URL, size: SizeInfo) -> CleanupItem {
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let unfinished = isUnfinished(url)
        return CleanupItem(
            id: fileID(url),
            group: .downloads,
            title: url.lastPathComponent,
            explanation: unfinished
                ? "A download that never finished, so it can't be opened. Nothing has been added to it for over a day."
                : "In your Downloads folder. Check that you don't need it any more.",
            detail: modified?.formatted(date: .abbreviated, time: .omitted),
            sizeBytes: size.bytes,
            sizeIsUpperBound: size.hasSharedFiles,
            actions: [moveToTrash([url])],
            isRecommended: false
        )
    }

    private static func smaller(_ downloads: [(url: URL, size: SizeInfo)]) -> CleanupItem? {
        guard !downloads.isEmpty else { return nil }
        return CleanupItem(
            id: "downloads.smaller",
            group: .downloads,
            title: "Smaller downloads",
            explanation: "The rest of your Downloads folder. View them all to choose which ones to move to the Trash.",
            detail: ScanFormatting.count(downloads.count, "item"),
            sizeBytes: downloads.reduce(Int64(0)) { $0 + $1.size.bytes },
            actions: [moveToTrash(downloads.map(\.url))],
            isRecommended: false
        )
    }

    private static func moveToTrash(_ urls: [URL]) -> CleanupAction {
        CleanupAction(
            id: "trash",
            title: "Move to Trash",
            operation: .moveToTrash(urls),
            regeneration: .movedToTrash,
            explanation: "Moved to the Trash, so you can still put them back."
        )
    }
}
