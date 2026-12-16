import Foundation

/// House rules applied on top of the AI's verdict: what Simon decided after seeing the results,
/// kept in code so changing them never marks the whole library out of date. Each rule records
/// itself on the clip, so a demoted clip says why.
public enum HouseRules {
    /// Window-seat recordings from inside the plane of this length or more are not B-roll; short
    /// takeoff and landing snippets are. Locked-off timelapses at the airport are untouched.
    public static let longWindowSeconds = 120.0
    public static let longWindowNote = "House rule: a window-seat recording of 2 minutes or more is not B-roll."

    /// The verdict with the rules applied; unchanged when none applies.
    public static func apply(_ c: ClipRecord.Classification, duration: Double) -> ClipRecord.Classification {
        var c = c
        let settings = Set(c.facets["setting"] ?? [])
        let fromThePlane = [Kind.windowView, .timelapseSource, .timelapse].contains(c.kind)
            && !settings.isDisjoint(with: ["window-view", "in-flight-exterior"])
        if fromThePlane, duration >= longWindowSeconds, c.tier < .unlikely {
            c.tier = .unlikely
            if !c.reason.hasPrefix(longWindowNote) { c.reason = longWindowNote + " " + c.reason }
        }
        return c
    }
}
