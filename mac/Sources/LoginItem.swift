import Observation
import ServiceManagement

/// Opening automatically at login. macOS holds the real state: the user can also change it from
/// System Settings → General → Login Items.
@MainActor @Observable
package final class LoginItem {
    private(set) var status = SMAppService.mainApp.status

    package init() {}

    /// On for the app, even if macOS is still waiting for the user's consent.
    var isOn: Bool { status == .enabled || status == .requiresApproval }
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    func set(_ on: Bool) throws {
        defer { refresh() }
        if on {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
