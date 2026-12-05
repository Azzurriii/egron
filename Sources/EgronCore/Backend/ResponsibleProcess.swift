import Foundation
import Darwin

/// The application macOS holds responsible for a process, for example the terminal a command line tool runs in.
/// Shown next to an alert for information only: rules never match on it.
public enum ResponsibleProcess {
    private typealias Lookup = @convention(c) (pid_t) -> pid_t

    /// libsystem's responsibility lookup is not in the SDK, so it is resolved at run time and may be missing.
    private static let lookup: Lookup? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Lookup.self) }

    /// Nil when the process is responsible for itself or the answer is unknown.
    public static func pid(for pid: Int32) -> Int32? {
        guard let lookup else { return nil }
        let responsible = lookup(pid)
        return responsible > 1 && responsible != pid ? responsible : nil
    }
}
