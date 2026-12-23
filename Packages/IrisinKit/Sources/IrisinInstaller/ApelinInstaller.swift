import Foundation
import IrisinProtocol

/// Apelin starts the installer itself, from the session host: the registrar is
/// Apelin's own (`InstallerRegistrar`: its bundled icli and the respring), and the
/// launchd maintenance jobs Irisin's app sends are never asked for. The
/// process table is the kernel's, the same `ProcessTable` upstream signals
/// with.
extension InstallerRunner {
    /// One runner for one job, with the host's own answers.
    public static func apelin(
        installRoot: String,
        emit: @escaping (InstallerEvent) -> Void,
        registrar: @escaping (ApplicationRegistrar.Request) throws -> [String: Any]
    ) -> InstallerRunner {
        InstallerRunner(
            installRoot: installRoot,
            layout: nil,
            emit: emit,
            registrar: registrar,
            daemonManager: { _ in throw ApelinInstallerRefusal.irisinsOwnJobs },
            signalProcesses: ProcessTable.signal(processesNamed:with:)
        )
    }
}

/// What Apelin refuses that Irisin's own helper carries out: the jobs its app
/// sends to register its own bundle and to restart its daemon.
public enum ApelinInstallerRefusal: Error, CustomStringConvertible {
    case irisinsOwnJobs

    public var description: String {
        "Apelin never sends Irisin's own maintenance jobs"
    }
}
