import Foundation

// When a clip was really recorded, read from the file's own metadata rather than its file
// date (a copy, a card reader or a Finder duplicate can move that). Kept free of
// AVFoundation: `VideoProbe` hands the strings it finds to these parsers, and ffprobe's
// JSON is read here too, so every rule is tested on Linux.

/// Where a clip's capture time came from.
public enum CaptureTimeSource: String, Codable, CaseIterable, Sendable {
    /// QuickTime's `com.apple.quicktime.creationdate` with its UTC offset (iPhone, most Apple
    /// devices): the camera said which zone it was in, so the moment is certain.
    case quicktimeLocal
    /// The container's `creation_time`, which is UTC by the spec, but action cameras and
    /// drones often write their local clock there as if it were UTC: `ShootClock` corrects it.
    case containerUTC
    /// Only the file's modification date was known.
    case fileModified

    /// The time carries a zone the camera itself reported.
    public var hasZone: Bool { self == .quicktimeLocal }
}

/// One reading of a clip's capture time.
public struct CaptureTimeReading: Equatable, Sendable {
    public var date: Date
    public var source: CaptureTimeSource
    /// The zone the camera reported, as minutes east of UTC; nil when it gave none.
    public var utcOffsetMinutes: Int?
    public init(date: Date, source: CaptureTimeSource, utcOffsetMinutes: Int? = nil) {
        self.date = date; self.source = source; self.utcOffsetMinutes = utcOffsetMinutes
    }
}

public enum CaptureTime {
    /// Dates outside these years are a camera that never had its clock set (QuickTime's 1904
    /// epoch, 1970, 2000-01-01 on a flat battery is still accepted) or a damaged tag.
    public static let plausibleYears = 2000...2100

    /// An ISO 8601-ish date as cameras write it, and the UTC offset it names:
    /// `2025-03-14T09:12:33+0800`, `…+08:00`, `…+08`, `…Z`, `2025-03-14T01:12:33.000000Z`,
    /// `2025-03-14 01:12:33` and `2025:03:14 01:12:33` (EXIF style). Without a zone the time is
    /// read as UTC and the offset is nil. Nil when it does not parse or is implausible.
    public static func parse(_ text: String) -> (date: Date, utcOffsetMinutes: Int?)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^(\d{4})[-:](\d{2})[-:](\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:[.,](\d+))?)?\s*(Z|z|UTC|[+-]\d{2}(?::?\d{2})?)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) else { return nil }
        func group(_ index: Int) -> String? {
            guard let range = Range(match.range(at: index), in: trimmed) else { return nil }
            return String(trimmed[range])
        }
        guard let year = group(1).flatMap(Int.init), let month = group(2).flatMap(Int.init), let day = group(3).flatMap(Int.init),
              let hour = group(4).flatMap(Int.init), let minute = group(5).flatMap(Int.init) else { return nil }
        let second = group(6).flatMap(Int.init) ?? 0
        guard plausibleYears.contains(year), (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour),
              (0...59).contains(minute), (0...60).contains(second) else { return nil }
        var offset: Int?
        if let zone = group(8) {
            if zone == "Z" || zone == "z" || zone == "UTC" { offset = 0 } else {
                let sign = zone.hasPrefix("-") ? -1 : 1
                let digits = zone.dropFirst().filter(\.isNumber)
                guard let hours = Int(digits.prefix(2)) else { return nil }
                let minutes = digits.count >= 4 ? Int(digits.dropFirst(2).prefix(2)) ?? 0 : 0
                guard hours <= 14, minutes < 60 else { return nil }
                offset = sign * (hours * 60 + minutes)
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: (offset ?? 0) * 60)!
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let base = calendar.date(from: components), calendar.component(.day, from: base) == day else { return nil }
        var date = base
        if let fraction = group(7), let value = Double("0." + fraction) { date = base.addingTimeInterval(value) }
        return (date, offset)
    }

    /// QuickTime's `com.apple.quicktime.creationdate`. With a zone other than `Z` it is the
    /// camera's local time and zone (`quicktimeLocal`); a bare or `Z` time is only as good as
    /// the container's (`containerUTC`).
    public static func quickTime(_ text: String) -> CaptureTimeReading? {
        guard let parsed = parse(text) else { return nil }
        let explicitZone = parsed.utcOffsetMinutes != nil && !text.trimmingCharacters(in: .whitespaces).uppercased().hasSuffix("Z")
            && !text.uppercased().hasSuffix("UTC")
        return explicitZone ? CaptureTimeReading(date: parsed.date, source: .quicktimeLocal, utcOffsetMinutes: parsed.utcOffsetMinutes)
            : CaptureTimeReading(date: parsed.date, source: .containerUTC)
    }

    /// The container's `creation_time` (or AVFoundation's `creationDate` without a zone string).
    /// A string with an explicit non-UTC zone is still the camera's own zone.
    public static func container(_ text: String) -> CaptureTimeReading? { quickTime(text) }

    /// A date AVFoundation already decoded (`AVMetadataItem.dateValue`), when no string is usable.
    public static func container(date: Date) -> CaptureTimeReading? {
        let year = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: date).year ?? 0
        return plausibleYears.contains(year) ? CaptureTimeReading(date: date, source: .containerUTC) : nil
    }

    /// From ffprobe's report: QuickTime's creation date with its zone first, then the
    /// container's `creation_time`, then the first stream's.
    public static func reading(from report: ProbeSupport.FFprobeReport) -> CaptureTimeReading? {
        if let text = report.formatQuickTimeCreationDate, let reading = quickTime(text) { return reading }
        if let text = report.formatCreationTime, let reading = container(text) { return reading }
        for stream in report.streams { if let text = stream.creationTime, let reading = container(text) { return reading } }
        return nil
    }
}
