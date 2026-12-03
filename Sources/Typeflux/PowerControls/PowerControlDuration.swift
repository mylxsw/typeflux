import Foundation

/// Durations typed after `keepawake` or `lockkeyboard` (`45m`, `1.5h`, `18:30`) and how they read.
enum PowerControlDuration {
    static let minimum: TimeInterval = 60
    static let maximum: TimeInterval = 24 * 60 * 60

    private static let hourUnits: Set<String> = ["h", "hr", "hrs", "hour", "hours", "小时", "小時", "个小时", "個小時",
                                                  "時間", "시간"]
    private static let minuteUnits: Set<String> = ["", "m", "min", "mins", "minute", "minutes", "分", "分钟", "分鐘",
                                                    "分間", "분"]

    /// Seconds from `now`, or nil when the text is not a duration or a time of day.
    /// A bare number is minutes; a time of day that has passed means tomorrow.
    static func parse(_ text: String, now: Date, calendar: Calendar = .current) -> TimeInterval? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "：", with: ":")
        guard !value.isEmpty else { return nil }
        if value.contains(":") { return untilTime(value, now: now, calendar: calendar) }
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*([^\d\s.]*)\s*"#) else { return nil }
        let range = NSRange(value.startIndex..., in: value)
        var covered = 0
        var seconds: TimeInterval = 0
        var units: [String] = []
        for match in regex.matches(in: value, range: range) {
            guard match.range.location == covered,
                  let numberRange = Range(match.range(at: 1), in: value),
                  let unitRange = Range(match.range(at: 2), in: value),
                  let number = Double(value[numberRange]) else { return nil }
            let unit = String(value[unitRange])
            if hourUnits.contains(unit) {
                seconds += number * 3600
            } else if minuteUnits.contains(unit) {
                seconds += number * 60
            } else {
                return nil
            }
            units.append(hourUnits.contains(unit) ? "h" : "m")
            covered = match.range.location + match.range.length
        }
        // Each unit at most once, hours first: "1h30m", not "30m1h" or "1h2h".
        guard covered == range.length, !units.isEmpty, units.count <= 2,
              units.count == 1 || units == ["h", "m"] else { return nil }
        return valid(seconds.rounded())
    }

    private static func untilTime(_ value: String, now: Date, calendar: Calendar) -> TimeInterval? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1 ... 2).contains(parts[0].count), parts[1].count == 2,
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0 ..< 24).contains(hour), (0 ..< 60).contains(minute),
              var target = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
        if target <= now, let next = calendar.date(byAdding: .day, value: 1, to: target) { target = next }
        return valid(target.timeIntervalSince(now).rounded())
    }

    private static func valid(_ seconds: TimeInterval) -> TimeInterval? {
        (minimum ... maximum).contains(seconds) ? seconds : nil
    }

    // MARK: Text

    /// "30 min", "1 hr", "1 hr 30 min", for a choice's title.
    static func label(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return L("power.duration.minutes", minutes) }
        if rest == 0 { return L("power.duration.hours", hours) }
        return L("power.duration.hoursMinutes", hours, rest)
    }

    /// "42:18", or "1:42:18" from an hour up, for countdowns.
    static func countdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let hours = total / 3600, minutes = total % 3600 / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%02d:%02d", minutes, rest)
    }

    /// The time of day a duration ends, "15:22".
    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppLocalization.shared.locale
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return formatter.string(from: date)
    }

    /// Minutes left, rounded up so the last minute never reads "0 min".
    static func remaining(_ seconds: TimeInterval) -> String {
        label(max(60, (seconds / 60).rounded(.up) * 60))
    }
}
