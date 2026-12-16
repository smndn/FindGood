import Foundation

/// Clips not worth sending to the AI, decided from the free facts alone. Calibrated on 196 clips
/// the AI had judged (September 2026): these two rules caught 17 of the 73 it rejected, and 45 of
/// their 84 GB, without skipping one clip it kept. Rules on how much the picture moves separated
/// nothing on that footage, so walk-arounds are left for the AI to judge.
public enum PreScreen {
    /// Why the clip is skipped, or nil to classify it.
    public static func reason(_ record: ClipRecord) -> String? {
        // One view can show the speaker while another shows the whole scene.
        guard !record.is360 else { return nil }
        guard let speech = record.facts?.speech, let duration = record.media?.durationSeconds else { return nil }
        let share = Int((speech.share * 100).rounded()), length = ContactSheetMaker.timecode(duration)
        if speech.share >= 0.6, duration >= 60 { return "Talking: a voice through \(share)% of \(length)" }
        if speech.share >= 0.2, duration >= 300 { return "Long and talking: a voice through \(share)% of \(length)" }
        return nil
    }
}
