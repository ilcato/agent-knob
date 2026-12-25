/// How much time the computer has spent asleep since the bridge has been running.
enum SleepClock {
    private static let start = (continuous: ContinuousClock.now, awake: SuspendingClock.now)

    static var sleptTime: Duration {
        // The first clock keeps going even during sleep, the second doesn't.
        (ContinuousClock.now - start.continuous) - (SuspendingClock.now - start.awake)
    }
}
