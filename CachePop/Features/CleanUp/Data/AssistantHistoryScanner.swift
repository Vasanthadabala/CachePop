import Foundation

/// What coding assistants keep of past work: Codex's and Claude Code's saved conversations, and
/// the images Codex generated in them.
///
/// These are the user's own, not caches, so they're treated like Downloads: only what hasn't
/// been touched for a month is listed, nothing starts ticked, and it only ever goes to the
/// Trash. A conversation picked up again after the scan is kept (`changeStamps`). Each tool's
/// other data stays out of reach: Codex's thread database is one file it manages itself, and
/// Claude Code's memory for a project is refused by `PathSafety` as well as left out here.
nonisolated enum AssistantHistoryScanner {
    /// Untouched for this long before it's listed.
    static let age: TimeInterval = 30 * 86_400

    /// A thread database at least this big gets a line explaining why it isn't offered.
    static let notableDatabaseBytes: Int64 = 1_000_000_000

    static func scan(_ context: ScanContext) -> CleanupGroup {
        let home = context.env.home
        let cutoff = context.env.now().addingTimeInterval(-age)
        let items = [
            codexConversations(home: home, cutoff: cutoff, shared: context.shared),
            codexImages(home: home, cutoff: cutoff),
            claudeCodeConversations(home: home, cutoff: cutoff, shared: context.shared)
        ].compactMap { $0 }

        var notes: [String] = []
        let database = threadDatabaseBytes(home: home)
        if database >= notableDatabaseBytes {
            notes.append("Codex's thread history (\(ByteSize.string(database))) is a single database Codex manages itself, so it isn't listed here.")
        }
        return CleanupGroup(kind: .assistants, items: items.sorted { $0.sizeBytes > $1.sizeBytes }, notes: notes)
    }

    /// One line in a row's list: a month, or a project.
    nonisolated struct Batch {
        let id: String
        let title: String
        var detail: String?
        var urls: [URL] = []
        var bytes: Int64 = 0
        var count = 0
        /// What each of `urls` looked like when it was found to be old, by path.
        var stamps: [String: FileStamp] = [:]
    }

    // MARK: Codex

    /// `~/.codex/sessions/<year>/<month>/<day>/rollout-….jsonl`, often compressed to `.zst`.
    /// One file is one conversation. Those of deleted projects are listed with the projects.
    static func codexConversations(home: URL, cutoff: Date, shared: SharedScanReads = SharedScanReads()) -> CleanupItem? {
        let sessions = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        let listedElsewhere = Set(ProjectLeftoversScanner.codex(home: home, shared: shared).flatMap(\.urls).map(\.lastPathComponent))
        // Sizes and stamps come from the same reading that found the files.
        let found = OldFiles.find(in: sessions, before: cutoff, stamps: true)

        var months: [String: Batch] = [:]
        for (file, bytes) in zip(found.files, found.sizes) {
            guard !Task.isCancelled else { return nil }
            let name = file.lastPathComponent
            guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst"),
                  !listedElsewhere.contains(name), let stamp = found.stamps[file.path] else { continue }
            // The folders above a conversation are its year and month.
            let parts = file.pathComponents
            let named = parts.count >= 4 ? "\(parts[parts.count - 4])-\(parts[parts.count - 3])" : ""
            let key = named.range(of: "^[0-9]{4}-[0-9]{2}$", options: .regularExpression) != nil ? named : "unknown"
            add([file], bytes: bytes, stamps: [file.path: stamp],
                to: &months[key, default: Batch(id: "codex.\(key)", title: monthTitle(key))])
        }
        return item(
            id: "assistants.codexConversations",
            title: "Codex conversations",
            explanation: "Conversations Codex saved that haven't been opened or continued for over a month. Codex can't open one again once it's gone.",
            unit: "conversation",
            batches: months.values.sorted { $0.id > $1.id }
        )
    }

    /// `~/.codex/generated_images/<conversation>/…png`: one folder for each conversation that
    /// made images. A folder counts as old when nothing in it has changed for a month.
    static func codexImages(home: URL, cutoff: Date) -> CleanupItem? {
        let folder = home.appendingPathComponent(".codex/generated_images", isDirectory: true)
        var months: [String: Batch] = [:]
        for entry in FileManager.default.children(of: folder) where !entry.lastPathComponent.hasPrefix(".") {
            guard !Task.isCancelled else { return nil }
            guard (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                  let stamp = FileStamp.read(entry), let modified = stamp.modified, modified < cutoff else { continue }
            let size = DirectorySizer.size(of: entry)
            guard size.bytes > 0 else { continue }
            let key = monthKey(modified)
            var batch = months[key, default: Batch(id: "codexImages.\(key)", title: monthTitle(key))]
            batch.urls.append(entry)
            batch.bytes += size.bytes
            batch.count += max(size.fileCount, 1)
            batch.stamps[entry.path] = stamp
            months[key] = batch
        }
        return item(
            id: "assistants.codexImages",
            title: "Images Codex generated",
            explanation: "Images Codex made in conversations, in folders nothing has been added to for over a month. Save any you want to keep somewhere else first.",
            unit: "image",
            batches: months.values.sorted { $0.id > $1.id }
        )
    }

    /// The size of Codex's thread databases, which aren't offered.
    static func threadDatabaseBytes(home: URL) -> Int64 {
        FileManager.default.children(of: home.appendingPathComponent(".codex", isDirectory: true))
            .filter { $0.lastPathComponent.hasPrefix("thread_history") }
            .reduce(Int64(0)) { $0 + DirectorySizer.size(of: $1).bytes }
    }

    // MARK: Claude Code

    /// `~/.claude/projects/<project>/<id>.jsonl` is one conversation, and a folder named `<id>`
    /// beside it holds what that conversation saved. Nothing else in a project's folder is
    /// listed: above all not `memory`, which Claude Code reads in every later session.
    static func claudeCodeConversations(home: URL, cutoff: Date, shared: SharedScanReads = SharedScanReads()) -> CleanupItem? {
        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
        var batches: [Batch] = []
        for folder in FileManager.default.children(of: projects) where FileManager.default.isDirectory(folder) {
            guard !Task.isCancelled else { return nil }
            let project = shared.recordedCwd(inTranscriptsOf: folder)
            // A deleted project's folder is listed whole under Deleted apps & projects.
            if let project, ProjectLeftoversScanner.isGone(project) { continue }

            var batch = Batch(id: "claudeCode.\(folder.lastPathComponent)",
                              title: project.map { URL(fileURLWithPath: $0).lastPathComponent } ?? folder.lastPathComponent,
                              detail: project)
            for transcript in FileManager.default.children(of: folder) where transcript.pathExtension == "jsonl" {
                let id = transcript.deletingPathExtension().lastPathComponent
                guard UUID(uuidString: id) != nil,
                      (try? transcript.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let stamp = FileStamp.read(transcript), let modified = stamp.modified, modified < cutoff else { continue }
                var urls = [transcript]
                var stamps = [transcript.path: stamp]
                let saved = folder.appendingPathComponent(id, isDirectory: true)
                if let savedStamp = FileStamp.read(saved) {
                    // Something beside it changed lately: the conversation is still in use.
                    guard let changed = savedStamp.modified, changed < cutoff else { continue }
                    urls.append(saved)
                    stamps[saved.path] = savedStamp
                }
                add(urls, bytes: DirectorySizer.size(ofAll: urls).bytes, stamps: stamps, to: &batch)
            }
            if batch.count > 0 { batches.append(batch) }
        }
        return item(
            id: "assistants.claudeCodeConversations",
            title: "Claude Code conversations",
            explanation: "Conversations Claude Code saved, with the files each one kept beside it, that haven't changed for over a month. Its memory for each project is never touched.",
            unit: "conversation",
            batches: batches.sorted { $0.bytes > $1.bytes }
        )
    }

    // MARK: Items

    /// One row for a tool's old history, with a line for each month or project. Its stamps are
    /// the ones read to find each file old, rather than read again: a folder's stamp means
    /// reading everything in it.
    static func item(id: String, title: String, explanation: String, unit: String, batches: [Batch]) -> CleanupItem? {
        let batches = batches.filter { $0.bytes > 0 && !$0.urls.isEmpty }
        guard !batches.isEmpty else { return nil }
        let count = batches.reduce(0) { $0 + $1.count }
        let urls = batches.flatMap(\.urls)
        let stamps = batches.reduce(into: [String: FileStamp]()) { all, batch in
            all.merge(batch.stamps) { first, _ in first }
        }
        return CleanupItem(
            id: id,
            group: .assistants,
            title: title,
            explanation: explanation + " Moved to the Trash, so you can put them back.",
            detail: "\(ScanFormatting.count(count, unit)) over a month old",
            sizeBytes: batches.reduce(Int64(0)) { $0 + $1.bytes },
            actions: [CleanupAction(
                id: "trash",
                title: "Move to Trash",
                operation: .moveToTrash(urls),
                regeneration: .movedToTrash,
                explanation: "Moved to the Trash. Put them back if you want one again."
            )],
            isRecommended: false,
            note: "Yours to decide: these don't come back once the Trash is emptied.",
            entries: batches.map { batch in
                CleanupEntry(
                    id: batch.id,
                    title: batch.title,
                    detail: [ScanFormatting.count(batch.count, unit), batch.detail].compactMap { $0 }.joined(separator: " · "),
                    sizeBytes: batch.bytes,
                    operations: ["trash": .moveToTrash(batch.urls)],
                    location: batch.urls.first?.deletingLastPathComponent(),
                    // With the entry, so it's still checked when only some lines are chosen.
                    changeStamps: batch.stamps
                )
            },
            changeStamps: stamps
        )
    }

    /// One conversation: its file, and the folder of what it saved when there is one.
    private static func add(_ urls: [URL], bytes: Int64, stamps: [String: FileStamp], to batch: inout Batch) {
        batch.urls += urls
        batch.bytes += bytes
        batch.count += 1
        batch.stamps.merge(stamps) { first, _ in first }
    }

    // MARK: Months

    private static func monthKey(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    /// "2026-10" → "October 2026". Anything else is shown as it is.
    static func monthTitle(_ key: String) -> String {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, (1...12).contains(parts[1]),
              let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: 15)) else {
            return key == "unknown" ? "Other" : key
        }
        return date.formatted(.dateTime.month(.wide).year())
    }
}
