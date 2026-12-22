import Foundation

/// Timestamps on the wire. PostgREST sends microseconds, or no fraction when it is zero;
/// the edge functions send milliseconds. `ISO8601DateFormatter` handles only one of those
/// shapes per configuration, so the fraction is taken off first and added back.
enum ServerTimestamp {
    /// Returns nil for anything that is not a timestamp. Callers must not replace that
    /// with "now": a wrong date silently wins or loses a sync conflict.
    static func date(from text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        guard let dot = text.firstIndex(of: ".") else {
            return formatter.date(from: text)
        }
        let afterDot = text[text.index(after: dot)...]
        let digits = afterDot.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, let fraction = Double("0." + digits) else { return nil }
        let whole = String(text[..<dot]) + String(afterDot.dropFirst(digits.count))
        return formatter.date(from: whole)?.addingTimeInterval(fraction)
    }

    static func string(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
