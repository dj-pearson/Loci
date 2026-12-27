import Foundation

extension Notification.Name {
    /// Posted when the user changes when alerts may arrive.
    static let alertSettingsDidChange = Notification.Name("AlertSettingsDidChange")
}

/// A daily span of minutes after midnight, which may run past midnight.
struct QuietHours: Equatable, Sendable {
    var startMinute: Int
    var endMinute: Int

    init(startMinute: Int, endMinute: Int) {
        self.startMinute = startMinute
        self.endMinute = endMinute
    }

    /// Only the time of day of `start` and `end` is used.
    init(start: Date, end: Date, calendar: Calendar = .current) {
        self.init(
            startMinute: Self.minute(of: start, calendar: calendar),
            endMinute: Self.minute(of: end, calendar: calendar)
        )
    }

    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let minute = Self.minute(of: date, calendar: calendar)
        if startMinute <= endMinute {
            return minute >= startMinute && minute < endMinute
        }
        // Runs past midnight, such as 22:00 to 07:00.
        return minute >= startMinute || minute < endMinute
    }

    /// The first moment after `date` at which quiet hours end.
    func end(after date: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(
            after: date,
            matching: DateComponents(hour: endMinute / 60, minute: endMinute % 60, second: 0),
            matchingPolicy: .nextTime
        )
    }

    private static func minute(of date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}

/// When proximity alerts may be shown. Settings writes these and `NotificationService`
/// reads them, both through this type, so the hours on screen are the hours enforced.
struct AlertSettings {
    private enum Keys {
        static let isEnabled = "loci_notifications_enabled"
        static let quietHoursEnabled = "loci_quiet_hours_enabled"
        static let quietHoursStart = "loci_quiet_hours_start"
        static let quietHoursEnd = "loci_quiet_hours_end"
    }

    private static let defaultStartHour = 22
    private static let defaultEndHour = 7

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// On until the user turns it off. iOS asks for permission separately.
    var isEnabled: Bool {
        get { defaults.object(forKey: Keys.isEnabled) as? Bool ?? true }
        nonmutating set { store(newValue, forKey: Keys.isEnabled) }
    }

    var quietHoursEnabled: Bool {
        get { defaults.object(forKey: Keys.quietHoursEnabled) as? Bool ?? true }
        nonmutating set { store(newValue, forKey: Keys.quietHoursEnabled) }
    }

    var quietHoursStart: Date {
        get { defaults.object(forKey: Keys.quietHoursStart) as? Date ?? Self.today(atHour: Self.defaultStartHour) }
        nonmutating set { store(newValue, forKey: Keys.quietHoursStart) }
    }

    var quietHoursEnd: Date {
        get { defaults.object(forKey: Keys.quietHoursEnd) as? Date ?? Self.today(atHour: Self.defaultEndHour) }
        nonmutating set { store(newValue, forKey: Keys.quietHoursEnd) }
    }

    /// The hours to enforce, or nil when they are switched off.
    var quietHours: QuietHours? {
        quietHoursEnabled ? QuietHours(start: quietHoursStart, end: quietHoursEnd) : nil
    }

    private func store(_ value: Any, forKey key: String) {
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: .alertSettingsDidChange, object: nil)
    }

    private static func today(atHour hour: Int) -> Date {
        let calendar = Calendar.current
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: Date())
            ?? calendar.startOfDay(for: Date()).addingTimeInterval(TimeInterval(hour * 3600))
    }
}
