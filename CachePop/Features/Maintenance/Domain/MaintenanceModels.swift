import Foundation

/// The upkeep jobs CachePop can run. Each one is a fixed job: none takes a path or a command,
/// so nothing a caller passes can change what runs.
nonisolated enum MaintenanceTaskID: String, CaseIterable, Identifiable, Sendable {
    case flushDNS
    case refreshAppRegistrations
    case resetQuickLook
    case rebuildFontCache
    case reindexSpotlight
    case releaseFileCache

    var id: String { rawValue }
}

/// What a job is for, in the words shown on its card.
nonisolated struct MaintenanceTask: Identifiable, Sendable, Equatable {
    let id: MaintenanceTaskID
    let title: String
    /// What it does, in one sentence.
    let summary: String
    /// The symptom that makes it worth running.
    let whenToUse: String
    /// What the user will notice once it has run.
    let afterwards: String
    let symbolName: String
    /// macOS asks for an administrator's password before it runs.
    let needsAdministrator: Bool
    /// Roughly how long it takes, for the card.
    let duration: String
    /// Asked before it runs, when what follows is slow or needs a step from the user.
    var caution: String? = nil

    static let all: [MaintenanceTask] = [
        MaintenanceTask(
            id: .flushDNS,
            title: "Flush DNS cache",
            summary: "Forgets the website addresses your Mac has looked up, so each one is looked up again.",
            whenToUse: "A site won't load, or still opens an old address after it moved.",
            afterwards: "The first visit to each site takes a moment longer.",
            symbolName: "network",
            needsAdministrator: true,
            duration: "A few seconds"
        ),
        MaintenanceTask(
            id: .refreshAppRegistrations,
            title: "Refresh the Open With list",
            summary: "Has macOS check the apps on your Mac again and drop its records of ones that are gone.",
            whenToUse: "Open With shows an app twice or one you deleted, or files open in the wrong app.",
            afterwards: "Nothing else changes. Your default apps stay as they are.",
            symbolName: "arrow.up.forward.app",
            needsAdministrator: false,
            duration: "Up to a minute"
        ),
        MaintenanceTask(
            id: .resetQuickLook,
            title: "Reset Quick Look",
            summary: "Clears the thumbnails Finder has saved and reloads the plug-ins that draw previews.",
            whenToUse: "Icons or previews are blank, wrong or out of date.",
            afterwards: "Finder draws thumbnails again as you open folders.",
            symbolName: "eye",
            needsAdministrator: false,
            duration: "A few seconds"
        ),
        MaintenanceTask(
            id: .rebuildFontCache,
            title: "Rebuild font cache",
            summary: "Clears the font lists macOS keeps for your account, so they're built again.",
            whenToUse: "Text shows as boxes or in the wrong font, or a font you installed doesn't appear.",
            afterwards: "Log out and back in to finish. Your fonts themselves aren't touched.",
            symbolName: "textformat",
            needsAdministrator: false,
            duration: "A few seconds",
            caution: "You'll need to log out and back in before every app sees its fonts again."
        ),
        MaintenanceTask(
            id: .reindexSpotlight,
            title: "Reindex Spotlight",
            summary: "Erases Spotlight's index of the startup disk so macOS builds it again from scratch.",
            whenToUse: "Search misses files you know are there.",
            afterwards: "Search is incomplete while the index is rebuilt, which can take an hour and keeps the processor busy.",
            symbolName: "magnifyingglass",
            needsAdministrator: true,
            duration: "Starts at once, finishes in the background",
            caution: "Search will miss files until macOS finishes rebuilding the index, which can take an hour or more."
        ),
        MaintenanceTask(
            id: .releaseFileCache,
            title: "Release cached files from memory",
            summary: "Asks macOS to let go of files it keeps in memory in case they're opened again.",
            whenToUse: "Rarely: macOS frees this memory itself when an app needs it. It can help right before a memory-hungry job.",
            afterwards: "Apps and files you reopen load from disk again, so they're slower the first time.",
            symbolName: "memorychip",
            needsAdministrator: true,
            duration: "A few seconds"
        )
    ]

    static func task(_ id: MaintenanceTaskID) -> MaintenanceTask {
        // `all` lists every case; the fallback only keeps this total.
        all.first { $0.id == id } ?? all[0]
    }
}

/// How one run ended.
nonisolated enum MaintenanceOutcome: Sendable, Equatable {
    case done
    /// The password prompt was dismissed, so nothing ran.
    case cancelled
    case failed(String)
}

/// Runs the jobs. The live one runs macOS's own tools; demo mode and tests use a stand-in.
nonisolated protocol MaintenanceRunning: Sendable {
    func run(_ task: MaintenanceTaskID) async -> MaintenanceOutcome
}
