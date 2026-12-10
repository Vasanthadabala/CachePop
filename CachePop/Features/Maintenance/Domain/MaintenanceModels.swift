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

/// What a job is for, in the few words shown on its line.
nonisolated struct MaintenanceTask: Identifiable, Sendable, Equatable {
    let id: MaintenanceTaskID
    let title: String
    /// The symptom that makes it worth running. The one line shown under its name.
    let hint: String
    /// What it does and what the user will notice afterwards. Kept off the page: it's the
    /// line's tooltip and what VoiceOver reads for its button.
    let detail: String
    let symbolName: String
    /// macOS asks for an administrator's password before it runs.
    let needsAdministrator: Bool
    /// Asked before it runs, when what follows is slow or needs a step from the user.
    var caution: String? = nil

    static let all: [MaintenanceTask] = [
        MaintenanceTask(
            id: .flushDNS,
            title: "Flush DNS cache",
            hint: "A website won't load or opens an old address.",
            detail: "Forgets the website addresses your Mac has looked up. The first visit to each site takes a moment longer afterwards.",
            symbolName: "network",
            needsAdministrator: true
        ),
        MaintenanceTask(
            id: .refreshAppRegistrations,
            title: "Refresh Open With",
            hint: "Open With lists an app twice, or one you deleted.",
            detail: "Has macOS check your apps again and drop its records of ones that are gone. Your default apps stay as they are.",
            symbolName: "arrow.up.forward.app.fill",
            needsAdministrator: false
        ),
        MaintenanceTask(
            id: .resetQuickLook,
            title: "Reset Quick Look",
            hint: "Icons or previews are blank or out of date.",
            detail: "Clears the thumbnails Finder has saved and reloads the preview plug-ins. Finder draws thumbnails again as you open folders.",
            symbolName: "eye.fill",
            needsAdministrator: false
        ),
        MaintenanceTask(
            id: .rebuildFontCache,
            title: "Rebuild font cache",
            hint: "Text shows as boxes, or a font is missing.",
            detail: "Clears the font lists macOS keeps for your account. Log out and back in to finish; your fonts themselves aren't touched.",
            symbolName: "textformat",
            needsAdministrator: false,
            caution: "You'll need to log out and back in before every app sees its fonts again."
        ),
        MaintenanceTask(
            id: .reindexSpotlight,
            title: "Reindex Spotlight",
            hint: "Search misses files you know are there.",
            detail: "Erases Spotlight's index of the startup disk so macOS builds it again. Search is incomplete while it does, which can take an hour or more.",
            symbolName: "magnifyingglass",
            needsAdministrator: true,
            caution: "Search will miss files until macOS finishes rebuilding the index, which can take an hour or more."
        ),
        MaintenanceTask(
            id: .releaseFileCache,
            title: "Release cached memory",
            hint: "Rarely needed. Try it before a memory-hungry job.",
            detail: "Asks macOS to let go of files it keeps in memory in case they're opened again. Apps and files you reopen load a little slower the first time.",
            symbolName: "memorychip.fill",
            needsAdministrator: true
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
