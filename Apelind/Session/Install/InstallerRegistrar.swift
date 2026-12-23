import Foundation
import IrisinInstaller
import IrisinProtocol

/// What the installer asks when it has to tell the system about a bundle, or
/// restart the home screen. Apelin answers with its bundled icli registrar and
/// `sbreload` for the graceful respring: it links no LaunchServices library
/// of its own.
enum InstallerRegistrar {
    struct Refusal: Error, CustomStringConvertible {
        var description: String

        init(_ description: String) {
            self.description = description
        }
    }

    static func perform(
        installRoot: String,
        emit: @escaping (InstallerEvent) -> Void
    ) -> (ApplicationRegistrar.Request) throws -> [String: Any] {
        let root = installRoot == "/" ? "" : installRoot
        let icli = root + "/Applications/Apelin.app/Vendor/bin/icli"
        return { request in
            switch request {
            case let .register(bundle):
                try runICli(["app", "register", bundle], icli: icli)
                emit(.notice("Registered \(bundle)"))
                return [:]
            case let .unregister(bundle):
                try runICli(["app", "unregister", "--force", bundle], icli: icli)
                emit(.notice("Unregistered \(bundle)"))
                return [:]
            case .refresh:
                // Irisin's own app asks for this when it registers itself;
                // no job Apelin sends carries it.
                throw Refusal("Apelin does not refresh the whole applications directory")
            case .respring:
                try respring(root: root, emit: emit)
                return [:]
            }
        }
    }

    private static func runICli(_ arguments: [String], icli: String) throws {
        guard FileManager.default.isExecutableFile(atPath: icli) else {
            throw Refusal("Apelin's bundled icli is missing; reinstall Apelin")
        }
        let result = try runProcess(icli, arguments)
        guard result.status == 0 else {
            throw Refusal("icli answered \(result.status): \(result.output)")
        }
    }

    /// `sbreload`, the bootstrap's own graceful restart, then the home
    /// screen's new pid as the receipt. Refusing here lets the installer fall
    /// back to the signal it sends itself (`backboardd`).
    private static func respring(root: String, emit: @escaping (InstallerEvent) -> Void) throws {
        let tool = root + "/usr/bin/sbreload"
        guard FileManager.default.isExecutableFile(atPath: tool) else {
            throw Refusal("sbreload is not installed")
        }
        let before = springBoardPIDs()
        let result = try runProcess(tool, [])
        guard result.status == 0 else {
            throw Refusal("sbreload answered \(result.status): \(result.output)")
        }
        guard waitForAFreshHomeScreen(since: before, within: 20) else {
            throw Refusal("the home screen did not come back after sbreload")
        }
        emit(.notice("The home screen restarted"))
    }

    /// Whether SpringBoard came back with another pid, checked every 200 ms
    /// for `seconds`. The pid is the receipt: `sbreload` may answer before
    /// the home screen is back, so its exit status alone is not one.
    static func waitForAFreshHomeScreen(since before: Set<Int32>, within seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            usleep(200_000)
            let now = springBoardPIDs()
            if !now.isEmpty, now != before { return true }
        }
        return false
    }

    /// SpringBoard's pids, by the executable the kernel names.
    static func springBoardPIDs() -> Set<Int32> {
        Set(processIDs().filter { executablePath(pid: $0)?.hasSuffix("/SpringBoard") == true })
    }

    private struct ToolResult: Sendable {
        var status: Int32
        var output: String
    }

    /// Runs `executable` as this process's user (root) with `arguments`,
    /// answering its exit status and the first 64 KiB it printed.
    private static func runProcess(_ executable: String, _ arguments: [String]) throws -> ToolResult {
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else { throw Refusal("a pipe could not be made") }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_adddup2(&actions, descriptors[1], 1)
        posix_spawn_file_actions_adddup2(&actions, descriptors[1], 2)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        var pid: pid_t = 0
        let status = withCStrings([executable] + arguments) { argv in
            withCStrings(["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=/var/root"]) { envp in
                posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
            }
        }
        close(descriptors[1])
        guard status == 0 else {
            close(descriptors[0])
            throw Refusal("\(executable) could not start (\(String(cString: strerror(status))))")
        }
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(descriptors[0], &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            if collected.count < 64 << 10 {
                collected.append(buffer, count: min(count, (64 << 10) - collected.count))
            }
        }
        close(descriptors[0])
        var waitStatus: Int32 = 0
        while waitpid(pid, &waitStatus, 0) == -1, errno == EINTR {}
        return ToolResult(
            status: Self.exitStatus(waitStatus),
            output: String(decoding: collected, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static func exitStatus(_ status: Int32) -> Int32 {
        let signal = status & 0x7F
        guard signal == 0 else { return 128 &+ signal }
        return (status >> 8) & 0xFF
    }
}
