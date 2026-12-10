import SwiftUI

@Observable
@MainActor
final class LoginItemsViewModel {
    /// Whether CachePop could read the Open at Login list.
    enum AppsAccess { case unknown, allowed, denied }

    private(set) var items: [LoginItem] = []
    /// Agents left out: helpers that only run when their app asks, app services and empty
    /// files. Switching them would break apps or do nothing.
    private(set) var hiddenCount = 0
    private(set) var isScanning = false
    /// How far the check has got, from 0 to 1.
    private(set) var scanProgress: Double = 0
    private(set) var hasScanned = false
    private(set) var appsAccess: AppsAccess = .unknown
    /// Items whose change is in progress; their switches wait.
    private(set) var busyIDs: Set<String> = []
    var message: String?
    /// Set to scroll to the Applications section (used by the screenshot tour).
    var scrollToApps = false

    private let control: any StartupControlling
    private let listing: any LoginItemsListing
    /// Open at Login apps CachePop turned off, kept so they can be turned back on (macOS
    /// forgets them once they're off the list).
    @ObservationIgnored var rememberedOffApps: () -> [String] = { [] }
    @ObservationIgnored var setRememberedOffApps: ([String]) -> Void = { _ in }

    @ObservationIgnored private var task: Task<Void, Never>?

    isolated deinit { task?.cancel() }
    /// A rescan asked for while a switch was still changing the system; it runs once that's done.
    @ObservationIgnored private var rescanWhenIdle = false
    @ObservationIgnored private var resetWhenIdle = false

    init(control: any StartupControlling, listing: any LoginItemsListing) {
        self.control = control
        self.listing = listing
    }

    /// Whether another section has a password prompt open. Daemons wait until it closes, so two
    /// prompts never overlap. Set by `AppModel`; it must not ask this model back.
    @ObservationIgnored var isPasswordPromptOpenElsewhere: () -> Bool = { false }

    /// A launch daemon is being switched, so its password prompt may be open.
    var isAskingForPassword: Bool {
        items.contains { $0.needsAdmin && busyIDs.contains($0.id) }
    }

    /// Daemons are listed and wait for another section's password prompt.
    var daemonsWaitForPrompt: Bool {
        items.contains(where: \.needsAdmin) && isPasswordPromptOpenElsewhere()
    }

    var agents: [LoginItem] { items.filter(\.isAgent) }
    var apps: [LoginItem] { items.filter { !$0.isAgent } }
    var onCount: Int { items.filter(\.isOn).count }
    /// Nothing starts at login. Not the same as an Open at Login list that couldn't be read.
    var foundNothing: Bool { items.isEmpty && appsAccess == .allowed }

    /// Back on Login Items while a switch is still changing the system: what's on screen stays
    /// when it finishes.
    func cancelPendingReset() {
        resetWhenIdle = false
    }

    func resetForNavigation() {
        task?.cancel()
        task = nil
        isScanning = false
        rescanWhenIdle = false
        guard busyIDs.isEmpty else {
            resetWhenIdle = true
            return
        }
        resetWhenIdle = false
        items = []
        hiddenCount = 0
        hasScanned = false
        appsAccess = .unknown
        message = nil
        scrollToApps = false
    }

    func scan() {
        // Read mid-change, the system would show the old state, and an app just turned off
        // could drop out of the remembered list. Read it once the switches are done.
        guard busyIDs.isEmpty else {
            rescanWhenIdle = true
            return
        }
        task?.cancel()
        isScanning = true
        scanProgress = 0
        let remembered = rememberedOffApps()
        task = Task { [weak self, control, listing] in
            let overrides = await control.overrides()
            guard !Task.isCancelled else { return }
            self?.scanProgress = 0.1
            var agents = await listing.agents(overrides: overrides)
            guard !Task.isCancelled else { return }
            self?.scanProgress = 0.3
            // Its file and launchd's record aren't the whole story: macOS has its own switch
            // in System Settings, and what is off there is never loaded. Those show as off.
            let checked = agents.indices.filter { agents[$0].isListed && agents[$0].isOn }
            for (step, index) in checked.enumerated() {
                let loaded = await control.isLoaded(agents[index])
                guard !Task.isCancelled else { return }
                self?.scanProgress = 0.3 + 0.5 * Double(step + 1) / Double(checked.count)
                if !loaded {
                    agents[index].isOn = false
                    agents[index].isBlocked = true
                }
            }

            var appItems: [LoginItem] = []
            var access: AppsAccess = .unknown
            var retainedOffApps: [String]?
            self?.scanProgress = 0.8
            do {
                let openAtLogin = try await control.openAtLoginApps()
                guard !Task.isCancelled else { return }
                self?.scanProgress = 0.9
                access = .allowed
                let listed = await listing.apps(openAtLogin, remembering: remembered)
                appItems = listed.items
                retainedOffApps = listed.remembered
            } catch {
                access = error as? StartupControlError == .notAllowed ? .denied : .unknown
            }
            guard let self, !Task.isCancelled else { return }
            self.appsAccess = access
            if let retainedOffApps { self.setRememberedOffApps(retainedOffApps) }
            let listedAgents = agents.filter(\.isListed)
            self.hiddenCount = agents.count - listedAgents.count
            var seen = Set<String>()
            self.items = (listedAgents + appItems)
                .filter { seen.insert($0.path.lowercased()).inserted }
                .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            self.scanProgress = 1
            self.isScanning = false
            self.hasScanned = true
            self.task = nil
        }
    }

    /// Whether an item's switch has to wait. During a scan, all of them do: it read the system
    /// before the change and would show it undone. Each item that needs an administrator also
    /// waits for any other, here or in another section, so that only one password prompt is
    /// ever open.
    func isLocked(_ item: LoginItem) -> Bool {
        isScanning || (item.needsAdmin && (isPasswordPromptOpenElsewhere()
            || items.contains { $0.needsAdmin && $0.id != item.id && busyIDs.contains($0.id) }))
    }

    /// Why a switch waits, in a few words. nil when it doesn't, or during a scan, which shows.
    func lockReason(for item: LoginItem) -> String? {
        guard !isScanning, isLocked(item) else { return nil }
        return "Waiting for another password prompt to close."
    }

    /// Switches an item on or off. The switch moves at once and moves back if macOS refuses.
    func set(_ item: LoginItem, on: Bool) {
        guard item.canToggle, item.isOn != on, !busyIDs.contains(item.id), !isLocked(item) else { return }
        busyIDs.insert(item.id)
        update(item.id) { $0.isOn = on }
        message = nil

        Task {
            do {
                try await control.set(item, on: on)
                if on { update(item.id) { $0.isBlocked = false } }
                if item.kind == .openAtLogin {
                    var remembered = rememberedOffApps().filter { $0 != item.path }
                    if !on { remembered.append(item.path) }
                    setRememberedOffApps(remembered)
                }
            } catch {
                update(item.id) { $0.isOn = !on }
                if let error = error as? StartupControlError {
                    if error == .notAllowed { appsAccess = .denied }
                    if error == .notLoading { update(item.id) { $0.isBlocked = true } }
                    if error != .cancelled {
                        message = "Couldn't turn \(on ? "on" : "off") \(item.title). \(error.localizedDescription)"
                    }
                } else {
                    message = "Couldn't turn \(on ? "on" : "off") \(item.title). \(error.localizedDescription)"
                }
            }
            busyIDs.remove(item.id)
            if busyIDs.isEmpty {
                if resetWhenIdle { resetForNavigation() }
                else if rescanWhenIdle {
                    rescanWhenIdle = false
                    scan()
                }
            }
        }
    }

    private func update(_ id: String, _ change: (inout LoginItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(AppTheme.Motion.quick) { change(&items[index]) }
    }
}
