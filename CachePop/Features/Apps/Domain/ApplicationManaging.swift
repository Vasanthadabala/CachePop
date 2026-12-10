import Foundation

@MainActor
protocol ApplicationManaging {
    func scanApplications(onProgress: @escaping @MainActor @Sendable (Double) -> Void) async -> [ApplicationDetails]
    func findRelatedFiles(for app: ApplicationDetails, installedBundleIDs: Set<String>?, priority: TaskPriority) async -> [ApplicationRelatedFile]
    func isRunning(_ app: ApplicationDetails) -> Bool
    func quitIfRunning(_ app: ApplicationDetails) async -> Bool
    /// False when this account can't move the app's bundle (it was installed for all users and
    /// belongs to the administrator). Such an app is neither quit nor touched.
    func canMoveToTrash(_ app: ApplicationDetails) -> Bool
    /// Why the app can't be moved to the Trash, or nil when it can. Asked before the app is
    /// quit, so an app that would stay is never quit for nothing.
    func moveRefusal(for app: ApplicationDetails) -> UninstallError?
    func uninstall(app: ApplicationDetails, removing relatedFiles: [ApplicationRelatedFile]) async throws -> UninstallResult
    /// Lets go of anything kept to make searches faster. The next search makes it again.
    func releaseCaches()
}

extension ApplicationManaging {
    func canMoveToTrash(_ app: ApplicationDetails) -> Bool { true }

    func releaseCaches() {}

    func moveRefusal(for app: ApplicationDetails) -> UninstallError? {
        canMoveToTrash(app) ? nil : .needsAdministrator(app.name)
    }
}
