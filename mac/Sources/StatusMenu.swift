import AgentKnobCore
import SwiftUI

package struct StatusMenu: View {
    let bridge: Bridge
    let loginItem: LoginItem
    @Environment(\.openWindow) private var openWindow

    package init(bridge: Bridge, loginItem: LoginItem) {
        self.bridge = bridge
        self.loginItem = loginItem
    }

    package var body: some View {
        Group {
            if let status = bridge.status {
                connections(status)
                if let agents = status.agents { counts(agents) }
            } else {
                Text(bridgeText)
                if bridge.problem != nil {
                    Button(tr("menu.restart")) { bridge.start() }
                }
            }
            Divider()
            Toggle(tr("menu.login"), isOn: Binding(get: { loginItem.isOn }, set: setLogin))
            if loginItem.needsApproval {
                Button(tr("menu.login.approve")) { loginItem.openSettings() }
            }
            if bridge.status != nil {
                Button(tr("menu.key")) { replaceKey() }
            }
            if let history = bridge.answerHistory {
                Button(tr("menu.answers.history")) { NSWorkspace.shared.open(history) }
            }
            Button(tr("menu.log")) { NSWorkspace.shared.open(bridge.preparedLog()) }
            Divider()
            Button(tr("menu.quit")) { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        // The user may have changed opening at login from System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            loginItem.refresh()
        }
    }

    @ViewBuilder private func connections(_ status: BridgeStatus) -> some View {
        ForEach(status.sources) { source in
            let title = "\(source.name): \(text(for: source.state))"
            if source.traits.connection == nil {
                Text(verbatim: title)
            } else {
                Menu(title) { commands(for: source) }
            }
        }
        switch status.knobs {
        case 0: Text(tr("knob.disconnected"))
        case 1: Text(tr("knob.connected"))
        default: Text(tr("knob.several", status.knobs))
        }
    }

    /// Every program has its own submenu, with the same path: connect it, or connect it again if needed, and
    /// disconnect it.
    @ViewBuilder private func commands(for source: BridgeStatus.Source) -> some View {
        if [.notConnected, .revoked, .incomplete].contains(source.state) {
            Button(tr("menu.connect")) { connect(source) }
        }
        if source.state != .notConnected {
            Button(tr("menu.disconnect")) { disconnect(source) }
        }
    }

    @ViewBuilder private func counts(_ agents: AgentCounts) -> some View {
        Divider()
        Text(tr("agents.waiting", agents.waiting))
        if agents.error > 0 { Text(tr("agents.error", agents.error)) }
        Text(tr("agents.running", agents.running))
        if agents.done > 0 { Text(tr("agents.done", agents.done)) }
        Text(tr("agents.idle", agents.idle))
    }

    private var bridgeText: String {
        switch bridge.problem {
        case nil: tr("bridge.starting")
        case .stopped: tr("bridge.stopped")
        case .portInUse(let port): tr("bridge.port", String(port))
        case .keychain: tr("bridge.keychain")
        }
    }

    private func text(for state: SourceState) -> String {
        switch state {
        case .connecting: tr("source.connecting")
        case .online: tr("source.online")
        case .offline: tr("source.offline")
        case .notRunning: tr("source.notrunning")
        case .incompatible: tr("source.incompatible")
        case .notConnected: tr("source.notconnected")
        case .revoked: tr("source.revoked")
        case .incomplete: tr("source.incomplete")
        case .demo: tr("source.demo")
        }
    }

    private func connect(_ source: BridgeStatus.Source) {
        bridge.prepare(for: source.traits)
        openWindow(id: ConnectView.windowID)
        // An app without a Dock icon doesn't come to the front by itself.
        NSApp.activate(ignoringOtherApps: true)
    }

    private func disconnect(_ source: BridgeStatus.Source) {
        // What gets lost depends on the program.
        let detail = tr(ifPresent: "disconnect.detail.\(source.id)", source.name) ?? tr("disconnect.detail")
        guard show(tr("disconnect.title", source.name), detail, confirm: tr("disconnect.confirm")) else { return }
        Task {
            do {
                try await bridge.disconnect(source)
            } catch let error as ConnectionError where error.problem == .settings {
                // The bridge no longer follows it; something was left in its settings.
                show(tr("disconnect.leftover", source.name), tr("disconnect.leftover.detail"))
            } catch {
                show(tr("disconnect.failed", source.name), String(describing: error))
            }
        }
    }

    private func setLogin(_ on: Bool) {
        do {
            try loginItem.set(on)
        } catch {
            show(tr("login.failed"), error.localizedDescription)
        }
    }

    private func replaceKey() {
        guard show(tr("key.title"), tr("key.detail"), confirm: tr("key.confirm")) else { return }
        do {
            try bridge.replaceKnobKey()
            show(tr("key.done"), tr("key.done.detail"))
        } catch {
            show(tr("key.failed"), String(describing: error))
        }
    }

    /// A window with a message. With `confirm` it also asks for a confirmation: true if it comes.
    @discardableResult
    private func show(_ title: String, _ detail: String, confirm: String? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        if let confirm {
            alert.addButton(withTitle: confirm)
            alert.addButton(withTitle: tr("key.cancel"))
        }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
