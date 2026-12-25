import Foundation

enum ISODate {
    /// Epoch milliseconds, like JavaScript's Date.parse: NaN if the date isn't valid.
    static func milliseconds(_ text: String) -> Double {
        let date =
            (try? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)))
            ?? (try? Date(text, strategy: .iso8601))
        guard let date else { return .nan }
        return (date.timeIntervalSince1970 * 1000).rounded()
    }

    /// Like `milliseconds`; nil if the date isn't valid.
    static func parse(_ text: String) -> Double? {
        let value = milliseconds(text)
        return value.isNaN ? nil : value
    }

    static func now() -> String { text(Date().timeIntervalSince1970 * 1000) }

    /// From epoch milliseconds.
    static func text(_ milliseconds: Double) -> String {
        Date(timeIntervalSince1970: milliseconds / 1000).formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    }
}
