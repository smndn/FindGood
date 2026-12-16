import Foundation

/// An animation's timings as data (docs/ANIMATION_TIMING_AND_SOUND.md), mirroring
/// `apps/graphics/src/kit/scene-timings.ts`: the agent's scenes and sound cues
/// (`src/timings.json`, `cutgood.animation-timings.v1`), and the owner's retime laid over them
/// (`src/retime.json`, `cutgood.animation-retime.v1`). The timing editor edits a retime; the
/// worker renders the same code with it, no agent.
public struct AnimationTimings: Codable, Equatable, Sendable {
    public static let format = "cutgood.animation-timings.v1"

    public struct Scene: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        /// What happens in it, for the timeline's block: "bars grow".
        public var label: String
        public var start: Int
        /// The frames the scene's code was written for.
        public var length: Int
        public init(id: String, label: String, start: Int, length: Int) { self.id = id; self.label = label; self.start = start; self.length = length }
    }

    /// A sound from the library: its id there, and the file the worker downloaded (`sounds/…` in the result).
    public struct SoundPick: Codable, Equatable, Sendable, Hashable {
        public var id: String
        public var title: String
        public var seconds: Double?
        public var file: String?
        public init(id: String, title: String = "", seconds: Double? = nil, file: String? = nil) { self.id = id; self.title = title; self.seconds = seconds; self.file = file }
        enum CodingKeys: String, CodingKey { case id, title, seconds, file }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id); title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
            seconds = try c.decodeIfPresent(Double.self, forKey: .seconds); file = try c.decodeIfPresent(String.self, forKey: .file)
        }
    }

    public enum SoundKind: String, Codable, Sendable, CaseIterable {
        case pop, tick, click, whoosh, swoosh, hit, riser, swell, stamp, other

        /// Starting levels in dB, quiet on purpose: small sounds under a voiceover sit low, sweeps a
        /// little higher (Simon, 2026-09-30: "not too loud, just as a starting point").
        public var defaultLevel: Double {
            switch self {
            case .pop: -18
            case .tick, .click: -20
            case .whoosh, .swoosh: -12
            case .hit, .riser, .swell: -14
            case .stamp, .other: -16
            }
        }
    }

    public struct SoundCue: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var scene: String
        /// The frame inside its scene (the scene's own frames).
        public var at: Int
        public var kind: SoundKind
        /// What happens on screen then: "the 1990 bar lands".
        public var what: String
        public var search: String
        /// dB; the kind's default when nil.
        public var level: Double?
        public var pick: SoundPick?
        public var alternatives: [SoundPick]
        public init(id: String, scene: String, at: Int, kind: SoundKind, what: String = "", search: String, level: Double? = nil, pick: SoundPick? = nil, alternatives: [SoundPick] = []) {
            self.id = id; self.scene = scene; self.at = at; self.kind = kind; self.what = what; self.search = search; self.level = level; self.pick = pick; self.alternatives = alternatives
        }
        enum CodingKeys: String, CodingKey { case id, scene, at, kind, what, search, level, pick, alternatives }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id); scene = try c.decode(String.self, forKey: .scene); at = try c.decode(Int.self, forKey: .at)
            kind = try c.decode(SoundKind.self, forKey: .kind); what = try c.decodeIfPresent(String.self, forKey: .what) ?? ""
            search = try c.decode(String.self, forKey: .search); level = try c.decodeIfPresent(Double.self, forKey: .level)
            pick = try c.decodeIfPresent(SoundPick.self, forKey: .pick); alternatives = try c.decodeIfPresent([SoundPick].self, forKey: .alternatives) ?? []
        }
        /// The pick and its alternatives, in that order.
        public var choices: [SoundPick] { (pick.map { [$0] } ?? []) + alternatives }
    }

    public var format: String
    public var scenes: [Scene]
    public var sounds: [SoundCue]

    public init(scenes: [Scene], sounds: [SoundCue] = []) { self.format = Self.format; self.scenes = scenes; self.sounds = sounds }

    enum CodingKeys: String, CodingKey { case format, scenes, sounds }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        try AnimationJob.requireFormat(format, Self.format, family: "cutgood.animation-timings.", noun: "animation's timings")
        scenes = try c.decode([Scene].self, forKey: .scenes)
        sounds = try c.decodeIfPresent([SoundCue].self, forKey: .sounds) ?? []
        try validate()
    }

    static func timingId(_ value: String) -> Bool { value.range(of: "^[a-z][a-z0-9-]{0,39}$", options: .regularExpression) != nil }

    public func validate(totalFrames: Int? = nil) throws {
        try Contract.require((1...40).contains(scenes.count), "An animation has 1 to 40 scenes.")
        try Contract.require(sounds.count <= 60, "Up to 60 sound cues.")
        var byId: [String: Scene] = [:]
        for scene in scenes {
            try Contract.require(Self.timingId(scene.id), "Invalid scene id “\(scene.id)”.")
            try Contract.require(byId[scene.id] == nil, "Scene “\(scene.id)” is named twice.")
            try Contract.require(!scene.label.isEmpty && scene.label.count <= 80 && scene.start >= 0 && scene.length >= 1, "Invalid scene “\(scene.id)”.")
            if let totalFrames { try Contract.require(scene.start + scene.length <= totalFrames, "Scene “\(scene.id)” runs past the animation’s end.") }
            byId[scene.id] = scene
        }
        var soundIds = Set<String>()
        for cue in sounds {
            try Contract.require(Self.timingId(cue.id) && soundIds.insert(cue.id).inserted, "Invalid or repeated sound “\(cue.id)”.")
            guard let scene = byId[cue.scene] else { throw CoreError.invalid("Sound “\(cue.id)” is in scene “\(cue.scene)”, which is not in scenes.") }
            try Contract.require((0..<scene.length).contains(cue.at), "Sound “\(cue.id)” is outside its scene.")
            try Contract.require(!cue.search.isEmpty && cue.search.count <= 120 && cue.what.count <= 200 && cue.alternatives.count <= 3, "Invalid sound “\(cue.id)”.")
            if let level = cue.level { try Contract.require((-40...0).contains(level), "Sound “\(cue.id)”: a level is −40 to 0 dB.") }
            for choice in cue.choices {
                try Contract.require(!choice.id.isEmpty && choice.id.count <= 128, "Invalid sound id in “\(cue.id)”.")
                if let file = choice.file { try Contract.require(file.range(of: "^sounds/[A-Za-z0-9._-]{1,160}$", options: .regularExpression) != nil, "Invalid sound file “\(file)”.") }
            }
        }
    }
}

/// The owner's retime: where each scene starts, how long its block is, and how many frames its
/// motion plays over (all of the block when nil: the motion stretches to fill it).
public struct AnimationRetime: Codable, Equatable, Sendable {
    public static let format = "cutgood.animation-retime.v1"

    public struct Scene: Codable, Equatable, Sendable {
        public var start: Int
        public var length: Int
        public var motion: Int?
        public init(start: Int, length: Int, motion: Int? = nil) { self.start = start; self.length = length; self.motion = motion }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(start, forKey: .start); try c.encode(length, forKey: .length); try c.encodeIfPresent(motion, forKey: .motion)
        }
        enum CodingKeys: String, CodingKey { case start, length, motion }
    }

    public var format: String
    public var scenes: [String: Scene]

    public init(scenes: [String: Scene] = [:]) { self.format = Self.format; self.scenes = scenes }

    enum CodingKeys: String, CodingKey { case format, scenes }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        try AnimationJob.requireFormat(format, Self.format, family: "cutgood.animation-retime.", noun: "retime")
        scenes = try c.decodeIfPresent([String: Scene].self, forKey: .scenes) ?? [:]
    }

    /// Checks it against the timings and the animation's length; scenes the timings do not have are dropped.
    public func checked(against timings: AnimationTimings, totalFrames: Int) throws -> AnimationRetime {
        let known = Set(timings.scenes.map(\.id))
        var out: [String: Scene] = [:]
        for (id, scene) in scenes where known.contains(id) {
            try Contract.require(scene.start >= 0 && scene.length >= 1 && scene.start + scene.length <= totalFrames, "Scene “\(id)” runs past the animation’s end.")
            if let motion = scene.motion { try Contract.require((1...scene.length).contains(motion), "Scene “\(id)” has more motion than its block.") }
            out[id] = scene
        }
        return AnimationRetime(scenes: out)
    }
}

/// A scene as it plays: where it is, and how its own frames map onto its block.
public struct PlayedScene: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    /// The frames the code was written for.
    public var authored: Int
    public var start: Int
    public var length: Int
    /// Frames the motion plays over (≤ length); the rest of the block holds.
    public var motion: Int
    public var end: Int { start + length }
    public init(id: String, label: String, authored: Int, start: Int, length: Int, motion: Int) {
        self.id = id; self.label = label; self.authored = authored; self.start = start; self.length = length; self.motion = motion
    }
}

/// A sound cue as it plays: its frame in the animation and its level.
public struct PlayedSound: Equatable, Sendable, Identifiable {
    public var id: String
    public var scene: String
    public var frame: Int
    public var kind: AnimationTimings.SoundKind
    public var what: String
    public var level: Double
    public var pick: AnimationTimings.SoundPick?
    public var alternatives: [AnimationTimings.SoundPick]
}

extension AnimationTimings {
    /// Every scene, with the retime laid over it. The same arithmetic as the kit's `playedScenes`.
    public func played(_ retime: AnimationRetime?) -> [PlayedScene] {
        scenes.map { s in
            let r = retime?.scenes[s.id]
            let start = r?.start ?? s.start
            let length = r?.length ?? s.length
            let motion = min(length, max(1, r?.motion ?? length))
            return PlayedScene(id: s.id, label: s.label, authored: s.length, start: start, length: length, motion: motion)
        }
    }

    /// The animation's frame for a scene's own frame `at` (the kit's `frameOfSceneFrame`).
    public static func frame(of at: Int, in scene: PlayedScene) -> Int {
        guard scene.authored > 1 else { return scene.start }
        let into = Double(min(at, scene.authored - 1)) / Double(scene.authored - 1) * Double(scene.motion - 1)
        return min(scene.start + scene.length - 1, scene.start + Int(into.rounded(.toNearestOrAwayFromZero)))
    }

    /// Every sound cue at its frame, with the retime laid over the scenes, in order.
    public func playedSounds(_ retime: AnimationRetime?) -> [PlayedSound] {
        let byId = Dictionary(uniqueKeysWithValues: played(retime).map { ($0.id, $0) })
        return sounds.compactMap { q -> PlayedSound? in
            guard let scene = byId[q.scene] else { return nil }
            return PlayedSound(id: q.id, scene: q.scene, frame: Self.frame(of: q.at, in: scene), kind: q.kind, what: q.what,
                               level: q.level ?? q.kind.defaultLevel, pick: q.pick, alternatives: q.alternatives)
        }.sorted { ($0.frame, $0.id) < ($1.frame, $1.id) }
    }
}
