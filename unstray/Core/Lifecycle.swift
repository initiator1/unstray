import Foundation
import ServiceManagement

/// Starting with the Mac, and noticing when macOS has changed underneath us.
enum Lifecycle {

    // MARK: - Start with the Mac

    /// An app that only helps when it is running should run without being asked.
    static var launchesAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Make one request per profile. Keep the same key on upgrades so a
    /// person who disabled login never gets registered again.
    static func enableLaunchAtLoginOnce(
        defaults: UserDefaults = .standard,
        status: () -> SMAppService.Status = { SMAppService.mainApp.status },
        register: () throws -> Void = { try SMAppService.mainApp.register() },
        log: (String, [String: Any]) -> Void = RepairLog.write
    ) {
        let key = "us.didOfferLaunchAtLogin"
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)

        do {
            let initial = status()
            if initial != .enabled && initial != .requiresApproval {
                try register()
            }
            // Registration can return normally while macOS awaits approval.
            let actual = status()
            switch actual {
            case .enabled:
                log("launch_at_login_enabled", [:])
            case .requiresApproval:
                log("launch_at_login_requires_approval", [:])
            default:
                log("launch_at_login_failed", ["wanted": true, "status": actual.rawValue])
            }
        } catch {
            log("launch_at_login_failed", ["wanted": true, "error": "\(error)"])
        }
    }

    // MARK: - Noticing a macOS update
    //
    // This is the whole reason the app exists. `spans-displays` turned itself
    // off during a Tahoe update, blacked out two screens, and stranded five
    // things off the edge of everything. Nobody touched it, and macOS never
    // said a word. So: remember the version we last saw, and when it changes,
    // look again — that is exactly the moment settings drift.

    private static let versionKey = "us.lastSeenOSVersion"

    static var currentOSVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// The version we saw last time, or nil on a first run.
    static var lastSeenOSVersion: String? {
        UserDefaults.standard.string(forKey: versionKey)
    }

    /// True when macOS has changed since we last looked. Records the new
    /// version as a side effect, so this reports true exactly once per update.
    static func didOSUpdateSinceLastRun() -> Bool {
        let now = currentOSVersion
        defer { UserDefaults.standard.set(now, forKey: versionKey) }
        guard let last = lastSeenOSVersion else { return false }  // first run is not an update
        guard last != now else { return false }
        RepairLog.write(event: "os_updated", detail: ["from": last, "to": now])
        return true
    }
}
