import Foundation
import UniformTypeIdentifiers

/// Sorts the loose files directly inside a folder into Images, Videos, Audio, Documents,
/// Installers and Archives folders made beside them. Subfolders, apps and files of other kinds
/// stay where they are. Files are only moved, never copied or deleted.
nonisolated struct FolderOrganizer: FolderOrganizing {
    var isOnInternalDrive: @Sendable (URL) -> Bool = { InternalDrive.contains($0) }

    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip", "iso"]
    /// PDFs, Word documents, spreadsheets, slides and text files.
    static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "rtf", "rtfd", "txt", "md", "pages", "odt",
        "xls", "xlsx", "csv", "numbers", "ods", "ppt", "pptx", "key", "odp"
    ]
    /// Extensions whose system type is a media kind but which are usually something else:
    /// ".ts" is a video stream to the system and TypeScript to most people.
    static let ambiguousExtensions: Set<String> = ["ts"]

    /// Which folder a file belongs in, or nil when it fits none and stays where it is.
    static func category(of url: URL) -> FileCategory? {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty, !ambiguousExtensions.contains(ext) else { return nil }
        if installerExtensions.contains(ext) { return .installers }
        if FileKind.archiveExtensions.contains(ext) { return .archives }
        if documentExtensions.contains(ext) { return .documents }
        guard let type = UTType(filenameExtension: ext) else { return nil }
        if type.conforms(to: .image) { return .images }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .videos }
        if type.conforms(to: .audio) { return .audio }
        return nil
    }

    // MARK: Which folders

    func refusal(for folder: URL, home: URL) -> OrganizeRefusal? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let path = PathSafety.canonicalPath(folder), let homePath = PathSafety.canonicalPath(home)
        else { return .unreadable }
        guard isOnInternalDrive(folder) else { return .otherDrive }
        if path == homePath { return .homeFolder }
        guard path.hasPrefix(homePath + "/") else { return .outsideHome }

        // Library and hidden folders hold apps' own files.
        let components = path.dropFirst(homePath.count + 1).split(separator: "/")
        if components.first == "Library" || components.contains(where: { $0.hasPrefix(".") }) { return .appData }
        for media in LargeFilePolicy.managedMediaFolders(home: home) {
            guard let mediaPath = PathSafety.canonicalPath(media) else { continue }
            if path == mediaPath || path.hasPrefix(mediaPath + "/") { return .mediaLibrary }
        }
        // The folder and each one above it, up to the home folder: inside an app or a library
        // (a package), or a code project.
        var current = URL(fileURLWithPath: path, isDirectory: true)
        while current.path.count > homePath.count {
            if (try? current.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { return .appData }
            if LargeFilesScanner.hasProjectMarker(current) { return .project }
            current.deleteLastPathComponent()
        }
        return nil
    }

    // MARK: Plan

    @concurrent
    func plan(folder: URL) async -> OrganizePlan { Self.plan(folder: folder) }

    static func plan(folder: URL) -> OrganizePlan {
        var plan = OrganizePlan(folder: folder)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return plan }
        let ownName = folder.lastPathComponent.lowercased()

        for item in items {
            guard let values = try? item.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true else {
                plan.leftInPlace += 1
                continue
            }
            // A package looks like one file in the Finder (a Pages document, an installer), so
            // it's sorted like one. Any other folder stays as it is.
            let isPackage = values.isPackage == true
            if values.isDirectory == true && !isPackage {
                plan.subfolderCount += 1
                continue
            }
            // Already in its folder: sorting "Images" leaves its images alone.
            guard let category = category(of: item), category.folderName.lowercased() != ownName else {
                plan.leftInPlace += 1
                continue
            }
            let size = isPackage ? packageSize(item) : Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            plan.moves.append(PlannedMove(source: item, category: category, size: size))
        }

        let order = Dictionary(uniqueKeysWithValues: FileCategory.allCases.enumerated().map { ($1, $0) })
        plan.moves.sort { a, b in
            if a.category != b.category { return order[a.category, default: 0] < order[b.category, default: 0] }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return plan
    }

    private static func packageSize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    // MARK: Move and put back

    @concurrent
    func apply(_ plan: OrganizePlan, progress: @escaping @Sendable (Int) -> Void) async -> OrganizeOutcome {
        Self.apply(plan, progress: progress)
    }

    static func apply(_ plan: OrganizePlan, progress: (Int) -> Void = { _ in }) -> OrganizeOutcome {
        var outcome = OrganizeOutcome(folder: plan.folder)
        var folders: [FileCategory: URL] = [:]
        var unusable: Set<FileCategory> = []

        for (index, move) in plan.moves.enumerated() {
            // Every 25 files: thousands of updates would only slow the page down.
            defer { if (index + 1).isMultiple(of: 25) || index + 1 == plan.moves.count { progress(index + 1) } }

            if folders[move.category] == nil, !unusable.contains(move.category) {
                if let folder = categoryFolder(move.category, in: plan.folder, outcome: &outcome) {
                    folders[move.category] = folder
                } else {
                    unusable.insert(move.category)
                }
            }
            guard let target = folders[move.category], exists(move.source) else {
                outcome.failed.append(move.source)
                continue
            }
            let destination = uniqueDestination(for: move.source.lastPathComponent, in: target)
            do {
                // Never replaces anything: the move fails if the name was taken meanwhile.
                try FileManager.default.moveItem(at: move.source, to: destination)
                outcome.moved.append(CompletedMove(from: move.source, to: destination, category: move.category))
            } catch {
                outcome.failed.append(move.source)
            }
        }
        return outcome
    }

    /// The category's folder, made if it isn't there. Nil when something else has its name: a
    /// file, or a link that could lead out of the folder.
    private static func categoryFolder(_ category: FileCategory, in folder: URL, outcome: inout OrganizeOutcome) -> URL? {
        let url = folder.appendingPathComponent(category.folderName, isDirectory: true)
        if exists(url) {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true, values?.isPackage != true else { return nil }
            return url
        }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            outcome.createdFolders.append(url)
            return url
        } catch {
            return nil
        }
    }

    /// `name` in `folder`, or with a number when it's taken, as the Finder names copies:
    /// "Report 2.pdf", "Report 3.pdf".
    static func uniqueDestination(for name: String, in folder: URL) -> URL {
        var candidate = folder.appendingPathComponent(name)
        guard exists(candidate) else { return candidate }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var number = 2
        repeat {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        } while exists(candidate)
        return candidate
    }

    @concurrent
    func undo(_ outcome: OrganizeOutcome) async -> UndoOutcome { Self.undo(outcome) }

    static func undo(_ outcome: OrganizeOutcome) -> UndoOutcome {
        var result = UndoOutcome()
        for move in outcome.moved.reversed() {
            // Moved or renamed since, or something new in its old place: left where it is.
            guard exists(move.to), !exists(move.from) else {
                result.failed.append(move.to)
                continue
            }
            do {
                try FileManager.default.moveItem(at: move.to, to: move.from)
                result.restored += 1
            } catch {
                result.failed.append(move.to)
            }
        }
        // Folders this sort made go too, once nothing is left in them but the Finder's own file.
        for folder in outcome.createdFolders {
            guard let contents = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
                  contents.allSatisfy({ $0 == ".DS_Store" }) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
        return result
    }

    /// Whether anything is at `url`, a broken link included.
    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }
}
