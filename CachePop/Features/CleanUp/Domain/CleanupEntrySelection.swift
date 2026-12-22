import Foundation

nonisolated extension CleanupItem {
    /// Narrows operations to the scanned entries the user selected. File operations stay
    /// batched; tools that accept one target at a time get one selection per target.
    func scopedSelections(entryIDs: Set<String>, actionID: String?) -> [CleanupSelection] {
        guard !entries.isEmpty else {
            return entryIDs.contains(id) ? [CleanupSelection(item: self, action: action(withID: actionID))] : []
        }
        return scopedSelections(actionID: actionID) { entryIDs.contains($0.id) }
    }

    /// Every scanned entry: the item ticked whole. Nothing is looked up by ID, which matters for
    /// an item with tens of thousands of entries.
    func scopedSelections(actionID: String?) -> [CleanupSelection] {
        guard !entries.isEmpty else { return [CleanupSelection(item: self, action: action(withID: actionID))] }
        return scopedSelections(actionID: actionID) { _ in true }
    }

    private func scopedSelections(actionID: String?, including isChosen: (CleanupEntry) -> Bool) -> [CleanupSelection] {
        let action = action(withID: actionID)
        // A locked entry (its browser is open) is never part of a selection.
        let chosen = entries.filter { isChosen($0) && !$0.isBlocked && $0.operations[action.id] != nil }
        guard !chosen.isEmpty else { return [] }
        let operations = chosen.compactMap { $0.operations[action.id] }
        if let combined = Self.combine(operations) {
            let scopedAction = CleanupAction(id: action.id, title: action.title, operation: combined,
                                             regeneration: action.regeneration, explanation: action.explanation)
            let item = scopedItem(id: id, title: title, action: scopedAction, entries: chosen, parentID: parentID)
            return [CleanupSelection(item: item, action: scopedAction)]
        }
        return chosen.compactMap { entry in
            guard let operation = entry.operations[action.id] else { return nil }
            let scopedAction = CleanupAction(id: action.id, title: action.title, operation: operation,
                                             regeneration: action.regeneration, explanation: action.explanation)
            let item = scopedItem(id: id + "::" + entry.id, title: title + " — " + entry.title,
                                  action: scopedAction, entries: [entry], parentID: id)
            return CleanupSelection(item: item, action: scopedAction)
        }
    }

    /// `entry` alone, under its own name and ID, for reporting on it apart from the rest.
    func item(for entry: CleanupEntry, action: CleanupAction) -> CleanupItem {
        scopedItem(id: id + "::" + entry.id, title: title + " — " + entry.title, action: action, entries: [entry], parentID: id)
    }

    private func scopedItem(id: String, title: String, action: CleanupAction,
                            entries: [CleanupEntry], parentID: String?) -> CleanupItem {
        var item = CleanupItem(id: id, group: group, title: title, explanation: explanation,
                               detail: detail, sizeBytes: entries.reduce(0) { $0 + ($1.sizeBytes ?? 0) },
                               sizeIsUpperBound: sizeIsUpperBound, actions: [action], isRecommended: isRecommended,
                               warning: warning, note: note, blockedReason: blockedReason,
                               needsFullDiskAccess: needsFullDiskAccess,
                               inUseCheck: inUseCheck,
                               entries: entries, parentID: parentID)
        // What the clean checks again: the parent's stamps (an entry may not carry its own) and
        // the folders its tool changes.
        item.changeStamps = changeStamps
        item.affectedFolders = affectedFolders
        item.appPath = appPath
        item.isWebCache = isWebCache
        return item
    }

    private static func combine(_ operations: [CleanupOperation]) -> CleanupOperation? {
        guard let first = operations.first else { return nil }
        if operations.count == 1 { return first }
        switch first {
        case .delete:
            var paths: [URL] = []
            for caseOperation in operations {
                guard case .delete(let urls) = caseOperation else { return nil }
                paths += urls
            }
            return .delete(paths)
        case .deleteContents:
            var paths: [URL] = []
            for caseOperation in operations {
                guard case .deleteContents(let urls) = caseOperation else { return nil }
                paths += urls
            }
            return .deleteContents(paths)
        case .moveToTrash:
            var paths: [URL] = []
            for caseOperation in operations {
                guard case .moveToTrash(let urls) = caseOperation else { return nil }
                paths += urls
            }
            return .moveToTrash(paths)
        case .command:
            return nil
        }
    }
}
