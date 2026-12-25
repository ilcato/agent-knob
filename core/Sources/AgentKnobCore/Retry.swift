/// How long to wait between one attempt and the next: longer and longer, until a connection lasts.
struct Retry {
    private static let minimum = Duration.seconds(1)
    /// A connection that lasted longer than this was good.
    private static let stable = Duration.seconds(30)
    private let maximum: Duration
    private var next = minimum

    init(maximum: Duration = .seconds(30)) {
        self.maximum = maximum
    }

    mutating func delay(afterSessionStartedAt start: ContinuousClock.Instant) -> Duration {
        if ContinuousClock.now - start > Self.stable { next = Self.minimum }
        defer { next = min(next * 2, maximum) }
        return next
    }
}
