import Foundation

// Every AI job in CutGood and FindGood, in one list (Simon, 2026-10-12: "we should centralise it in the app, having it
// sprinkled throughout the app is bad"). Settings › AI shows each with what it does, where it runs, the model it
// uses and its switch; each call's prompt and reply is kept under its id (`AICallLog`). A job is one prompt: two
// that share a model choice (the editor's outline and its cuts) are still two jobs.

public enum AIJob: String, CaseIterable, Identifiable, Sendable {
    // Overlay & beats, in the order a run makes them
    case read = "overlay.read"
    case beats = "overlay.beats"
    case director = "overlay.director"
    case readings = "overlay.readings"
    case ask = "overlay.ask"
    case askAll = "overlay.askAll"
    case research = "overlay.research"
    case judgeEyes = "overlay.judge.eyes"
    case judge = "overlay.judge"
    // Hunting, in FindGood
    case ownPicks = "findgood.ownPicks"
    case finder = "findgood.finder"
    case photoRound = "findgood.photos"
    case foundCheck = "findgood.check"
    case enhance = "findgood.enhance"
    case classifier = "findgood.classify"
    case shots = "findgood.shots"
    case findGoodBeats = "findgood.beats"
    // Animations
    case animation = "animations.make"
    // Voiceover
    case voiceoverCut = "voiceover.cut"
    case pickupCut = "voiceover.pickup"
    case joinCheck = "voiceover.joins"
    case sponsorCut = "sponsor.cut"
    // Cutting footage
    case sorting = "cutting.sorting"
    case tidying = "cutting.tidying"
    case outline = "cutting.outline"
    case talkingCut = "cutting.talking"
    case montageCut = "cutting.montage"
    case review = "cutting.review"
    case montagePlan = "montage.plan"
    // Shorts & reels
    case shorts = "shorts.find"
    case reelCheck = "reels.check"
    case reelBeats = "reels.beats"
    // Sponsor graphics
    case graphicsKit = "graphics.kit"
    case graphicsProposals = "graphics.proposals"
    case graphicsRequest = "graphics.request"
    case graphicsQR = "graphics.qr"
    // Transcription
    case transcription = "transcription"

    public var id: String { rawValue }
}
