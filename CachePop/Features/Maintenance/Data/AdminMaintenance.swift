import AppKit
import Foundation

/// A maintenance job that needs an administrator's password.
///
/// Like `DaemonSwitch`, it runs in a second copy of CachePop's program, so waiting for the
/// password never holds the app's main thread. The request carries only the job's name: the
/// second copy looks the command up here itself, so no caller can hand it a command to run.
nonisolated struct AdminMaintenance: Equatable, Sendable {
    /// What tells the second copy to run a job instead of opening the app.
    static let argument = "--maintenance"

    /// Everything the second copy may run as an administrator, by job. Full paths and fixed
    /// arguments only. Jobs that aren't listed here don't need a password and never run this way.
    static let commands: [MaintenanceTaskID: String] = [
        .flushDNS: "/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder",
        .reindexSpotlight: "/usr/bin/mdutil -E /",
        .releaseFileCache: "/usr/sbin/purge"
    ]

    let task: MaintenanceTaskID
    private let command: String

    /// nil for a job that doesn't need an administrator.
    init?(task: MaintenanceTaskID) {
        guard let command = Self.commands[task] else { return nil }
        self.task = task
        self.command = command
    }

    /// The job the second copy was started for, checked again: arguments can come from anywhere.
    init?(arguments: [String]) {
        guard arguments.count == 2, arguments[0] == Self.argument,
              let task = MaintenanceTaskID(rawValue: arguments[1]) else { return nil }
        self.init(task: task)
    }

    var arguments: [String] { [Self.argument, task.rawValue] }

    var script: String {
        "do shell script \"\(command)\" with administrator privileges"
    }
}

/// The second copy of CachePop, started for one `AdminMaintenance` job: runs it, then exits.
/// It follows every rule `DaemonSwitchProcess` does, through the same code.
@MainActor
enum AdminMaintenanceProcess {
    /// Does nothing in an ordinary launch. Otherwise this copy ends here, whatever it was asked.
    static func runIfRequested(_ arguments: [String] = CommandLine.arguments) {
        let request = Array(arguments.dropFirst())
        guard request.first == AdminMaintenance.argument else { return }
        exit(DaemonSwitchProcess.execute(AdminMaintenance(arguments: request)?.script))
    }
}
