import Foundation
import Observation

/// Sorts a chosen folder's loose files into Images, Videos, Audio, Documents, Installers and
/// Archives folders inside it: first a preview of what goes where, then the move, then Undo.
@Observable
@MainActor
final class OrganizeViewModel {
    enum Phase { case start, scanning, preview, moving, done }

    /// Set without `withAnimation`; the page animates it.
    private(set) var phase: Phase = .start
    let home: URL
    /// The folder to sort: Downloads until another is chosen.
    private(set) var folder: URL
    /// What sorting the folder would do, while it's shown.
    private(set) var plan: OrganizePlan?
    /// The last sort, kept for Undo until the next one starts.
    private(set) var lastSort: OrganizeOutcome?
    /// Files moved so far, while sorting.
    private(set) var movedCount = 0
    private(set) var isUndoing = false
    var message: String?
    private(set) var messageIsWarning = false
    /// Categories showing every file rather than the first few.
    var expanded: Set<FileCategory> = []
    static let collapsedRowCount = 6

    private let organizer: any FolderOrganizing
    private let desktop: any DesktopInteracting
    private var task: Task<Void, Never>?
    private var resetWhenIdle = false

    init(home: URL, organizer: any FolderOrganizing, desktop: any DesktopInteracting) {
        self.home = home
        self.organizer = organizer
        self.desktop = desktop
        folder = Self.defaultFolder(home: home)
    }

    private static func defaultFolder(home: URL) -> URL { home.appendingPathComponent("Downloads", isDirectory: true) }

    /// The folders offered in the folder menu.
    var quickFolders: [URL] { ["Downloads", "Desktop", "Documents"].map { home.appendingPathComponent($0, isDirectory: true) } }

    var isBusy: Bool { phase == .scanning || phase == .moving || isUndoing }

    // MARK: Folder

    func use(_ url: URL) {
        guard phase == .start else { return }
        if let refusal = organizer.refusal(for: url, home: home) {
            show(refusal.message, warning: true)
            return
        }
        folder = url
        message = nil
    }

    func chooseFolder() {
        guard phase == .start,
              let url = desktop.chooseFolder(startingAt: folder, message: "Choose a folder to sort into Images, Videos, Documents and more.")
        else { return }
        use(url)
    }

    func showFolder() { desktop.open(folder) }

    // MARK: Sort

    /// Works out what goes where. Nothing moves yet.
    func lookAtFiles() {
        guard phase == .start || phase == .preview || phase == .done, !isUndoing else { return }
        if let refusal = organizer.refusal(for: folder, home: home) {
            show(refusal.message, warning: true)
            phase = .start
            return
        }
        if phase != .start { message = nil }
        expanded = []
        phase = .scanning
        let folder = folder
        task?.cancel()
        task = Task { [weak self, organizer] in
            let plan = await organizer.plan(folder: folder)
            guard let self, !Task.isCancelled else { return }
            self.plan = plan
            self.phase = .preview
        }
    }

    func sort() {
        guard phase == .preview, let plan, !plan.isEmpty else { return }
        // A new sort replaces the last one's Undo.
        lastSort = nil
        message = nil
        movedCount = 0
        phase = .moving
        let showProgress = { @MainActor [weak self] (count: Int) in
            guard let self, self.phase == .moving else { return }
            self.movedCount = max(self.movedCount, count)
        }
        task = Task { [weak self, organizer] in
            let outcome = await organizer.apply(plan) { count in Task { await showProgress(count) } }
            guard let self else { return }
            self.lastSort = outcome.moved.isEmpty ? nil : outcome
            self.plan = nil
            if !outcome.failed.isEmpty {
                let count = outcome.failed.count
                self.show("\(count) \(count == 1 ? "file" : "files") couldn't be moved and stayed where \(count == 1 ? "it was" : "they were").", warning: true)
            }
            self.phase = .done
            if self.resetWhenIdle {
                self.resetWhenIdle = false
                self.resetForNavigation()
            }
        }
    }

    /// Puts every file from the last sort back where it was.
    func undo() {
        guard let outcome = lastSort, !isUndoing, phase != .moving, phase != .scanning else { return }
        isUndoing = true
        Task { [weak self, organizer] in
            let result = await organizer.undo(outcome)
            guard let self else { return }
            self.isUndoing = false
            self.lastSort = nil
            if result.failed.isEmpty {
                self.show("Put back \(result.restored) \(result.restored == 1 ? "file" : "files").", warning: false)
            } else {
                let count = result.failed.count
                self.show("Put back \(result.restored). \(count) \(count == 1 ? "file had" : "files had") moved since, or \(count == 1 ? "its" : "their") old place was taken, so \(count == 1 ? "it stayed" : "they stayed").", warning: true)
            }
            if self.phase == .done { self.phase = .start }
        }
    }

    func startOver() {
        guard phase != .moving else { return }
        task?.cancel()
        task = nil
        plan = nil
        expanded = []
        phase = .start
    }

    /// Leaving the section: back to the start page and Downloads. The last sort's Undo stays.
    func resetForNavigation() {
        guard phase != .moving else {
            resetWhenIdle = true
            return
        }
        resetWhenIdle = false
        startOver()
        if !isUndoing { message = nil }
        folder = Self.defaultFolder(home: home)
    }

    /// Back on the page while a sort still runs: keep what it shows when it finishes.
    func cancelPendingReset() { resetWhenIdle = false }

    func toggleExpanded(_ category: FileCategory) {
        if expanded.contains(category) { expanded.remove(category) } else { expanded.insert(category) }
    }

    private func show(_ text: String, warning: Bool) {
        message = text
        messageIsWarning = warning
    }
}
