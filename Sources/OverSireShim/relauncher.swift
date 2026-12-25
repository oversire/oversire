import AppKit

/// Starts a detached script that outlives this process, then quits the shim.
struct Relauncher {
    let appURL: URL

    /// The script gets the pid, the app path, then `args`. `started` runs before the shim quits.
    @MainActor
    func relaunch(script: String, args: [String], started: () -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", "\(getpid())", appURL.path] + args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        started()
        NSApp.terminate(nil)
    }
}
