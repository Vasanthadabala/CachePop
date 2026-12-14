import Foundation

/// The folders Organize sorts a folder's loose files into, in the order they're shown.
nonisolated enum FileCategory: String, CaseIterable, Identifiable, Sendable {
    case images, videos, audio, documents, installers, archives

    var id: String { rawValue }

    /// The folder made for it inside the chosen folder, and its name on screen.
    var folderName: String {
        switch self {
        case .images:     "Images"
        case .videos:     "Videos"
        case .audio:      "Audio"
        case .documents:  "Documents"
        case .installers: "Installers"
        case .archives:   "Archives"
        }
    }
}

/// One loose file and the category folder it goes into.
nonisolated struct PlannedMove: Identifiable, Hashable, Sendable {
    let source: URL
    let category: FileCategory
    let size: Int64

    var id: String { source.path }
    var name: String { source.lastPathComponent }
}

/// What sorting a folder would do, worked out before anything moves.
nonisolated struct OrganizePlan: Equatable, Sendable {
    let folder: URL
    var moves: [PlannedMove] = []
    /// Loose files that fit no category. They stay where they are.
    var leftInPlace = 0
    /// Folders inside the chosen folder. They stay as they are, contents and all.
    var subfolderCount = 0

    var isEmpty: Bool { moves.isEmpty }
    var totalBytes: Int64 { moves.reduce(0) { $0 + $1.size } }

    /// The categories with files to move, in the order they're shown.
    var categories: [FileCategory] {
        let present = Set(moves.map(\.category))
        return FileCategory.allCases.filter(present.contains)
    }

    func moves(in category: FileCategory) -> [PlannedMove] { moves.filter { $0.category == category } }
}

/// A file that moved, and where it went.
nonisolated struct CompletedMove: Hashable, Sendable {
    let from: URL
    let to: URL
    let category: FileCategory
}

/// What a sort did: Undo reads it to put everything back.
nonisolated struct OrganizeOutcome: Equatable, Sendable {
    let folder: URL
    var moved: [CompletedMove] = []
    /// Files that couldn't be moved, left where they were.
    var failed: [URL] = []
    /// Category folders this sort made. Undo removes them again once they're empty.
    var createdFolders: [URL] = []

    var categories: [FileCategory] {
        let present = Set(moved.map(\.category))
        return FileCategory.allCases.filter(present.contains)
    }

    func count(in category: FileCategory) -> Int { moved.filter { $0.category == category }.count }
}

/// What putting a sort back did.
nonisolated struct UndoOutcome: Equatable, Sendable {
    var restored = 0
    /// Files that couldn't go back: moved or renamed since, or their old place taken.
    var failed: [URL] = []
}

/// Why a folder can't be sorted. Moving files there could break an app, a library or a project.
nonisolated enum OrganizeRefusal: Error, Equatable, Sendable {
    case otherDrive
    case outsideHome
    case homeFolder
    case appData
    case mediaLibrary
    case project
    case unreadable

    var message: String {
        switch self {
        case .otherDrive:   "CachePop only sorts folders on this Mac's internal drive."
        case .outsideHome:  "Choose a folder inside your home folder."
        case .homeFolder:   "Choose a folder inside your home folder, such as Downloads or Desktop."
        case .appData:      "This folder belongs to an app. Moving its files could stop the app working."
        case .mediaLibrary: "The Music and TV apps manage this folder. Moving its files would break their libraries."
        case .project:      "This is a code project. Moving its files could break it."
        case .unreadable:   "This folder couldn't be read. Check that it still exists and CachePop can open it."
        }
    }
}

/// Sorts a folder's loose files into category folders, and puts them back.
nonisolated protocol FolderOrganizing: Sendable {
    /// Why `folder` can't be sorted, or nil when it can.
    func refusal(for folder: URL, home: URL) -> OrganizeRefusal?
    /// What sorting `folder` would move where. Reads only; nothing moves.
    func plan(folder: URL) async -> OrganizePlan
    /// Moves the planned files into their category folders. A name already taken in a category
    /// folder gets a number, as the Finder does: "Report 2.pdf".
    func apply(_ plan: OrganizePlan, progress: @escaping @Sendable (Int) -> Void) async -> OrganizeOutcome
    /// Moves every file back where it was, and removes the category folders the sort made once
    /// they're empty.
    func undo(_ outcome: OrganizeOutcome) async -> UndoOutcome
}
