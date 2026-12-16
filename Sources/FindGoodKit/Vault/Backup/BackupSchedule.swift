import Foundation

/// When the Google Drive backup is allowed to upload.
public enum BackupSchedule: Codable, Equatable, Sendable {
    /// Upload whenever there is work to do.
    case anyTime
    /// Upload only during `[startHour, endHour)` in local time (e.g. 23–8 means 23:00–08:00 overnight).
    case window(startHour: Int, endHour: Int)

    /// Default overnight schedule: 23:00 to 08:00 so home broadband stays clear during the day.
    public static let overnight = BackupSchedule.window(startHour: 23, endHour: 8)

    /// Whether `date` falls inside the allowed upload window.
    public func isAllowed(at date: Date, calendar: Calendar = .current) -> Bool {
        switch self {
        case .anyTime:
            return true
        case .window(let startHour, let endHour):
            let start = Self.normalizeHour(startHour)
            let end = Self.normalizeHour(endHour)
            if start == end { return true }
            let hour = calendar.component(.hour, from: date)
            if start < end {
                return hour >= start && hour < end
            } else {
                // Wraps past midnight (e.g. 23:00–08:00).
                return hour >= start || hour < end
            }
        }
    }

    /// The next time uploads are allowed (returns `date` itself if already allowed).
    public func nextWindowStart(after date: Date, calendar: Calendar = .current) -> Date {
        if isAllowed(at: date, calendar: calendar) { return date }
        guard case .window(let startHour, _) = self else { return date }
        let start = Self.normalizeHour(startHour)
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        components.hour = start
        components.minute = 0
        components.second = 0
        if let todayStart = calendar.date(from: components), todayStart > date {
            return todayStart
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) {
            var next = calendar.dateComponents([.year, .month, .day], from: tomorrow)
            next.hour = start
            next.minute = 0
            next.second = 0
            if let tomorrowStart = calendar.date(from: next) {
                return tomorrowStart
            }
        }
        return date
    }

    /// Plain description for status lines, e.g. "23:00–08:00" or "any time".
    public var plainDescription: String {
        switch self {
        case .anyTime:
            return "any time"
        case .window(let startHour, let endHour):
            return String(format: "%02d:00–%02d:00", Self.normalizeHour(startHour), Self.normalizeHour(endHour))
        }
    }

    /// Parses strings like `"23-8"`, `"23:00-08:00"`, or `"any"` / `"anytime"`.
    public static func parse(_ text: String) throws -> BackupSchedule {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["any", "anytime", "any-time", "always"].contains(trimmed) {
            return .anyTime
        }
        let parts = trimmed.replacingOccurrences(of: "–", with: "-").split(separator: "-").map(String.init)
        guard parts.count == 2,
              let start = parseHour(parts[0]),
              let end = parseHour(parts[1]) else {
            throw BackupError.invalidSchedule(text)
        }
        return .window(startHour: start, endHour: end)
    }

    private static func parseHour(_ part: String) -> Int? {
        let piece = part.split(separator: ":").first.map(String.init) ?? part
        guard let hour = Int(piece), (0...24).contains(hour) else { return nil }
        return hour == 24 ? 0 : hour
    }

    private static func normalizeHour(_ hour: Int) -> Int {
        let mod = hour % 24
        return mod < 0 ? mod + 24 : mod
    }
}
