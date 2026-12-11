import Foundation

/// Uses only paths already offered by a scanner. It never discovers additional cleanup roots.
nonisolated enum CleanupEntryBuilder {
    static func populate(_ group: CleanupGroup, neverClean: NeverCleanList) -> CleanupGroup {
        let folders = NeverCleanFolders(neverClean)
        var group = group
        group.items = group.items.map { item in
            guard item.entries.isEmpty, !item.isBlocked, !Task.isCancelled else { return item }
            var updated = item
            updated.entries = entries(for: item, neverClean: folders)
            return updated
        }
        return group
    }

    static func entries(for item: CleanupItem, neverClean: NeverCleanFolders) -> [CleanupEntry] {
        // Erase/Delete choices and model manifests with shared blobs are atomic.
        guard item.actions.count == 1,
              !(item.id.hasPrefix("dev.ollama.") && item.id != "dev.ollama.unused") else { return [] }
        let action = item.defaultAction
        // A single file or folder is the whole item, which the scan has already measured.
        func measured(_ urls: [URL]) -> Int64? { urls.count == 1 ? item.sizeBytes : nil }
        switch action.operation {
        case .command:
            // Tool scanners supply entries when the tool supports individual targets.
            return []
        case .delete(let urls):
            return sorted(urls.compactMap { url in
                // The stamp travels with its entry, so it's still checked when only some are chosen.
                make(title: name(url, item: item), urls: [url], operation: .delete([url]),
                     actionID: action.id, neverClean: neverClean, location: url, measured: measured(urls),
                     changeStamps: item.changeStamps[url.path].map { [url.path: $0] } ?? [:])
            })
        case .moveToTrash(let urls):
            return sorted(urls.compactMap { url in
                guard neverClean.protectedFolders(inside: url).isEmpty else { return nil }
                return make(title: name(url, item: item), urls: [url], operation: .moveToTrash([url]),
                            actionID: action.id, neverClean: neverClean, location: url, measured: measured(urls),
                            changeStamps: item.changeStamps[url.path].map { [url.path: $0] } ?? [:])
            })
        case .deleteContents(let folders):
            if item.inUseCheck == .appCacheOwners {
                let apps = Dictionary(grouping: folders) { AppCacheOwnership.ownerFolderName(of: $0) }
                return sorted(apps.compactMap { owner, caches in
                    make(title: IDECachePolicy.displayName(for: owner) ?? owner, urls: caches,
                         operation: .deleteContents(caches), actionID: action.id,
                         neverClean: neverClean, location: caches.count == 1 ? caches.first : nil)
                })
            }
            return sorted(folders.flatMap { folder in
                guard !neverClean.protects(folder),
                      (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return [CleanupEntry]() }
                return FileManager.default.children(of: folder).compactMap { child in
                    make(title: name(child, item: item), urls: [child], operation: .delete([child]),
                         actionID: action.id, neverClean: neverClean, location: child)
                }
            })
        }
    }

    /// One entry to delete each file a scanner has already measured, such as old logs, as
    /// `entries(for:neverClean:)` would make them but without measuring every file again:
    /// for tens of thousands of logs that took as long as finding them. The Never Clean list is
    /// applied to these afterwards, as to any scanner's own entries.
    static func deleting(_ files: [URL], sizes: [Int64], actionID: String,
                         stamps: [String: FileStamp]) -> [CleanupEntry] {
        sorted(zip(files, sizes).map { url, bytes in
            // One string for the ID, the detail and the stamp's key.
            let path = url.path
            return CleanupEntry(id: path, title: url.lastPathComponent, detail: path, sizeBytes: bytes,
                                operations: [actionID: .delete([url])], location: url,
                                changeStamps: stamps[path].map { [path: $0] } ?? [:])
        })
    }

    private static func make(title: String, urls: [URL], operation: CleanupOperation,
                             actionID: String, neverClean: NeverCleanFolders, location: URL?,
                             measured: Int64? = nil,
                             changeStamps: [String: FileStamp] = [:]) -> CleanupEntry? {
        guard !Task.isCancelled else { return nil }
        let kept = urls.filter { !neverClean.protects($0) }
        guard kept.count == urls.count, !kept.isEmpty else { return nil }
        let bytes = measured ?? kept.reduce(Int64(0)) { total, url in
            let protected = DirectorySizer.size(ofAll: neverClean.protectedFolders(inside: url)).bytes
            return total + max(DirectorySizer.size(of: url).bytes - protected, 0)
        }
        // Empty files can still belong to a selected cache folder. One string for both: there
        // can be tens of thousands of entries, such as old logs.
        let paths = kept.map(\.path).sorted().joined(separator: "\n")
        return CleanupEntry(id: paths, title: title,
                            detail: paths, sizeBytes: bytes,
                            operations: [actionID: operation], location: location,
                            changeStamps: changeStamps)
    }

    private static func name(_ url: URL, item: CleanupItem) -> String {
        if item.id == "xcode.derivedData" { return XcodeScanner.projectName(url.lastPathComponent) }
        if url.pathExtension == "xcarchive" {
            return MetadataReader.propertyList(from: url.appendingPathComponent("Info.plist"))?["Name"] as? String
                ?? url.deletingPathExtension().lastPathComponent
        }
        return url.lastPathComponent
    }

    private static func sorted(_ entries: [CleanupEntry]) -> [CleanupEntry] {
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id).inserted }.sorted {
            if $0.sizeBytes != $1.sizeBytes { return ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }
}
