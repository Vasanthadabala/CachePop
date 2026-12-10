import Foundation
import Observation

/// The Maintenance page: a short list of upkeep jobs, run one at a time.
@Observable
@MainActor
final class MaintenanceViewModel {
    enum RunState: Equatable {
        case idle
        case running
        case done
        case cancelled
        case failed(String)
    }

    let tasks = MaintenanceTask.all
    private(set) var states: [MaintenanceTaskID: RunState] = [:]
    /// The job in progress. Only one runs at a time, so two password prompts never overlap.
    private(set) var runningTask: MaintenanceTaskID?
    private(set) var lastRun: [MaintenanceTaskID: Date] = [:]
    /// The job waiting for the user to confirm its caution.
    var taskToConfirm: MaintenanceTask?

    /// When each job last finished, kept in Settings: job name → seconds since 1970.
    var savedLastRun: () -> [String: Double] = { [:] } {
        didSet { loadLastRun() }
    }
    var saveLastRun: ([String: Double]) -> Void = { _ in }

    private let runner: any MaintenanceRunning
    private let now: () -> Date
    @ObservationIgnored private var task: Task<Void, Never>?

    init(runner: any MaintenanceRunning, now: @escaping () -> Date = { Date() }) {
        self.runner = runner
        self.now = now
    }

    var isBusy: Bool { runningTask != nil }

    /// A job that needs an administrator is running, so its password prompt may be open.
    var isAskingForPassword: Bool {
        runningTask.map { MaintenanceTask.task($0).needsAdministrator } ?? false
    }

    /// Whether another section has a password prompt open. Jobs that ask for one wait until it
    /// closes, so two prompts never overlap. Set by `AppModel`; it must not ask this model back.
    @ObservationIgnored var isPasswordPromptOpenElsewhere: () -> Bool = { false }

    /// Shown in place of a job's hint while it waits for another section's password prompt.
    static let waitingNote = "Waiting for another password prompt to close."

    /// Whether the job has to wait for another section's password prompt.
    func isWaitingForPrompt(_ task: MaintenanceTask) -> Bool {
        task.needsAdministrator && isPasswordPromptOpenElsewhere()
    }

    func state(for task: MaintenanceTask) -> RunState {
        states[task.id] ?? .idle
    }

    /// Runs the job, asking first when it has a caution.
    func request(_ task: MaintenanceTask) {
        guard !isBusy, !isWaitingForPrompt(task) else { return }
        if task.caution != nil {
            taskToConfirm = task
        } else {
            run(task)
        }
    }

    func confirm() {
        guard let task = taskToConfirm else { return }
        taskToConfirm = nil
        run(task)
    }

    func run(_ maintenance: MaintenanceTask) {
        guard !isBusy, !isWaitingForPrompt(maintenance) else { return }
        runningTask = maintenance.id
        states[maintenance.id] = .running
        task = Task { [runner] in
            let outcome = await runner.run(maintenance.id)
            self.finish(maintenance.id, outcome)
        }
    }

    private func finish(_ id: MaintenanceTaskID, _ outcome: MaintenanceOutcome) {
        task = nil
        runningTask = nil
        switch outcome {
        case .done:
            states[id] = .done
            lastRun[id] = now()
            saveLastRun(Dictionary(uniqueKeysWithValues: lastRun.map { ($0.key.rawValue, $0.value.timeIntervalSince1970) }))
        case .cancelled:
            states[id] = .cancelled
        case .failed(let message):
            states[id] = .failed(message)
        }
    }

    private func loadLastRun() {
        var dates: [MaintenanceTaskID: Date] = [:]
        for (name, seconds) in savedLastRun() {
            guard let id = MaintenanceTaskID(rawValue: name) else { continue }
            dates[id] = Date(timeIntervalSince1970: seconds)
        }
        lastRun = dates
    }

    /// Leaving the page clears what the last runs reported. A job in progress keeps running,
    /// and still records when it finished.
    func resetForNavigation() {
        taskToConfirm = nil
        states = states.filter { $0.value == .running }
    }
}
