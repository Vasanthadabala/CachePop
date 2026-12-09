import Foundation

/// Runs maintenance jobs with macOS's own tools. Jobs that need an administrator go through
/// `AdminMaintenanceProcess`; the rest run as you.
nonisolated struct LiveMaintenanceRunner: MaintenanceRunning {
    var runner: any CommandRunning = ProcessCommandRunner()
    /// CachePop's own program, for `AdminMaintenanceProcess`.
    var program: URL? = Bundle.main.executableURL

    static let lsregister = URL(fileURLWithPath:
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
    static let qlmanage = URL(fileURLWithPath: "/usr/bin/qlmanage")
    static let atsutil = URL(fileURLWithPath: "/usr/bin/atsutil")

    /// What a job runs as you, in order. Empty for jobs that need an administrator.
    static func commands(for task: MaintenanceTaskID) -> [ToolCommand] {
        switch task {
        case .refreshAppRegistrations:
            // Drop records of apps that are gone, then read the installed ones again.
            [ToolCommand(executable: lsregister, arguments: ["-gc"]),
             ToolCommand(executable: lsregister, arguments: ["-f", "-apps", "system,local,user"])]
        case .resetQuickLook:
            [ToolCommand(executable: qlmanage, arguments: ["-r"]),
             ToolCommand(executable: qlmanage, arguments: ["-r", "cache"])]
        case .rebuildFontCache:
            [ToolCommand(executable: atsutil, arguments: ["databases", "-removeUser"])]
        case .flushDNS, .reindexSpotlight, .releaseFileCache:
            []
        }
    }

    func run(_ task: MaintenanceTaskID) async -> MaintenanceOutcome {
        if let request = AdminMaintenance(task: task) {
            return await runAsAdministrator(request)
        }
        for command in Self.commands(for: task) {
            do {
                let output = try await runner.run(command, timeout: 180)
                guard output.succeeded else {
                    return .failed("\(command.executable.lastPathComponent) reported: \(output.failureSummary)")
                }
            } catch CommandError.timedOut {
                return .failed("It took too long and was stopped.")
            } catch {
                return .failed("Couldn't start \(command.executable.lastPathComponent).")
            }
        }
        return .done
    }

    /// The long timeout leaves time to type the password; running out of it closes the prompt.
    private func runAsAdministrator(_ request: AdminMaintenance) async -> MaintenanceOutcome {
        guard let program else { return .failed("CachePop couldn't ask for an administrator password.") }
        let output: CommandOutput
        do {
            output = try await runner.run(ToolCommand(executable: program, arguments: request.arguments), timeout: 900)
        } catch CommandError.timedOut {
            return .failed("It took too long and was stopped.")
        } catch {
            return .failed("CachePop couldn't ask for an administrator password. Quit and reopen it, then try again.")
        }
        guard !output.succeeded else { return .done }
        switch StartupControlError.fromOsascript(output.stdout) {
        case .cancelled: return .cancelled
        case let error: return .failed(error.errorDescription ?? "macOS refused the change.")
        }
    }
}

/// Demo mode and the test host: pretends to run the job and never touches the system.
nonisolated struct InertMaintenanceRunner: MaintenanceRunning {
    var delay: Duration = .milliseconds(900)

    func run(_ task: MaintenanceTaskID) async -> MaintenanceOutcome {
        try? await Task.sleep(for: delay)
        return .done
    }
}
