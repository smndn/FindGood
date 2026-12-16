import Foundation

/// The sounds an animation version plays (docs/ANIMATION_TIMING_AND_SOUND.md): its sound cues at
/// their frames, with the retime it was rendered with, and the owner's choices laid over them (which
/// of the cue's sounds, its level, or none). The timing editor previews them, and the Final Cut send
/// places each as its own audio clip on the effects role (`OverlayMade.sounds`).
///
/// A cue's files are in the version's `sounds/` when the worker downloaded them. A retime made on a
/// Mac with no sound library downloads nothing; the same sound, by its library id, is then taken
/// from an earlier version of the animation.
public enum AnimationSounds {
    /// One sound as it plays: `frame` from the animation's start, `seconds` the same at its rate.
    public struct Placed: Equatable, Sendable, Identifiable {
        /// The cue's id.
        public var id: String
        public var kind: AnimationTimings.SoundKind
        /// What happens then, for names: "the 1990 bar lands".
        public var what: String
        public var frame: Int
        public var seconds: Double
        /// dB.
        public var level: Double
        /// The library's id and title of the sound chosen.
        public var sound: AnimationTimings.SoundPick
        /// Its file; nil when no version has it.
        public var file: URL?
        public var name: String { what.isEmpty ? "\(kind.rawValue.capitalized) · \(sound.title)" : "\(kind.rawValue.capitalized) · \(what)" }
    }

    /// The sounds `timings` plays with `retime`, the owner's `choices` laid over them, at `fps`. Cues
    /// switched off, and cues with no sound picked, are left out. `file` finds a sound's file.
    public static func placed(timings: AnimationTimings, retime: AnimationRetime?, fps: Int, choices: [String: AnimationIndex.SoundChoice],
                              file: (AnimationTimings.SoundPick) -> URL?) -> [Placed] {
        guard fps > 0 else { return [] }
        return timings.playedSounds(retime).compactMap { played in
            let choice = choices[played.id]
            if choice?.off == true { return nil }
            let options = (played.pick.map { [$0] } ?? []) + played.alternatives
            guard let sound = choice?.sound.flatMap({ id in options.first { $0.id == id } }) ?? played.pick else { return nil }
            return Placed(id: played.id, kind: played.kind, what: played.what, frame: played.frame, seconds: Double(played.frame) / Double(fps),
                          level: choice?.level ?? played.level, sound: sound, file: file(sound))
        }
    }

    /// A sound's file in `version`'s folder, else in another version of the same animation (newest
    /// first) that downloaded it.
    public static func file(for sound: AnimationTimings.SoundPick, in version: URL, animationFolder: URL) -> URL? {
        let fm = FileManager.default
        if let rel = sound.file, AnimationJob.unsafePathReason(rel, under: "sounds") == nil {
            let url = version.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) { return url }
        }
        let others = ((try? fm.contentsOfDirectory(atPath: animationFolder.path)) ?? [])
            .compactMap { name -> (Int, URL)? in
                guard name.hasPrefix("v"), let n = Int(name.dropFirst()) else { return nil }
                return (n, animationFolder.appendingPathComponent(name, isDirectory: true))
            }
            .sorted { $0.0 > $1.0 }
        for (_, folder) in others where folder.standardizedFileURL != version.standardizedFileURL {
            guard let made = try? AnimationResult.decode(Data(contentsOf: folder.appendingPathComponent("animation.json"))),
                  let rel = made.timings?.sounds.flatMap(\.choices).first(where: { $0.id == sound.id && $0.file != nil })?.file,
                  AnimationJob.unsafePathReason(rel, under: "sounds") == nil else { continue }
            let url = folder.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// The sounds a stored version plays, with the animation's choices.
    public static func placed(version: AnimationIndex.Version, of entry: AnimationEntry, retime override: AnimationRetime? = nil) -> [Placed] {
        let folder = entry.folder(of: version)
        guard let made = try? AnimationResult.decode(Data(contentsOf: folder.appendingPathComponent("animation.json"))),
              let timings = made.timings, let fps = made.video?.fps else { return [] }
        return placed(timings: timings, retime: override ?? made.retime, fps: fps, choices: entry.index.soundChoices ?? [:]) { sound in
            file(for: sound, in: folder, animationFolder: entry.folder)
        }
    }
}
