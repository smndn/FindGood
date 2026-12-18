import Foundation

/// When the Google Drive backup is allowed to upload.
public enum BackupSchedule: Codable, Equatable, Sendable {
    /// Upload whenever there is work to do.
    case anyTime
    /// Upload only during `[startHour, endHour)` in local time (e.g. 23–8 means 23:00–08:00 overnight).
    case window(startHour: Int, endHour: Int)
    /// Upload only during `[startMinuteOfDay, endMinuteOfDay)` in local time (0..<1440, e.g. 480–30 means 08:00–00:30).
    case range(startMinuteOfDay: Int, endMinuteOfDay: Int)

    /// Default overnight schedule: 23:00 to 08:00 so home broadband stays clear during the day.
    public static let overnight = BackupSchedule.window(startHour: 23, endHour: 8)
    /// Daytime schedule: 08:00 to 00:30, staying quiet overnight (12:30 am–8:00 am) for noisy drives.
    public static let daytime = BackupSchedule.range(startMinuteOfDay: 8 * 60, endMinuteOfDay: 30)

    /// Start and end as minutes from midnight (`0..<1440`), or nil for `.anyTime`.
    private var minuteBounds: (start: Int, end: Int)? {
        switch self {
        case .anyTime:
            return nil
        case .window(let startHour, let endHour):
            return (Self.normalizeHour(startHour) * 60, Self.normalizeHour(endHour) * 60)
        case .range(let startMinute, let endMinute):
            return (Self.normalizeMinute(startMinute), Self.normalizeMinute(endMinute))
        }
    }

    /// Whether `date` falls inside the allowed upload window.
    public func isAllowed(at date: Date, calendar: Calendar = .current) -> Bool {
        guard let (start, end) = minuteBounds else { return true }
        if start == end { return true }
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        if start < end {
            return minute >= start && minute < end
        } else {
            // Wraps past midnight (e.g. 23:00–08:00 or 08:00–00:30).
            return minute >= start || minute < end
        }
    }

    /// The next time uploads are allowed (returns `date` itself if already allowed).
    public func nextWindowStart(after date: Date, calendar: Calendar = .current) -> Date {
        if isAllowed(at: date, calendar: calendar) { return date }
        guard let (start, _) = minuteBounds else { return date }
        return Self.nextOccurrence(ofMinuteOfDay: start, after: date, calendar: calendar)
    }

    /// When the current allowed upload window ends (nil when `.anyTime`, always-open, or already outside the window).
    public func nextWindowEnd(after date: Date, calendar: Calendar = .current) -> Date? {
        guard let (start, end) = minuteBounds, start != end, isAllowed(at: date, calendar: calendar) else { return nil }
        return Self.nextOccurrence(ofMinuteOfDay: end, after: date, calendar: calendar)
    }

    /// Plain description for status lines, e.g. "23:00–08:00", "08:00–00:30", or "any time".
    public var plainDescription: String {
        guard let (start, end) = minuteBounds else { return "any time" }
        return String(format: "%02d:%02d–%02d:%02d", start / 60, start % 60, end / 60, end % 60)
    }

    /// Parses strings like `"23-8"`, `"23:00-08:00"`, `"8:00-0:30"`, `"daytime"`, or `"any"` / `"anytime"`.
    public static func parse(_ text: String) throws -> BackupSchedule {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["any", "anytime", "any-time", "always"].contains(trimmed) {
            return .anyTime
        }
        if ["day", "daytime", "day-time"].contains(trimmed) {
            return .daytime
        }
        let parts = trimmed.replacingOccurrences(of: "–", with: "-").split(separator: "-").map(String.init)
        guard parts.count == 2,
              let start = parseTime(parts[0]),
              let end = parseTime(parts[1]) else {
            throw BackupError.invalidSchedule(text)
        }
        if start.minute == 0 && end.minute == 0 {
            return .window(startHour: start.hour, endHour: end.hour)
        }
        return .range(startMinuteOfDay: start.hour * 60 + start.minute, endMinuteOfDay: end.hour * 60 + end.minute)
    }

    private static func nextOccurrence(ofMinuteOfDay minuteOfDay: Int, after date: Date, calendar: Calendar) -> Date {
        let hour = minuteOfDay / 60
        let minute = minuteOfDay % 60
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        components.hour = hour
        components.minute = minute
        components.second = 0
        if let today = calendar.date(from: components), today > date {
            return today
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) {
            var next = calendar.dateComponents([.year, .month, .day], from: tomorrow)
            next.hour = hour
            next.minute = minute
            next.second = 0
            if let tomorrowTime = calendar.date(from: next) {
                return tomorrowTime
            }
        }
        return date
    }

    private static func parseTime(_ part: String) -> (hour: Int, minute: Int)? {
        let pieces = part.split(separator: ":")
        guard pieces.count == 1 || pieces.count == 2,
              let rawHour = Int(pieces[0]), (0...24).contains(rawHour) else { return nil }
        let minute: Int
        if pieces.count == 2 {
            guard let m = Int(pieces[1]), (0..<60).contains(m) else { return nil }
            minute = m
        } else {
            minute = 0
        }
        if rawHour == 24 && minute != 0 { return nil }
        return (rawHour == 24 ? 0 : rawHour, minute)
    }

    private static func normalizeHour(_ hour: Int) -> Int {
        let mod = hour % 24
        return mod < 0 ? mod + 24 : mod
    }

    private static func normalizeMinute(_ minute: Int) -> Int {
        let mod = minute % 1440
        return mod < 0 ? mod + 1440 : mod
    }
}
