import AppKit

/// Only one menu bar Dabber may run. A second one would take the session the first one is recording for one left by a
/// crash: launch recovery finalizes every work folder without `finalize` in its manifest, deletes its CAFs and moves
/// it to the output folder, so the first one goes on writing into files that are gone.
public enum SingleInstance {
    /// Called before anything else in the menu bar app. If another Dabber runs, brings it forward and returns true;
    /// the caller then exits before it recovers or records anything. Two copies started in the same instant may both
    /// see the other and both exit; that costs a second click, never a recording.
    @MainActor public static func handOver() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
        guard let pid = other(than: getpid(), among: running.map(\.processIdentifier)),
              let app = running.first(where: { $0.processIdentifier == pid })
        else { return false }
        app.activate()
        return true
    }

    static func other(than own: pid_t, among pids: [pid_t]) -> pid_t? { pids.first { $0 != own } }
}
