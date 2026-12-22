import Foundation

/// The Never Clean folders, looked up once to check many files. Looking them up again for every
/// file made a scan with one listed folder take many times longer. Make a new one for each group
/// scanned and each item cleaned. The file being checked is always looked up at that moment.
nonisolated struct NeverCleanFolders: Sendable {
    private let folders: [(url: URL, key: String, prefix: String)]

    init(_ list: NeverCleanList) {
        folders = list.folders.map { url in
            let key = Self.key(url)
            return (url, key, key + "/")
        }
    }

    /// Whether `url` is one of the folders or inside one and, if it isn't, which of them are
    /// strictly inside it.
    func relation(to url: URL) -> (isProtected: Bool, inside: [URL]) {
        // Called for every file a clean removes; skip the `realpath` when there's nothing to match.
        guard !folders.isEmpty else { return (false, []) }
        let target = Self.key(url)
        if protects(key: target) { return (true, []) }
        return (false, folders(insideKey: target))
    }

    /// True when `url` is one of the folders, or inside one.
    func protects(_ url: URL) -> Bool {
        !folders.isEmpty && protects(key: Self.key(url))
    }

    /// Listed folders strictly inside `url`.
    func protectedFolders(inside url: URL) -> [URL] {
        folders.isEmpty ? [] : folders(insideKey: Self.key(url))
    }

    /// True when a tool working in `folder` would touch the list: the folder is listed, is
    /// inside a listed folder, or holds one.
    func covers(_ folder: URL) -> Bool {
        let relation = relation(to: folder)
        return relation.isProtected || !relation.inside.isEmpty
    }

    private func protects(key: String) -> Bool {
        folders.contains { key == $0.key || key.hasPrefix($0.prefix) }
    }

    private func folders(insideKey key: String) -> [URL] {
        let prefix = key + "/"
        return folders.filter { $0.key.hasPrefix(prefix) }.map(\.url)
    }

    /// Lowercased canonical path. Follows symlinks in the parent but not the last component,
    /// like `PathSafety`, and still works for paths that no longer exist.
    static func key(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        let name = standardized.lastPathComponent
        let parent = PathSafety.canonicalPath(standardized.deletingLastPathComponent())
            ?? standardized.deletingLastPathComponent().path
        let path = parent.hasSuffix("/") ? parent + name : parent + "/" + name
        return path.lowercased()
    }
}

nonisolated extension NeverCleanList {
    // For one path. To check many, make one `NeverCleanFolders` and use it for all of them.
    func protects(_ url: URL) -> Bool { NeverCleanFolders(self).protects(url) }
    func covers(_ folder: URL) -> Bool { NeverCleanFolders(self).covers(folder) }

    /// Which of `urls` are one of the folders, or inside one. Off the caller's actor.
    @concurrent
    func protected(among urls: [URL]) async -> Set<URL> {
        let folders = NeverCleanFolders(self)
        return Set(urls.filter(folders.protects))
    }

    /// True when `item` was skipped by ID: its own, its parent row's, or the other ID its
    /// simulator goes by.
    func skips(_ item: CleanupItem) -> Bool {
        itemIDs.contains(item.id)
            || item.parentID.map(itemIDs.contains) == true
            || SimulatorScanner.otherID(of: item.id).map(itemIDs.contains) == true
    }

    // MARK: Scan results

    /// Hides listed items, and takes listed folders out of every item that touches them.
    func apply(to group: CleanupGroup) -> CleanupGroup {
        guard !isEmpty else { return group }
        let listed = NeverCleanFolders(self)
        var kept: [CleanupItem] = []
        var hidden = 0

        for item in group.items {
            // A stopped scan's results are thrown away. Nothing unchecked may get through.
            guard !Task.isCancelled else { break }
            if skips(item) {
                hidden += 1
                continue
            }
            guard !folders.isEmpty else {
                kept.append(item)
                continue
            }
            switch adjusted(item, listed: listed) {
            case .unchanged: kept.append(item)
            case .changed(let updated): kept.append(updated)
            case .removed: hidden += 1
            }
        }

        var result = group
        result.items = kept
        if hidden > 0 {
            result.notes.append("\(hidden) \(hidden == 1 ? "item is" : "items are") hidden by your Never Clean list in Settings.")
        }
        return result
    }

    private enum Adjustment {
        case unchanged
        case changed(CleanupItem)
        case removed
    }

    private func adjusted(_ item: CleanupItem, listed: NeverCleanFolders) -> Adjustment {
        // A tool can't be told to leave one folder alone, so its item is left out as a whole.
        if item.affectedFolders.contains(where: listed.covers) { return .removed }

        // In one pass: an item can hold thousands of files, such as old logs.
        func splitURLs(_ urls: [URL], keepsFoldersInside: Bool) -> (kept: [URL], excluded: [URL]) {
            var kept: [URL] = []
            var excluded: [URL] = []
            for url in urls {
                let relation = listed.relation(to: url)
                if relation.isProtected || (!keepsFoldersInside && !relation.inside.isEmpty) {
                    excluded.append(url)
                } else {
                    kept.append(url)
                    excluded += relation.inside
                }
            }
            return (kept, excluded)
        }

        /// The operation without what's listed, and what was taken out of it.
        func splitOperation(_ operation: CleanupOperation) -> (operation: CleanupOperation, excluded: [URL]) {
            switch operation {
            case .delete(let urls):
                let parts = splitURLs(urls, keepsFoldersInside: true)
                return (.delete(parts.kept), parts.excluded)
            case .deleteContents(let folders):
                let parts = splitURLs(folders, keepsFoldersInside: true)
                return (.deleteContents(parts.kept), parts.excluded)
            // A folder can't be half moved to the Trash, so one holding a listed folder stays.
            case .moveToTrash(let urls):
                let parts = splitURLs(urls, keepsFoldersInside: false)
                return (.moveToTrash(parts.kept), parts.excluded)
            case .command:
                return (operation, [])
            }
        }

        // Each left-out folder is measured once, for the item and for its entry.
        var sizes: [URL: Int64] = [:]
        func bytes(_ urls: [URL]) -> Int64 {
            urls.reduce(0) { total, url in
                if let known = sizes[url] { return total + known }
                let measured = DirectorySizer.size(of: url).bytes
                sizes[url] = measured
                return total + measured
            }
        }

        var excludedBytes: Int64 = 0
        var touched = false
        var actions: [CleanupAction] = []

        for action in item.actions {
            let (operation, excluded) = splitOperation(action.operation)
            touched = touched || !excluded.isEmpty
            if action.id == item.defaultAction.id { excludedBytes += bytes(excluded) }
            actions.append(CleanupAction(id: action.id, title: action.title, operation: operation,
                                         regeneration: action.regeneration, explanation: action.explanation))
        }

        guard touched else { return .unchanged }

        // The scanner's own lines, which can carry change stamps and group files that belong
        // together, without what's listed. One left with nothing is dropped.
        let entries: [CleanupEntry] = item.entries.compactMap { entry in
            var operations: [String: CleanupOperation] = [:]
            var excluded: [URL] = []
            for (id, operation) in entry.operations {
                let parts = splitOperation(operation)
                operations[id] = parts.operation
                if id == item.defaultAction.id { excluded += parts.excluded }
            }
            guard !excluded.isEmpty else { return entry }
            let isEmpty = operations.values.allSatisfy { operation in
                switch operation {
                case .delete(let urls), .deleteContents(let urls), .moveToTrash(let urls): urls.isEmpty
                case .command: false
                }
            }
            guard !isEmpty else { return nil }
            var updated = CleanupEntry(id: entry.id, title: entry.title, detail: entry.detail,
                                       sizeBytes: entry.sizeBytes.map { max($0 - bytes(excluded), 0) },
                                       operations: operations, location: entry.location)
            updated.changeStamps = entry.changeStamps
            // An open browser stays locked with part of its caches left out.
            updated.inUseCheck = entry.inUseCheck
            updated.blockedReason = entry.blockedReason
            return updated
        }

        let remainingBytes = max(item.sizeBytes - excludedBytes, 0)
        let defaultIsEmpty: Bool = {
            switch actions[0].operation {
            case .delete(let urls), .deleteContents(let urls), .moveToTrash(let urls): urls.isEmpty
            case .command: false
            }
        }()
        if defaultIsEmpty || remainingBytes == 0 { return .removed }

        var updated = CleanupItem(
            id: item.id, group: item.group, title: item.title, explanation: item.explanation,
            detail: item.detail, sizeBytes: remainingBytes, sizeIsUpperBound: item.sizeIsUpperBound,
            actions: actions, isRecommended: item.isRecommended, warning: item.warning, note: item.note,
            blockedReason: item.blockedReason, needsFullDiskAccess: item.needsFullDiskAccess,
            inUseCheck: item.inUseCheck
        )
        updated.entries = entries
        updated.parentID = item.parentID
        updated.affectedFolders = item.affectedFolders
        updated.changeStamps = item.changeStamps
        updated.appPath = item.appPath
        updated.isWebCache = item.isWebCache
        let skipping = "Folders on your Never Clean list are left out."
        updated.note = updated.note.map { "\($0) \(skipping)" } ?? skipping
        return .changed(updated)
    }
}
