import Foundation

// The beat prompts, as built in (`PromptBook`): reading the segment, making the beats, the visual director and the
// readings. The code around each adds the brief, the beats, the voiceover and the reply's form.

extension PromptParts {
    // MARK: The read

    // MARK: Making the beats

    /// Who plans the beats and what for, before the video's summary and brief (`BeatBreaker.prompt`).
    public static let beatsRole = PromptPart("beats.make.role", job: .beats, title: "Who the beat maker is", slots: [
        PromptPart.Slot("opening", "what comes below: the numbered script, or the recorded voiceover with times"),
        PromptPart.Slot("scope", "\"the whole voiceover\", or \"lines 12 to 40 only (the rest is context)\""),
    ], """
        You are FindGood, planning footage for a YouTube documentary. {{opening}} \
        An editor will lay found footage (news clips, archive film, official airline and manufacturer video, photographs) \
        over the voiceover. Break {{scope}} into beats: what the viewer should see while each stretch of narration plays.
        """)

    /// The rules for each beat and the reply's fields, before the creator's instructions and the script (`BeatBreaker.prompt`).
    public static let beatsRules = PromptPart("beats.make.rules", job: .beats, title: "Rules for beats", slots: [
        PromptPart.Slot("beatRules", "the rules that apply on top: speeds, the shortest beat, v8 roles (each on a line of its own), or nothing"),
        PromptPart.Slot("wordsRule", "how to copy a beat's words, from the script or from the voiceover lines"),
        PromptPart.Slot("findability", "the rules on how many beats and their fallbacks (a part of its own)"),
        PromptPart.Slot("want", "the rules on what kind of picture a beat asks for (a part of its own)"),
        PromptPart.Slot("inference", "the rules on reading the meaning (parts of their own)"),
        PromptPart.Slot("moment", "the sound-effect rule on a line of its own, or nothing for FindGood's own sheets"),
    ], """
        Rules for beats:
        - Plan on the words. Whenever the narration names something a viewer could be shown (a person, a company or airline, \
        an aircraft type, an airport, a city or country, an event, a product, a document), that mention gets a beat of its own \
        the first time it is said, and its picture must be that thing: the named person's face (an interview, a press photo), the named aircraft type, the \
        named airport. Not a related or generic shot.
        - anchor: for a mention beat, the exact words of the mention, copied from words ("David Bonderman", "Boeing 747-400"). \
        A mention beat's words begin on the name itself, where its subject is first said, not at the start of the sentence or \
        clause: in "And of course Singapore Airlines flew only the longest of routes", the beat begins "Singapore Airlines flew…", \
        and "And of course" ends the beat before. Split beats on the prominent names, not on sentence ends. Leave anchor out \
        when the beat names nothing.
        - subject: what the beat shows. kind: person, company, airline, aircraft, place, airport, event, product, document, \
        number or generic. name: as it should be searched ("Bill Franke", "Qantas", "Boeing 747-400"). personIds: ids from the \
        people list, for a person. mustShow: specific when the narration names it, illustrative when it only describes it.
        - Two or more names said together ("two guys, Bill Franke and David Bonderman") are one beat each, with the same group \
        (any short id, "g1"), each anchored on its own name.
        - Where the narration names nothing: one illustrative beat per sentence at most, roughly 8 to 30 words, 3 to 12 seconds \
        on screen. Split a long sentence that moves between subjects. When any footage there would only be filler, give it \
        skip true and note "bed": the time-lapse under the overlay plays.{{beatRules}}
        {{wordsRule}} Every spoken line in scope belongs to exactly one \
        beat, in order. line: the line number where those words start.
        - Headings, stage directions and production notes (*Roll FF*, *drum roll*, *pronunciation meme*) are not narration: leave \
        them out. Narration the script marks as on camera, as existing footage, or as a meme or joke the editor handles: include \
        it with skip true, so nothing is hunted for it.
        - see: what should be on screen, concretely, as a picture editor would brief a researcher: the subject, era, place, and \
        the kind of footage ("archive newsreel of…", "official Air India footage of…", "news report on…"). For a specific beat, \
        say what makes it that thing ("Bill Franke, TPG co-founder, 1990s interview or press portrait"). When the narration is \
        abstract (a feeling, a number, a comparison), pick the most literal thing a camera could have filmed.
        {{findability}}
        - match: the details footage must get right to count: aircraft maker and exact variant, airline, livery or era, \
        registration, airport or city, date or year, event. Only what the narration pins down; empty when anything fitting will do. \
        match agrees with see: every term is named in see, fallback or the subject's name (a beat whose see shows Scoot never \
        matches "Singapore Airlines"). Never a duration, a speed or a label ("5 s", "quick", "illustrative").
        - people: ids from the people list for anyone who should be in the picture.
        {{want}}
        - queries: 3 to 6 searches a researcher would type, specific and varied: names with dates and places, archive and \
        broadcaster names, and at least one in each relevant local language or script when the story is set there. At least \
        one in the publisher's own wording (the airline's, the maker's, the airport's) with "official", "newsroom", "press" or \
        "b-roll", and one "news report" search naming a broadcaster likely to have covered it. Never "review", "trip report", \
        "vlog" or "explained", and no generic stock-footage words.
        {{inference}}{{moment}}

        people: everyone named or clearly referred to in the whole script who could appear on screen: id (lowercase-dashes), \
        the name as used in English, aliases (other spellings, nicknames, native script), and role at the time of the story.
        languages: languages other than English worth searching, for this script's places, airlines and people.
        """)

    /// The channel's shot length, when it is on (`BeatBreaker.shotLengthRule`).
    public static let beatsSpeeds = PromptPart("beats.make.speeds", job: .beats, title: "How long each beat stays up", slots: [
        PromptPart.Slot("quick", "the channel's quick range, as \"3–5 s\""),
        PromptPart.Slot("steady", "the steady range"),
        PromptPart.Slot("linger", "the linger range"),
        PromptPart.Slot("low", "the shortest found-footage shot, in seconds"),
        PromptPart.Slot("high", "the longest steady shot, in seconds"),
    ], """
        - speed: how long the beat's picture stays up. quick ({{quick}}): a passing mention, a name, an airline, a person, \
        so something fresh is always on screen. steady ({{steady}}): most illustrative beats. linger ({{linger}}): a map \
        or an animation with a lot to play out (routes one after another, a process, a build-up of numbers), or now and then a shot \
        worth holding (a takeoff, a reveal, one long tracking shot). Linger is for about one beat in five at most, and never two \
        found-footage beats in a row. A map or animation's picture may run on past its words to its speed's length, over the \
        footage after it.
        - The channel changes found-footage shots every {{low}}–{{high}} seconds: prefer illustrative beats of {{low}} to {{high}} seconds, \
        and split a longer stretch into beats that each show something different. A mention beat runs from its name to where the next beat begins, however short.
        """)

    /// The new flow's shortest beat (`BeatBreaker.minBeatRule`).
    public static let beatsShortest = PromptPart("beats.make.shortest", job: .beats, title: "The shortest beat", slots: [
        PromptPart.Slot("seconds", "the shortest beat, in seconds"),
        PromptPart.Slot("words", "about how many words that is"),
    ], """
        - Every beat is on screen at least {{seconds}} seconds, about {{words}} words of narration or more: \
        never a shorter beat, except the very last one. Beats linger; they don't cut every phrase. A name beat runs on past \
        its clause into the words that follow, until the next beat. Two names said within {{seconds}} seconds \
        of each other share one beat, anchored on the first.
        """)

    /// v8's own rules, with a brief (`BeatsV8.beatRule`).
    public static let beatsV8 = PromptPart("beats.make.v8", job: .beats, title: "Roles, made pictures and subjects", """
        - role: what the beat is for. name: it introduces a person, company, place or thing; show that thing. claim: a fact \
        the picture should back up. idea: an idea or a comparison with no one thing to film, usually a map, a chart or an \
        animation. transition: a passing picture between parts.
        - Think about the picture visually, with the brief and the cast above in mind: what would make a great overlay here? \
        A beat for a made picture (a map, a chart, an animation) is at least 5 seconds on screen and may run to about 10 \
        when the words allow: give it the words around it rather than one phrase, never more than the next beat leaves. \
        Its speed is linger.
        - Name subjects, not scenes: "Qantas A380", not "a Qantas A380 taking off at Sydney airport, 2008". No actions, \
        settings, camera moves or years in see unless the words make them the point. When the narration is about an \
        airline, a shot of that airline will do.
        """)

    /// v7: how many beats, and the fallback ladder (`BeatBreaker.findabilityRule`).
    public static let beatsFindability = PromptPart("beats.make.findability", job: .beats, title: "How many beats, and the fallbacks", slots: [
        PromptPart.Slot("perMinute", "the most footage beats a minute"),
        PromptPart.Slot("madeLength", "how long a map or an animation takes, when made pictures are asked for; else nothing"),
    ], """
        - At most about {{perMinute}} footage beats a minute of voiceover, a beat every 7 or 8 seconds on average (the \
        editor cuts a beat's footage into 3 to 5 second shots, so a beat need not change at every phrase){{madeLength}}. \
        A name that already has a beat earlier in the voiceover gets no new beat just for being said again: its words stay in \
        the beat they fall in, and the hunt reuses what it found. Never two beats with the same see.
        - Never ask for a picture that exists in only one place (a highlighted passage, a screenshot, an e.g.-list of four \
        airlines). Pick the one most filmable instance for see; put the others in fallback; general is what any airline-media \
        library would have. Simon's own B-roll is searched first; a still is a last resort.
        - fallback: an acceptable, commonly available substitute when see can't be found ("any Tigerair A320 at Changi, \
        2010s"), up to 400 characters. general: the plain subject in a few words, up to 200 characters ("Scoot Boeing 787 in \
        flight"). findability: common (any library or newsroom has it), rare (an archive or a lucky find) or unlikely (it may \
        never have been filmed).
        """)

    /// How to choose `want` when the editor makes pictures too (`BeatBreaker.wantRule`).
    public static let beatsWant = PromptPart("beats.make.want", job: .beats, title: "What kind of picture", slots: [
        PromptPart.Slot("kinds", "the made kinds asked for (animation, map, graphic), each with what it is for"),
        PromptPart.Slot("stills", "when a still or either will do (a part of its own)"),
        PromptPart.Slot("neverFilmed", "what to do with a picture no one films: made as a graphic, or the most literal filmed thing"),
    ], """
        - want: what kind of picture the beat needs. Made by the editor (not found): {{kinds}}. \
        Found: video for real-world footage that exists or could be found (news, archive, official video, b-roll); {{stills}} \
        want must agree with see: if see describes an animation, rendering, diagram, map or chart, want is that made kind, never \
        video. For made beats, still give see (what it shows); queries may be empty.
        - A made beat never puts a quotation or the narration's own words on screen as text: someone's words are shown as \
        footage or a photograph of them. Only a number, a date or a short label is written out.
        - Some pictures are never filmed: a screenshot, a transcript, a document page, a headline, a statistic or a list. {{neverFilmed}}
        - A map or animation takes the whole stretch it explains, roughly 20 to 50 words: routes to three cities in turn are \
        one map beat, not three, so it has time to play each out. Give it its own beat, not one shared with a name.
        """)

    /// When a beat asks for a still or either, for found pictures (`BeatBreaker.wantRule`).
    public static let beatsStills = PromptPart("beats.make.stills", job: .beats, title: "When a still will do", """
        still only for moments no camera could have filmed or that only exist as photographs or documents (before about 1930, \
        private moments, a licence, a letter, a map). either when a photograph would serve as well as footage.
        """)

    /// v5: reasoning from what is said, and the note that says why (`BeatBreaker.inferenceRule`).
    public static let beatsInference = PromptPart("beats.make.inference", job: .beats, title: "Reading the meaning", """
        - Infer the picture from what is said, not only from the names in it. Read each sentence for its meaning, with the \
        video's topic in mind, and ask what the viewer needs to see to follow it. Prefer footage of the named thing (that \
        airline's aircraft, that airport, that person) over a generic shot of its kind.
        - note: a short reason for a choice that is not obvious (why a map, why this footage, why skipped), or a warning worth \
        keeping (a common mix-up, an approximate substitute to allow).
        """)

    /// The made-picture inferences and `alsoFootage`, when the editor makes pictures too (`BeatBreaker.inferenceRule`).
    public static let beatsInferenceMade = PromptPart("beats.make.inference.made", job: .beats, title: "When the meaning calls for a made picture", """
        - Some meanings call for a made picture. "Scoot flies to Europe with routes to Athens and Berlin" is ONE map beat: \
        Singapore to Europe, a route to Athens, then one to Berlin, in the order they are said, so each route can arrive as its \
        city is named. "It lost money for six years" is a chart of the losses, not footage of money. Places, routes, dates or \
        numbers said together are one made beat, not one beat each (people and companies said together still get a beat each, \
        with a group). Put every place, route and number it must show in see and match.
        - alsoFootage: true only when a moment could honestly be a made picture or footage (a new route could be a map or its \
        first flight landing). Plan it as the made kind, set alsoFootage true, give queries for its footage half, and say why in \
        note: both are made and the editor picks. With no queries it is only made. Rare: a few per video at most.
        """)

    /// The few beats worth a sound effect, when the editor makes pictures too (`BeatBreaker.momentRule`).
    public static let beatsMoments = PromptPart("beats.make.moments", job: .beats, title: "Sound-effect moments", """
        - moment: optional, and rare: only for a beat whose picture should land with a sound effect on one word: the big \
        reveal ("and then came the A380"), a name dropped, a number landing. A few per script, about one beat in eight at \
        most, never two beats in a row; most beats have none. kind: whoosh (the picture sweeps in), hit (an impact, a big \
        reveal), pop (a small thing appears), riser (tension building up to the word), stamp (a date or a number lands). \
        word: the word it lands on, copied from words. search: two or three words to find the sound in a sound-effects \
        library ("fast air whoosh", "deep cinematic hit").
        """)

    // MARK: The visual director

    // MARK: Readings
}
