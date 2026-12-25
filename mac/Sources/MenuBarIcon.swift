import SwiftUI

/// Triangle: it needs you to do something. Filled knob: everything is connected. Empty: something is missing.
/// The number says how many agents need you.
package struct MenuBarIcon: View {
    let bridge: Bridge

    package init(bridge: Bridge) { self.bridge = bridge }

    package var body: some View {
        let waiting = bridge.status?.agents?.waiting ?? 0
        HStack {
            Image(systemName: Self.symbol(for: bridge))
            if waiting > 0 { Text(verbatim: "\(waiting)") }
        }
        .accessibilityLabel(tr("app.name"))
    }

    package static func symbol(for bridge: Bridge) -> String {
        if bridge.needsAttention { return "exclamationmark.triangle" }
        return bridge.isFullyConnected ? "dial.medium.fill" : "dial.medium"
    }
}
