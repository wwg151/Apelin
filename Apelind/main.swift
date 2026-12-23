import Darwin
import Foundation

private let executableSuffix = "/usr/libexec/apelind"

// Derive install root from own executable path; refuse unrecognised locations.
guard let ownPath = executablePath(pid: getpid()), ownPath.hasSuffix(executableSuffix) else {
    NSLog("apelind: refusing to start from an unrecognised path")
    exit(EX_CONFIG)
}

private let root = String(ownPath.dropLast(executableSuffix.count))
private let installRoot = root.isEmpty ? "/" : root

if CommandLine.arguments.dropFirst().first == InstallerMode.argument {
    // One install job as root, spawned by the session host with a job on
    // standard input and its transcript on standard output.
    InstallerMode.run(installRoot: installRoot, ownPath: ownPath)
}

if CommandLine.arguments.dropFirst().first == SessionLink.sessionArgument {
    SessionHost(installRoot: installRoot, ownPath: ownPath).run()
} else {
    Proxy(installRoot: installRoot, ownExecutable: ownPath).run()
}
