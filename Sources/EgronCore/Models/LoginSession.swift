import Foundation

public enum LoginSession {
    /// The audit session of this process, which is the user's login session for an app started from it. A new login
    /// gets a new identifier; after a restart one can repeat, so a restart is checked separately.
    public static func id() -> String? {
        var info = auditinfo_addr()
        guard getaudit_addr(&info, Int32(MemoryLayout<auditinfo_addr>.size)) == 0 else { return nil }
        return String(info.ai_asid)
    }
}
