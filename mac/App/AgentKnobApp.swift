import AgentKnobMac
import SwiftUI

/// Menu bar icon that keeps the agent-knob bridge running and shows its state.
///
/// With `--demo` it shows sample data.
@main
struct AgentKnobApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            StatusMenu(bridge: delegate.bridge, loginItem: delegate.loginItem)
        } label: {
            MenuBarIcon(bridge: delegate.bridge)
        }

        Window(tr("app.name"), id: ConnectView.windowID) {
            ConnectView(bridge: delegate.bridge)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let bridge = Bridge(demo: CommandLine.arguments.contains("--demo"))
    let loginItem = LoginItem()

    func applicationDidFinishLaunching(_ notification: Notification) {
        bridge.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        bridge.stop()
    }
}
