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

    /// For `client_updated_at`. Never earlier than `date`, which the server would take for
    /// an edit older than the one it has.
    static func string(roundingUp date: Date) -> String {
        let milliseconds = (date.timeIntervalSince1970 * 1000).rounded(.up)
        // The extra tenth keeps the formatter from cutting x.1229999 down to x.122.
        return string(from: Date(timeIntervalSince1970: (milliseconds + 0.1) / 1000))
    }
}
