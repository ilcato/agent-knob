import Foundation

/// Fake data to try the knob without any program: a sequence of scenes that repeats.
public final class DemoSource: AgentSource {
    public nonisolated let traits = SourceTraits(id: "demo", name: "Demo")
    private let interval: Duration

    public nonisolated init(interval: Duration = .seconds(8)) {
        self.interval = interval
    }

    public func run(reportingTo reporter: SourceReporter) async {
        reporter.changed(to: .demo)
        var index = 0
        while !Task.isCancelled {
            let scene = Self.scenes[index % Self.scenes.count](ISODate.now())
            reporter.publish(.demo, threads: scene.threads, waiting: scene.waiting)
            index += 1
            try? await Task.sleep(for: interval)
        }
    }

    private typealias Scene = @BridgeActor (_ now: String) -> (threads: [ThreadSummary], waiting: [WaitingItem])

    private static let scenes: [Scene] = [
        { _ in ([login(.running), migration(.running), docs(.idle)], []) },
        { now in ([login(.waiting), migration(.running), docs(.idle)], [approval(now)]) },
        { now in ([login(.waiting), migration(.waiting), docs(.idle)], [approval(now), question(now)]) },
        { now in ([login(.running), migration(.waiting), docs(.running)], [question(now)]) },
        { _ in ([login(.done), migration(.running), docs(.running)], []) },
        { _ in ([login(.done), migration(.running), docs(.error)], []) },
    ]

    private static func login(_ status: ThreadStatus) -> ThreadSummary {
        let isDone = status == .done
        return ThreadSummary(
            id: "demo-1", project: "shop", title: "Fix sign-in with Google", provider: "claude",
            status: status, unread: isDone ? true : nil,
            lastMessage: isDone ? "I fixed the sign-in and added two tests." : nil,
            durationMs: isDone ? 12 * 60_000 : nil)
    }

    private static func migration(_ status: ThreadStatus) -> ThreadSummary {
        ThreadSummary(
            id: "demo-2", project: "api", title: "Move to Go: faster, half the memory", provider: "codex",
            status: status)
    }

    private static func docs(_ status: ThreadStatus) -> ThreadSummary {
        ThreadSummary(
            id: "demo-3", project: "website", title: "Rewrite the documentation", provider: "opencode",
            status: status,
            statusDetail: status == .error ? "Usage limit reached: try again later" : nil)
    }

    private static func approval(_ createdAt: String) -> WaitingItem {
        .approval(
            requestId: "demo-r1", threadId: "demo-1", createdAt: createdAt, kind: "command",
            summary: "pnpm test --filter api -- --runInBand",
            detail: "pnpm test --filter api -- --runInBand",
            reason: "Checks that Google sign-in still works after the token has expired.",
            options: [
                ApprovalOption(decision: "accept"),
                ApprovalOption(decision: "acceptForSession"),
                ApprovalOption(
                    label: "Always allow pnpm test", decision: "acceptAlways",
                    warning: "Applies to every similar command"),
                ApprovalOption(decision: "decline"),
            ],
            readOnly: true)
    }

    private static func question(_ createdAt: String) -> WaitingItem {
        .question(
            requestId: "demo-r2", threadId: "demo-2", createdAt: createdAt,
            questions: [
                Question(
                    id: "db", header: "Database",
                    question: "Which database should the new version use?",
                    options: [
                        QuestionOption(label: "PostgreSQL", description: "Same as today: no data migration"),
                        QuestionOption(label: "SQLite", description: "A single file, easier to deploy"),
                        QuestionOption(label: "You decide"),
                    ])
            ],
            readOnly: true)
    }
}
