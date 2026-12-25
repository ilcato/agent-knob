// Tests the menu with the real bridge, without opening it in the menu bar. Run it with mac/test.sh.
import AgentKnobCore
import AgentKnobMac
import AppKit
import Security
import SwiftUI

/// Menu texts as the user sees them, without the separators.
@MainActor func titles(_ menu: NSMenu) -> [String] {
    menu.update()
    return menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title)
}

/// The items of a program's submenu; empty if it doesn't exist.
@MainActor func commands(_ menu: NSMenu, _ program: String) -> [String] {
    menu.update()
    return menu.items.first { $0.title.hasPrefix("\(program): ") }?.submenu.map(titles) ?? []
}

@MainActor func check(_ what: String, _ condition: Bool) {
    guard condition else {
        print("✖ \(what)")
        exit(1)
    }
    print("✔ \(what)")
}

@MainActor func until(_ what: String, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(10)
    while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    check(what, condition())
}

@MainActor func makeMenu(_ bridge: Bridge) -> NSMenu {
    NSHostingMenu(rootView: StatusMenu(bridge: bridge, loginItem: LoginItem()))
}

@MainActor func testMenu() async {
    let port = ProcessInfo.processInfo.environment["KNOB_PORT"]!
    let off = ["Open at Login", "Show Log", "Quit Agent Knob"]
    let on = ["Open at Login", "Replace Knob Key…", "Show Log", "Quit Agent Knob"]

    let demo = Bridge(demo: true)
    let menu = makeMenu(demo)
    await until("at startup it says it is starting") { titles(menu) == ["Starting…"] + off }
    demo.start()
    await until("in demo mode it shows source, knob and agents") {
        titles(menu) == [
            "Demo: Sample data", "Knob: Not connected", "Waiting for you: 0", "Working: 2", "Idle: 1",
        ] + on
    }
    await until("without a knob the icon is empty") { MenuBarIcon.symbol(for: demo) == "dial.medium" }
    await until("it follows the agents as they change") { titles(menu).contains("Waiting for you: 1") }

    let second = Bridge(demo: true)
    let secondMenu = makeMenu(second)
    second.start()
    await until("if the port is in use it says so") {
        titles(secondMenu) == ["Port \(port) is in use, maybe by another bridge", "Restart Now"] + off
            && MenuBarIcon.symbol(for: second) == "exclamationmark.triangle"
    }
    demo.stop()
    await until("a stopped bridge frees the port, and the other one restarts by itself") {
        titles(secondMenu).first == "Demo: Sample data" && MenuBarIcon.symbol(for: second) == "dial.medium"
    }
    second.stop()
    await second.waitUntilStopped()

    await testConnecting(on: on)
}

/// T3, from the first start: no program connected.
@MainActor func testConnecting(on: [String]) async {
    let bridge = Bridge(demo: false)
    let menu = makeMenu(bridge)
    bridge.start()
    await until("at first every program can be connected, and none is") {
        titles(menu) == [
            "T3 Code: Not connected", "Codex: Not connected", "Claude Code: Not connected", "Knob: Not connected",
        ] + on && MenuBarIcon.symbol(for: bridge) == "exclamationmark.triangle"
    }
    check("with the same command for all of them",
        ["T3 Code", "Codex", "Claude Code"].allSatisfy { commands(menu, $0) == ["Connect…"] })
    check("without answers there is no log to open", bridge.answerHistory == nil)

    bridge.prepare(for: bridge.status!.sources[0].traits)
    // If it went away, it would be like closing the window: the connection would be canceled.
    let view = window(bridge)
    check("the code is typed in a field that doesn't show it", fields(in: view).map { $0 is NSSecureTextField } == [true])
    bridge.connect(with: "http://127.0.0.1/pair")
    await until("it recognizes a link without a code") { bridge.connecting == .failed(.invalid) }
    bridge.connect(with: "SECRET-CODE")
    await until("it says if T3 isn't running") { bridge.connecting == .failed(.unreachable) }
    // The window moves on to another program: the T3 outcome must not appear there.
    let t3 = bridge.status!.sources[0].traits
    bridge.connect(with: "A-SECRET-CODE")
    bridge.prepare(for: otherTraits)
    try? await Task.sleep(for: .milliseconds(300))
    check("opening the window for another program cancels the earlier one", bridge.connecting == .idle)
    bridge.prepare(for: t3)
    bridge.connect(with: "OTHER-SECRET-CODE")
    bridge.cancelConnecting()
    try? await Task.sleep(for: .milliseconds(300))
    withExtendedLifetime(view) {}
    check("if the window is closed the connection is canceled", bridge.connecting == .idle)
    let log = (try? String(contentsOf: bridge.preparedLog(), encoding: .utf8)) ?? ""
    check("the code doesn't end up in the log", log.contains("T3 Code not connected") && !log.contains("SECRET"))
    bridge.stop()
    await bridge.waitUntilStopped()
}

/// A fake program listening on a local socket, with WebSocket and JSON-RPC: to each method it gives that
/// reply, or an error if it doesn't know it.
@MainActor func listen(on socket: String, _ replies: [String: String]) -> Process {
    try? FileManager.default.createDirectory(
        at: URL(filePath: socket).deletingLastPathComponent(), withIntermediateDirectories: true)
    let fake = Process()
    fake.executableURL = URL(filePath: "/usr/bin/python3")
    fake.arguments = [
        "-I", "-c",
        """
        import base64, hashlib, json, os, socket, sys, threading
        replies = json.loads(sys.argv[2])
        real = os.environ["KNOB_TEST_FOLDER"] + "/s" + str(os.getpid())
        server = socket.socket(socket.AF_UNIX); server.bind(real); server.listen()
        if os.path.lexists(sys.argv[1]): os.remove(sys.argv[1])
        os.symlink(real, sys.argv[1])
        def serve(peer):
            stream = peer.makefile("rb")
            head = {}
            for line in iter(stream.readline, b"\\r\\n"):
                name, _, value = line.decode().partition(": "); head[name.lower()] = value.strip()
            key = head["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
            accept = base64.b64encode(hashlib.sha1(key.encode()).digest()).decode()
            peer.sendall(("HTTP/1.1 101 OK\\r\\nUpgrade: websocket\\r\\nConnection: Upgrade\\r\\nSec-WebSocket-Accept: " + accept + "\\r\\n\\r\\n").encode())
            while True:
                first = stream.read(2)
                if len(first) < 2: return
                size = first[1] & 127
                if size == 126: size = int.from_bytes(stream.read(2), "big")
                mask = stream.read(4); data = bytes(b ^ mask[i % 4] for i, b in enumerate(stream.read(size)))
                if first[0] & 15 != 1: continue
                message = json.loads(data)
                if "id" not in message: continue
                reply = {"id": message["id"]}
                if message["method"] in replies: reply["result"] = replies[message["method"]]
                else: reply["error"] = {"code": -32600, "message": "?"}
                text = json.dumps(reply).encode()
                peer.sendall(bytes([129, 126]) + len(text).to_bytes(2, "big") + text)
        while True: threading.Thread(target=serve, args=(server.accept()[0],), daemon=True).start()
        """, socket, "{\(replies.map { "\"\($0)\":\($1)" }.joined(separator: ","))}",
    ]
    try? fake.run()
    return fake
}

/// Codex: a program without a code follows the same path as T3. The sockets are test ones: the user's are not
/// opened.
@MainActor func testCodex() async {
    let before = installed()
    let socket = ProcessInfo.processInfo.environment["CODEX_HOME"]! + "/app-server-control/app-server-control.sock"
    let session = #"{"id":"s","preview":"Prices","cwd":"/shop","status":{"type":"active","activeFlags":[]}}"#
    let name = "Codex"
    let replies = [
        "initialize": #"{"userAgent":"codex-tui/0.180.0"}"#, "thread/loaded/list": #"{"data":["s"]}"#,
        "thread/read": #"{"thread":\#(session),"readState":null}"#, "thread/turns/list": #"{"data":[]}"#,
    ]
    var bridge = Bridge(demo: false)
    var menu = makeMenu(bridge)
    func state() -> String? { titles(menu).first { $0.hasPrefix("\(name): ") }.map { String($0.dropFirst(name.count + 2)) } }
    bridge.start()
    await until("\(name) doesn't connect by itself") { state() == "Not connected" }
    let source = bridge.status!.sources.first { $0.name == name }!
    bridge.prepare(for: source.traits)
    let view = window(bridge)
    check("\(name): the window is the same, without the code", fields(in: view).isEmpty)
    if let folder = ProcessInfo.processInfo.environment["KNOB_TEST_IMAGES"] { save(view, to: "\(folder)/window-\(source.id).png") }
    bridge.connect()
    await until("\(name): it connects even if it is closed, and says so") {
        bridge.connecting == .done && state() == "Not running" && bridge.connectingState == .notRunning
    }
    withExtendedLifetime(view) {}
    check("\(name): inside there are only its own commands", commands(menu, name) == ["Disconnect…"])
    check("\(name): once something is connected, nothing else is needed", MenuBarIcon.symbol(for: bridge) == "dial.medium")
    check("\(name): the window also says it is closed, and how to open it",
        ConnectView.outcome(of: bridge).title == "\(name) isn’t running" && ConnectView.outcome(of: bridge).detail == "Open “codex” in a terminal: Agent Knob connects by itself.")
    var fake = listen(on: socket, replies)
    await until("\(name): when it opens, its agents are counted") { state() == "Connected" && titles(menu).contains("Working: 1") }
    check("\(name): and the window says it is connected", ConnectView.outcome(of: bridge).title == "Connected to \(name)")
    fake.terminate()
    fake.waitUntilExit()
    await until("\(name): if it closes it isn't an error") { state() == "Not running" }
    // It responds, but not as expected.
    fake = listen(on: socket, [:])
    await until("\(name): a different version is recognized") { bridge.connectingState == .incompatible }
    check("\(name): and the window says so", ConnectView.outcome(of: bridge).title == "Couldn’t read \(name)")
    fake.terminate()
    fake.waitUntilExit()
    bridge.stop()
    await bridge.waitUntilStopped()
    // With the bridge stopped it can't be disconnected: whoever asks for it must know.
    do {
        try await bridge.disconnect(.init(source.traits, state: .online))
        check("\(name): with the bridge stopped it doesn't disconnect silently", false)
    } catch {
        check("\(name): with the bridge stopped it says it didn't disconnect it", "\(error)".hasPrefix("The bridge stopped"))
    }

    bridge = Bridge(demo: false)
    menu = makeMenu(bridge)
    bridge.start()
    await until("\(name): the choice stays even after a restart") { state() == "Not running" }
    try? await bridge.disconnect(bridge.status!.sources.first { $0.name == name }!)
    await until("\(name): disconnected, it goes back to how it was at first") {
        state() == "Not connected" && commands(menu, name) == ["Connect…"]
    }
    bridge.stop()
    await bridge.waitUntilStopped()
    check("connecting and disconnecting doesn't touch the choices of the installed app", installed() == before)
}

/// Claude Code is connected by adding a hook to its settings: the user sees it first. Command and
/// settings are test ones.
@MainActor func testClaude() async throws {
    let environment = ProcessInfo.processInfo.environment
    let settings = URL(filePath: environment["CLAUDE_CONFIG_DIR"]! + "/settings.json")
    let command = URL(filePath: environment["KNOB_TEST_FOLDER"]! + "/bin/claude")
    func read() -> String { (try? String(contentsOf: settings, encoding: .utf8)) ?? "" }
    let session = #"{"pid":\#(getpid()),"cwd":"/shop","kind":"interactive","startedAt":1,"sessionId":"s","name":"Prices","status":"busy"}"#
    try Data("#!/bin/sh\n[ \"$*\" = \"agents --json --all\" ] && echo '[\(session)]'\n".utf8).write(to: command)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
    let original = "{\n  \"model\": \"opus\"\n}\n"
    try Data(original.utf8).write(to: settings)

    var bridge = Bridge(demo: false)
    var menu = makeMenu(bridge)
    func state() -> String? { titles(menu).first { $0.hasPrefix("Claude Code: ") }.map { String($0.dropFirst("Claude Code: ".count)) } }
    bridge.start()
    await until("Claude Code doesn't connect by itself") { state() == "Not connected" }
    let source = bridge.status!.sources.first { $0.name == "Claude Code" }!
    bridge.prepare(for: source.traits)
    let change = bridge.settingsChange
    let helper = Bundle.main.bundlePath + "/Contents/Helpers/agent-knob-claude-hook"
    check("Claude Code: before connecting it you can see what gets added, and where",
        change?.path == settings.path && change?.text.contains(helper) == true && read() == original)
    check("Claude Code: the hook program is in the app", FileManager.default.isExecutableFile(atPath: helper))
    let view = window(bridge)
    check("Claude Code: no code is needed", fields(in: view).isEmpty)
    if let folder = environment["KNOB_TEST_IMAGES"] { save(view, to: "\(folder)/window-claude.png") }

    try Data("{,}".utf8).write(to: settings)
    bridge.connect()
    await until("Claude Code: if the settings can't be read they aren't touched") { bridge.connecting == .failed(.settings) && read() == "{,}" }
    try Data(original.utf8).write(to: settings)
    bridge.connect()
    await until("Claude Code: connected, its sessions are counted") {
        bridge.connecting == .done && state() == "Connected" && titles(menu).contains("Working: 1")
    }
    withExtendedLifetime(view) {}
    check("Claude Code: only the hook was added", read().hasPrefix("{\n  \"model\": \"opus\",\n  \"hooks\"") && read().contains(helper))
    check("Claude Code: inside there are only its own commands", commands(menu, "Claude Code") == ["Disconnect…"])
    // The real hook, as Claude Code starts it: for a session that doesn't exist it exits right away, saying nothing.
    let hook = Process()
    hook.executableURL = URL(filePath: "/bin/sh")
    let line = ((try? JSONSerialization.jsonObject(with: Data(read().utf8))) as? [String: Any])
        .flatMap { ($0["hooks"] as? [String: Any])?["PermissionRequest"] as? [[String: Any]] }?
        .first.flatMap { ($0["hooks"] as? [[String: Any]])?.first?["command"] as? String }
    hook.arguments = ["-c", line ?? "exit 5"]
    hook.environment = ["CLAUDE_CODE_ENTRYPOINT": "cli"]
    let (input, output) = (Pipe(), Pipe())
    (hook.standardInput, hook.standardOutput) = (input, output)
    try hook.run()
    input.fileHandleForWriting.write(Data(#"{"session_id":"other","tool_name":"Bash","tool_input":{"command":"ls"}}"#.utf8))
    try input.fileHandleForWriting.close()
    await until("Claude Code: the hook starts and exits without deciding") { !hook.isRunning }
    check("Claude Code: and without errors", hook.terminationStatus == 0 && output.fileHandleForReading.readDataToEndOfFile().isEmpty)
    bridge.stop()
    await bridge.waitUntilStopped()

    bridge = Bridge(demo: false)
    menu = makeMenu(bridge)
    bridge.start()
    await until("Claude Code: the choice stays even after a restart") { state() == "Connected" }
    try Data(original.utf8).write(to: settings)
    await until("Claude Code: if the hook disappears it says so, and it can be connected again") {
        state() == "Needs connecting again" && commands(menu, "Claude Code") == ["Connect…", "Disconnect…"]
    }
    bridge.prepare(for: source.traits)
    bridge.connect()
    await until("Claude Code: connected again") { state() == "Connected" && read() != original }
    try await bridge.disconnect(source)
    await until("Claude Code: disconnected, the settings go back to how they were") { state() == "Not connected" && read() == original }
    for problem in [ConnectionProblem.notInstalled, .settings, .settingsDisabled] {
        check("Claude Code: every error has its own text", ConnectView.text(for: problem, source.traits).contains("Claude Code"))
    }
    bridge.stop()
    await bridge.waitUntilStopped()
}

/// What the user has connected in the installed app: the tests don't change it.
@MainActor func installed() -> [String] {
    UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix("connected.") }.sorted()
}

/// Which programs without credentials the user has connected.
@MainActor func testConnections() {
    let before = installed()
    let suite = ProcessInfo.processInfo.environment["KNOB_TEST_FOLDER"]! + "/first.preferences"
    func connections() -> ConnectionPreferences { ConnectionPreferences(UserDefaults(suiteName: suite)!) }
    check("at first nothing is connected", !connections().isConnected("other"))
    connections().remember("other", isConnected: true)
    check("what gets connected stays connected, and only that",
        connections().isConnected("other") && !connections().isConnected("third"))
    connections().remember("other", isConnected: false)
    check("if it is then disconnected, it stays disconnected", !connections().isConnected("other"))
    check("the test choices don't end up among those of the installed app", installed() == before)
}

/// What the user hasn't connected, or is closed, doesn't count as missing.
@MainActor func testIcon() {
    func symbol(_ t3: SourceState, _ other: SourceState, _ third: SourceState = .notConnected) -> String {
        var status = BridgeStatus(sources: [
            .init(t3Traits, state: t3), .init(otherTraits, state: other), .init(thirdTraits, state: third),
        ])
        status.knobs = 1
        return MenuBarIcon.symbol(for: Bridge(showing: status))
    }
    check("a program that is closed or not connected doesn't change the icon",
        [.notConnected, .notRunning, .online].allSatisfy { symbol(.online, $0, $0) == "dial.medium.fill" })
    check("not even if it is T3", symbol(.notConnected, .online) == "dial.medium.fill")
    check("one that isn't responding shows", symbol(.offline, .online) == "dial.medium" && symbol(.online, .offline) == "dial.medium")
    check("attention is needed if an access is missing, or nothing is connected",
        symbol(.revoked, .online) == "exclamationmark.triangle"
            && symbol(.incomplete, .online) == "exclamationmark.triangle" && symbol(.online, .incompatible) == "exclamationmark.triangle"
            && symbol(.notConnected, .notConnected) == "exclamationmark.triangle")
}

let t3Traits = SourceTraits(id: "t3", name: "T3 Code", shortName: "T3", connection: .code, isControllable: true)
/// A program that connects without a code, and that can't be answered.
let otherTraits = SourceTraits(id: "other", name: "Other", connection: .localSocket)
let thirdTraits = SourceTraits(id: "third", name: "Third", connection: .localSocket)

/// A program's submenu and the connection window, in the possible states.
@MainActor func testCommands() {
    func shown(_ state: SourceState, _ traits: SourceTraits = t3Traits) -> [String] {
        let menu = makeMenu(Bridge(showing: BridgeStatus(sources: [.init(traits, state: state)])))
        return [titles(menu)[0]] + commands(menu, traits.name)
    }
    check("when connected, it can only be disconnected", shown(.online) == ["T3 Code: Connected", "Disconnect…"])
    check("even if the program isn't running", shown(.offline) == ["T3 Code: Not responding", "Disconnect…"])
    check("without all the permissions it says so, and it can be connected again",
        shown(.incomplete) == ["T3 Code: Permissions incomplete, connect it again", "Connect…", "Disconnect…"])
    check("and the same if T3 no longer recognizes the bridge",
        shown(.revoked) == ["T3 Code: Needs connecting again", "Connect…", "Disconnect…"])
    check("a program that can't be answered has the same commands",
        shown(.online, otherTraits) == ["Other: Connected", "Disconnect…"])
    let demo = makeMenu(Bridge(showing: BridgeStatus(sources: [.init(SourceTraits(id: "demo", name: "Demo"), state: .demo)])))
    check("the demo has nothing to connect", commands(demo, "Demo") == [] && titles(demo).first == "Demo: Sample data")

    // A program the app doesn't know: what the source declares is enough.
    let other = SourceTraits(id: "other", name: "Other", connection: .code)
    let menu = makeMenu(Bridge(showing: BridgeStatus(sources: [.init(other, state: .online)])))
    check("another program already has its commands", commands(menu, "Other") == ["Disconnect…"])
    let bridge = Bridge(showing: BridgeStatus())
    bridge.prepare(for: other)
    check("and its window", fields(in: window(bridge)).map { $0 is NSSecureTextField } == [true])

    func text(_ missing: [String], leavesClient: Bool) -> String {
        ConnectView.text(for: .missingPermissions(missing, leavesClient: leavesClient), t3Traits)
    }
    let (view, operate) = ("“View environment”", "“Operate tasks”")
    let noOperate = text(["orchestration:operate"], leavesClient: true)
    check("for an incomplete code it says which permission is missing", noOperate.contains(operate) && !noOperate.contains(view))
    let noView = text(["orchestration:read"], leavesClient: true)
    check("whichever it is", noView.contains(view) && !noView.contains(operate))
    check("it wants a new one, and in T3 there is a client to delete",
        [noOperate, noView].allSatisfy { $0.contains("Create a new one") && $0.contains("unused “agent-knob” client in T3 Code") })
    let none = text(["orchestration:read", "orchestration:operate"], leavesClient: false)
    check("if both are missing there is nothing to delete",
        none.contains(view) && none.contains(operate) && !none.contains("unused"))

    // To look at the windows without opening them.
    if let folder = ProcessInfo.processInfo.environment["KNOB_TEST_IMAGES"] {
        for (name, source, state) in [
            ("t3", t3Traits, SourceState.notConnected), ("t3-incomplete", t3Traits, .incomplete),
        ] {
            let bridge = Bridge(showing: BridgeStatus(sources: [.init(source, state: state)]))
            bridge.prepare(for: source)
            save(window(bridge), to: "\(folder)/window-\(name).png")
        }
    }

    check("the log has type, decision and outcome",
        Bridge.line(for: AnswerRecord(source: "t3", kind: "command", decision: "accept", outcome: .accepted))
            == "t3 command accept: accepted")
    check("even when something is missing",
        Bridge.line(for: AnswerRecord(source: nil, kind: "question", decision: nil, outcome: .resolved))
            == "- question -: resolved")
    check("and for a stopped agent",
        Bridge.line(for: AnswerRecord(source: "t3", kind: "stop", decision: nil, outcome: .accepted))
            == "t3 stop -: accepted")
}

/// The content of the connection window, without opening it.
@MainActor func window(_ bridge: Bridge) -> NSView {
    let view = NSHostingView(rootView: ConnectView(bridge: bridge).background(.white).colorScheme(.light))
    view.frame.size = view.fittingSize
    view.layoutSubtreeIfNeeded()
    return view
}

@MainActor func save(_ view: NSView, to path: String) {
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: image)
    try? image.representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
}

/// The fields that can be typed in.
@MainActor func fields(in view: NSView) -> [NSTextField] {
    ((view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + view.subviews.flatMap(fields)
}

/// The Keychain of the tests is a temporary file: the user's isn't touched.
@MainActor func testKeychain() throws {
    let folder = URL(filePath: ProcessInfo.processInfo.environment["KNOB_TEST_FOLDER"]!)
    var reference: SecKeychain?
    let password = "tests"
    SecKeychainSetUserInteractionAllowed(false)
    guard SecKeychainCreate(folder.appending(path: "tests.keychain").path, 5, password, false, nil, &reference) == 0,
        let reference
    else { return check("it creates a test Keychain", false) }
    defer { SecKeychainDelete(reference) }
    let keychain = { KeychainStore(keychain: .init(reference)) }
    func location(_ environment: [String: String] = [:]) -> any ConfigStore {
        ConfigLocation.store(environment: environment, keychain: keychain())
    }

    func exists(_ account: String) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: KeychainStore.service, kSecAttrAccount: account,
            kSecMatchSearchList: [reference] as CFArray,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    check("it uses the Keychain", location() is KeychainStore)
    check("a file given in the environment counts more", location(["AGENT_KNOB_CONFIG": "/other"]) is FileConfigStore)

    let store = location()
    let first = try store.knobKey()
    check("at the first start it creates the key", KnobKey.isValid(first) && keychain().currentKnobKey() == nil)
    check("and then it stays the same", try keychain().knobKey() == first)

    let t3 = """
        {"url":"http://127.0.0.1:3773","environmentId":"env","privateKey":{"kty":"EC","x":"x","y":"y",
        "crv":"P-256","d":"d"},"accessToken":"token","expiresAt":1800000000000.5,
        "scopes":["orchestration:read","orchestration:operate"]}
        """
    let credentials = try JSONDecoder().decode(T3Credentials.self, from: Data(t3.utf8))
    try store.save(credentials)
    check("connecting T3 leaves the key alone", try keychain().credentials() == credentials && keychain().knobKey() == first)

    try store.replaceKnobKey()
    let replaced = try store.knobKey()
    check("the new key also counts for the bridge already running, and the pairing stays",
        try replaced != first && KnobKey.isValid(replaced) && store.currentKnobKey() == replaced
            && keychain().knobKey() == replaced && keychain().credentials() == credentials)
    var renewed = credentials
    renewed.accessToken = "token-renewed"
    check("a renewal doesn't touch the key",
        try store.replace(credentials, with: renewed) && keychain().knobKey() == replaced
            && keychain().credentials()?.accessToken == "token-renewed")
    var paired = credentials
    paired.accessToken = "token-new"
    try store.save(paired)
    check("a new connection takes the place of the previous one", try keychain().credentials() == paired)
    check("and a renewal of the old one doesn't put it back", try !store.replace(credentials, with: renewed) && store.credentials() == paired)
    try store.removeCredentials()
    try store.removeCredentials()
    check("disconnecting T3 removes its item and leaves the key",
        try !exists("t3") && store.credentials() == nil && keychain().credentials() == nil && keychain().knobKey() == replaced)
    check("and a renewal in flight doesn't connect it again", try !store.replace(paired, with: renewed) && !exists("t3"))

    SecKeychainLock(reference)
    let denied = keychain()
    check("if access is denied it doesn't create another key", (try? denied.knobKey()) == nil && exists("knob-key"))
    password.withCString { _ = SecKeychainUnlock(reference, 5, $0, true) }
    check("and the earlier key is still there", try keychain().knobKey() == replaced)
}

Task { @MainActor in
    do { try testKeychain() } catch { check("Keychain: \(error)", false) }
    testCommands()
    testIcon()
    testConnections()
    await testMenu()
    await testCodex()
    do { try await testClaude() } catch { check("Claude Code: \(error)", false) }
    exit(0)
}
NSApplication.shared.run()
