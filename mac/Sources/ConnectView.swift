import AgentKnobCore
import SwiftUI

/// Connects a program, any program: says what will be possible, asks for the code if needed, then connects.
package struct ConnectView: View {
    package static let windowID = "connect"

    let bridge: Bridge
    @State private var code = ""
    @Environment(\.dismissWindow) private var dismissWindow

    package init(bridge: Bridge) { self.bridge = bridge }

    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let source = bridge.connectingTo {
                if bridge.connecting == .done {
                    done(source)
                } else {
                    form(source)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        // A code typed for one program isn't valid for another.
        .onChange(of: bridge.connectingTo) { code = "" }
        .onDisappear {
            code = ""
            bridge.cancelConnecting()
        }
    }

    @ViewBuilder private func form(_ source: SourceTraits) -> some View {
        Text(tr("connect.title", source.name)).font(.headline)
        if bridge.connectingState == .incomplete {
            Label(why(source), systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
        }
        // What is being granted must be said before how to do it.
        Text(about(source)).fixedSize(horizontal: false, vertical: true)
        if needsCode(source) {
            Text(steps(source)).fixedSize(horizontal: false, vertical: true)
            // The code is as good as a password: only dots appear on screen.
            SecureField(tr("connect.field"), text: $code)
                .onSubmit { submit(source) }
        }
        if let change = bridge.settingsChange {
            Text(tr("connect.settings", (change.path as NSString).abbreviatingWithTildeInPath))
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: change.text)
                .font(.system(size: 10, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
        }
        if case .failed(let problem) = bridge.connecting {
            Label(Self.text(for: problem, source), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            if bridge.connecting == .working { ProgressView().controlSize(.small) }
            Spacer()
            Button(tr("connect.cancel"), role: .cancel) { close() }
                .keyboardShortcut(.cancelAction)
            Button(tr("connect.submit")) { submit(source) }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit(source))
        }
    }

    @ViewBuilder private func done(_ source: SourceTraits) -> some View {
        let outcome = Self.outcome(of: bridge)
        Label(outcome.title, systemImage: outcome.icon).font(.headline)
        Text(outcome.detail).fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button(tr("connect.close")) { close() }
                .keyboardShortcut(.defaultAction)
        }
    }

    /// Connecting a program always succeeds if no code is needed: how it's doing is told by its state, which can
    /// change while the window is open.
    package static func outcome(of bridge: Bridge) -> (title: String, detail: String, icon: String) {
        let name = bridge.connectingTo?.name ?? ""
        let id = bridge.connectingTo?.id ?? ""
        return switch bridge.connectingState {
        case .notRunning:
            (
                tr("connect.done.closed", name),
                tr(ifPresent: "connect.done.closed.detail.\(id)", name) ?? tr("connect.done.closed.detail"), "moon.zzz"
            )
        case .offline:
            (tr("connect.done.offline", name), tr("connect.done.offline.detail"), "exclamationmark.triangle")
        case .incompatible:
            (tr("connect.done.incompatible", name), tr("connect.error.incompatible", name), "exclamationmark.triangle")
        default:
            (tr("connect.done", name), tr("connect.done.detail"), "checkmark.circle")
        }
    }

    private func needsCode(_ source: SourceTraits) -> Bool { source.connection == .code }

    private func canSubmit(_ source: SourceTraits) -> Bool {
        let isEmpty = code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return bridge.connecting != .working && !(needsCode(source) && isEmpty)
    }

    private func submit(_ source: SourceTraits) {
        guard canSubmit(source) else { return }
        bridge.connect(with: needsCode(source) ? code : nil)
        // It can be used only once: if it doesn't work, another one is needed anyway.
        code = ""
    }

    private func close() {
        code = ""
        dismissWindow(id: Self.windowID)
    }

    // Every program has its own texts, found from its id: they are words, not rules.

    /// Why the earlier connection isn't enough.
    private func why(_ source: SourceTraits) -> String {
        tr(ifPresent: "connect.incomplete.\(source.id)", source.name) ?? tr("connect.incomplete", source.name)
    }

    /// What will be visible and possible from the knob.
    private func about(_ source: SourceTraits) -> String {
        tr(ifPresent: "connect.about.\(source.id)", source.name) ?? tr("connect.about", source.name)
    }

    /// How to create the code.
    private func steps(_ source: SourceTraits) -> String {
        tr(ifPresent: "connect.steps.\(source.id)", source.name) ?? tr("connect.steps", source.name)
    }

    package static func text(for problem: ConnectionProblem, _ source: SourceTraits) -> String {
        switch problem {
        case .invalid: tr("connect.error.invalid")
        case .rejected: tr("connect.error.rejected", source.name)
        case .unreachable: tr("connect.error.unreachable", source.name)
        case .incompatible: tr("connect.error.incompatible", source.name)
        case .notInstalled: tr("connect.error.notinstalled", source.name)
        case .settings: tr("connect.error.settings", source.name)
        case .settingsDisabled: tr("connect.error.settingsdisabled", source.name)
        case .missingPermissions(let missing, let leavesClient):
            // If the program has added new ones, the internal name is better than nothing.
            tr("connect.error.permissions", missing.map { tr(ifPresent: "permission.\($0)") ?? $0 }.formatted(.list(type: .and)))
                + (leavesClient ? " " + (tr(ifPresent: "connect.error.leftover.\(source.id)", source.name) ?? "") : "")
        case .failed: tr("connect.error.failed")
        }
    }
}
