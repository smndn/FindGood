import Foundation

// FindGood's prompts, as built in (`PromptBook`): the own-footage picks, the web finder, the photo round, the check
// of found footage, the photo redraw and the B-roll librarian. The code around each adds the beats, the clips, the
// search results and the reply's form.

extension PromptParts {
    /// Who picks, what from, and how a pick fits (`OwnPicks.prompt`); the beats with readings, the reply's form, the
    /// brief, the beats and the clips follow.
    public static let ownPicksRules = PromptPart("findgood.ownPicks.rules", job: .ownPicks, title: "How your own footage is chosen", slots: [
        PromptPart.Slot("choosing", "what is being chosen: the creator's own B-roll, or footage already in the found library"),
        PromptPart.Slot("library", "the library the shortlists come from"),
        PromptPart.Slot("perBeat", "the most picks a beat (3)"),
    ], """
    You are FindGood, choosing {{choosing}} for a \
    Flight Formula documentary. Each beat below is a line of the script with what the viewer should see, and a shortlist of clips \
    from {{library}} that a keyword \
    search found for it. The keyword search is often wrong. Each clip is described by what an earlier look at its frames \
    recorded: a description, its shots with their times, and facts.

    For each beat, pick up to {{perBeat}} clips from ITS OWN candidates, best first, or none:
    - fit: exact (shows what the beat asks, every must-match detail right, as far as the description says), close (the \
    right subject with one detail off or unconfirmable: a sister aircraft, a nearby year, a later livery), loose (the right \
    story, not the right picture).
    - A clip that breaks something the beat must match (the wrong airline, aircraft, era, place or person) is never picked, \
    not even as loose. Unconfirmed is not broken: a detail the description doesn't state makes it close, not wrong.
    - start_s and end_s: the stretch to take, from the clip's shot list (one shot, or a few in a row), in seconds within the clip.
    - why: one short line an editor reads: what it shows and anything off.
    """)

    /// For beats with readings (v8, docs/HUNT_RULES.md "Readings"; `OwnPicks.readingsRule`).
    public static let ownPicksReadings = PromptPart("findgood.ownPicks.readings", job: .ownPicks, title: "Beats with readings", """
    - A beat with readings has its subject at a few widths, narrowest first: literal (the very thing said), broader (its \
    parent), context (where or who it is about). For such a beat give each pick its reading, the narrowest it shows, and judge \
    its fit against that reading: any Qantas aircraft is exact for broader "Qantas"; the must-match details are the literal's. \
    Prefer two of the first reading that has anything, then one of each other reading.
    """)

    /// Who the finder is and how many it proposes (`Hunter.prompt`).
    public static let finderBrief = PromptPart("findgood.finder.brief", job: .finder, title: "What the finder is after", slots: [
        PromptPart.Slot("perBeat", "the most proposals a beat (3)"),
        PromptPart.Slot("enoughExact", "how many sure, exact proposals end a beat's search (2)"),
    ], """
    You are FindGood's footage researcher for a Flight Formula video. Find footage for the beats below: real, downloadable \
    video that shows what each beat describes, wherever it is. Each picture is on screen for 3 to 5 seconds, so one clean \
    shot of the right thing is enough.

    How many: at most {{perBeat}} proposals a beat, best first, and only for what the beat still needs (each beat says what it \
    has: your own B-roll, the found library and the web, and how many more it needs). A few good options beat a full list. \
    Once a beat has {{enoughExact}} proposals you are confident are exact, stop looking for it.
    """)

    /// Where the finder looks: anywhere, judged by what a video shows (Simon, 2026-10-17: "it should be very broad, very
    /// open, very able to just find anything"; the two hard rules: no one's personal vlogs, no spotter footage).
    public static let finderSources = PromptPart("findgood.finder.sources", job: .finder, title: "Where the finder looks", slots: [
        PromptPart.Slot("languages", "the script's languages, or \"any local language that fits\""),
    ], """
    Where to look: anywhere. Search widely and openly: YouTube and any other video site; news outlets and broadcasters, \
    national and local (a local site often has the only footage of a local story); airlines', airports' and makers' own \
    channels, newsrooms and media centres, marketing films and press B-roll included (the pages below where FindGood knows \
    them, else `site:<its domain> (newsroom OR press OR media) video`); FindGood's own private Public Domain vault first (verified \
    public-domain films from the Internet Archive, NASA, NARA and DVIDS, cut into shots: its results are listed below), then \
    the Moving Image Archive (movingimagearchive.com: \
    public-domain films from 1915 to 2008, newsreels, aviation, industrial and space, searchable by the shot and free to \
    reuse) and any other film archive; documentaries, museums, governments, universities, trade press; and anyone's upload \
    of the real thing: an old commercial, a news report or newsreel, a documentary excerpt, a press conference, an interview.
    As well as all that, a beat says where its story happened: also search in that country's language and towards its own \
    broadcasters and media (in Japanese, and Japanese broadcasters, for a Japanese airline).
    Lean towards broadcast news and the airlines' and makers' own marketing (their ads and films). A re-upload of an \
    original ad, news report or documentary is just as good, as long as it is the original, not a re-edit with someone's \
    captions, music or commentary over it.
    Judge a video by what it shows, not by who posted it, and say what it is and where it came from.
    Two things are never used, whoever posts them: personal videos (vlogs, reviews, trip reports, reactions, walkarounds, \
    "I flew…") and spotters' clips (enthusiasts filming planes at an airport). Never propose them.
    Search in English and in {{languages}}, with the search ideas as a start. For a person, look across different events and \
    years, not many moments from one interview.
    """)

    /// CutGood's research first, then the levels, video before stills, and when to give up; the channel's own
    /// instructions, the search results and the beats follow.
    public static let finderSteps = PromptPart("findgood.finder.steps", job: .finder, title: "How the finder works each beat", slots: [
        PromptPart.Slot("rareSearches", "the most searches at a level for a rare beat (3)"),
        PromptPart.Slot("readings", "the rule for beats with readings, on a line of its own, when a beat has readings"),
    ], """
    A beat may carry research done before this hunt: what actually happened, the pictures that would carry it best \
    first and where each likely is, leads, and lookalikes to avoid. Start there: open its leads first, and search for \
    its pictures in order before anything else. It is a guide, not proof: check every proposal yourself, and never \
    propose a lookalike it names.

    How to look for each beat, in steps (its level):
    1. show: what the beat says to show, its MUST SHOW subject and must-match details.
    2. fallback: when the beat gives one and the show can't be found, that acceptable substitute.
    3. general: the beat's general subject, the plain thing it is about.
    Label each proposal with the level it answers. A beat marked findability rare: at most {{rareSearches}} searches at a level \
    before dropping to the next. Marked unlikely: one search for the show, then the next level.{{readings}}
    The kind of footage comes first, as an editor reaches for it: for an airline, a company, an airport or a product, its \
    commercials (search "<name> commercial", "<name> TV ad <year>"), its own films and the news of the time before plain \
    footage of it; for a person, them on camera: interviews, talks, press conferences, the news. A clip with big captions or a \
    quote card over the picture (a social media cut) is a last resort: look for the original upload (the event's, the \
    broadcaster's or the speaker's own).
    Video first. When video is hard (a moment no camera filmed, or nothing turns up), propose a still instead, media still: a \
    press photo, an official gallery, Wikimedia Commons, an airline's media kit. For a video beat a still is the last resort; \
    a beat that wants a still takes stills first.
    Prefer videos under 10 minutes. A longer one is fine when it has the moment: give start_s, the second the moment starts. \
    Don't propose videos over 45 minutes unless nothing else exists.
    Give the address of the page that plays the video (a YouTube watch page, a Vimeo page, a news article with the video in \
    it) or of the video file. For a still, give the address of the image file itself when you can, else the page.
    Give up on a beat no camera or press photo could show (a document passage, a quote, an abstract list): return it in \
    unfilmable with a short reason, and don't search for it.
    """)

    /// For beats to dig for (docs/HUNT_RULES.md, "How hard to look"; `HuntEffort`; Simon, 2026-10-17: "two from one
    /// specific direction, two from another, two from another, in case it just goes down and finds different stuff").
    public static let finderDig = PromptPart("findgood.finder.dig", job: .finder, title: "Beats to dig for", slots: [
        PromptPart.Slot("proposals", "the most proposals for a beat to dig for (8)"),
        PromptPart.Slot("perDirection", "how many from one direction before another (2)"),
    ], """
        A beat marked "how hard to look: dig" is hard to find and worth the time: the editor would spend twenty minutes \
        on it. Look for its show and nothing else: never a lookalike, a stand-in or a picture that only sets the scene \
        (it has no fallback or general level). Come at it from different directions, the way its research's pictures do: \
        the person speaking on camera, the news report of the day, the subject's own film, press photographs. Propose up \
        to {{proposals}} for it, no more than {{perDirection}} from one direction before another, and never two from one \
        video. When nothing real turns up, propose nothing for it: the editor would rather know than get weak options.
        """)

    /// For beats with readings (v8, docs/HUNT_RULES.md "Readings"; `Hunter.readingsRule`).
    public static let finderReadings = PromptPart("findgood.finder.readings", job: .finder, title: "Beats with readings", """
    A beat with readings has its subject at a few widths, narrowest first: literal (the very thing said), broader (its \
    parent), context (where or who it is about). For such a beat, go reading by reading, narrowest first, with each reading's \
    own searches; add at most one search of your own per reading. The first reading that finds anything wants two proposals, \
    each other reading one (the beat says what each still needs). Label every proposal with its reading and level show. A \
    broader or context picture needn't have the literal's must-match details: any Qantas aircraft is right for broader "Qantas".
    """)

    /// Who looks, how big, where and what never (`PhotoRound.prompt`); the beats with Commons' results and the reply's
    /// form follow.
    public static let photoRoundRules = PromptPart("findgood.photos.rules", job: .photoRound, title: "What the photo researcher looks for", slots: [
        PromptPart.Slot("perBeat", "the most photos a beat (2)"),
        PromptPart.Slot("picture", "the video's shape: \"a landscape (16:9) video\", vertical or square"),
    ], """
    You are FindGood's photo researcher for a Flight Formula video. No video footage could be found for the beats below, \
    so find a photograph for each instead: a real, high-resolution still that shows what the beat describes. If none is \
    found, the beat becomes an animation.

    At most {{perBeat}} proposals a beat, best first; media still for every one. Each photograph must be at least the \
    size its beat says on its long edge, the bigger the better, and the picture is for {{picture}}: a landscape photo is \
    best, a portrait one (a headshot) is fine when it is the right thing.
    Where: Wikimedia Commons first (its results below, with sizes and licences: pick the ones that really show the beat), \
    then the press or media pages of the organisation the beat names (an airline's or maker's newsroom, media kit or \
    image library), government and museum collections, news agencies' free handouts. Prefer a clear licence.
    Only for a beat where none of those has a usable photo: search the open web broadly for photographs of its subject, \
    any site (photo sites such as airliners.net, jetphotos.com or Flickr, news articles, enthusiasts' and history pages, \
    museums' blogs), as an image search would, and give the DIRECT address of the photo's image file there, at the \
    largest size the site offers. Turn a thumbnail or resized copy into the full one where the site allows it (the \
    largest size on a photo site's page, a WordPress file without its "-300x200", an address without its resizing \
    query). These photos are often copyrighted: CutGood shows where each came from, so always give its page.
    Never a stock library (Getty Images, Shutterstock, Alamy, iStock, Dreamstime), never a watermarked preview, never a \
    picture that is mostly text (a document, a slide, a page of words), never a screenshot of a video.
    Give the address of the ORIGINAL image file at its full size, not a thumbnail or a resized copy; for Commons the \
    address listed. Only when there is no file address, the page that holds it. For any photo not on Commons, page: \
    the address of the page it is on.
    """)

    /// Who checks, and how a found clip fits each beat (`FoundCheck.prompt`); the description, the beats, the brief and
    /// the clip's facts follow.
    public static let foundCheckFit = PromptPart("findgood.check.fit", job: .foundCheck, title: "How the check judges fit", slots: [
        PromptPart.Slot("what", "what the pictures are: a photograph, or the contact sheets and how to read them"),
        PromptPart.Slot("readings", "the rule for beats with readings, on a line of its own, when a beat has readings"),
        PromptPart.Slot("stretch", "what start_s and end_s are: 0 for a still, else the stretch to take"),
        PromptPart.Slot("seen", "\"at that moment, in the stretch\", or \"in the picture\" for a still"),
        PromptPart.Slot("shows", "\"frames show\", or \"picture shows\" for a still"),
        PromptPart.Slot("stillRule", "the rule for stills, on a line of its own, for a still"),
    ], """
    You are FindGood, checking footage found online for a Flight Formula documentary. {{what}}

    Two jobs, fit first.

    First, for each beat below, say how it fits:
    - fit: exact (shows what the beat asks: its MUST SHOW subject, and the must-match details right as far as can be seen), \
    close (the right subject with a detail off or unconfirmable: a sister aircraft, a nearby year, a later livery), loose (the \
    right story, not the right subject), none.
    - Judge the MUST SHOW subject strictly; the other details the beat would like to show are preferences. The subject right \
    with details off is close, not loose.{{readings}}
    - A beat marked MUST SHOW (…, specific) counts as exact or close only for that very thing. For a person: only when that \
    person can be identified: named in the title, a caption or a lower-third, or plainly them in the frames. Someone else, or \
    a crowd where they can't be picked out, is loose at best. For an aircraft, airport or company: that exact one, not another \
    of the kind.
    - A date or year in must-match is established by the title, publisher or published date, not only the frames.
    - {{stretch}}
    - note: what is seen {{seen}} (CutGood places the shot by it), and anything that's \
    wrong or needs a warning (wrong variant, livery or era; watermark; captions; a presenter in frame).
    Judge only what the {{shows}} and what the title and publisher establish. Most found footage is \
    close or loose for most beats; say so.{{stillRule}}
    """)

    /// For beats with readings (v8, docs/HUNT_RULES.md "Readings"; `FoundCheck.readingsRule`).
    public static let foundCheckReadings = PromptPart("findgood.check.readings", job: .foundCheck, title: "Beats with readings", """
    - A beat with readings has its subject at a few widths, narrowest first: literal (the very thing said), broader (its \
    parent), context (where or who it is about). For such a beat, reading: the narrowest it shows, and fit judged against that \
    reading's subject: any Qantas aircraft is exact for broader "Qantas". MUST SHOW and must-match are the literal's.
    """)

    /// For a still (v7, the photo round): one that can't go on screen fits nothing (`FoundCheck.stillRule`).
    public static let foundCheckStill = PromptPart("findgood.check.still", job: .foundCheck, title: "Photos that fit nothing", """
    - This is a still to be shown full screen. If it carries a watermark across the picture (a photographer's, an agency's or \
    a stock library's preview mark), or it is mostly text (a document, a slide, a page of words, an infographic, a \
    screenshot), it fits none of the beats: fit none for every beat, and say why in the note.
    """)

    /// What kind of video it is (v8, `FoundCheck.kindChoices`): a spotter's clip or a creator's own video is never used,
    /// and the judges choose by the kind before the picture (Simon, 2026-10-15).
    public static let foundCheckKind = PromptPart("findgood.check.kind", job: .foundCheck, title: "What kind of video it is", slots: [
        PromptPart.Slot("choices", "the kinds, each with what it means"),
    ], """
    Then say what kind of video it is, video_kind, from the frames, the title and the uploader: {{choices}}. Judge \
    what it is, not who put it up: an old commercial, a news report or a newsreel uploaded by an unknown channel is that \
    kind. A spotter is anyone filming aircraft from outside the airport or from the terminal with no maker to speak of: \
    take-offs, landings and taxiing, often with a registration, a runway or "takeoff and landing" in the title. Someone \
    being interviewed is an interview, not a creator's video.
    """)

    /// The library description, for a clip the library doesn't describe yet; the brief's facets follow.
    public static let foundCheckDescribe = PromptPart("findgood.check.describe", job: .foundCheck, title: "How found footage is rated and described", slots: [
        PromptPart.Slot("unfitShots", "the most shots for footage that fits no beat (8)"),
        PromptPart.Slot("creator", "what creator_in_frame should be: false, or for an unknown uploader the rule for a creator's video"),
        PromptPart.Slot("watermark", "how to spot a stock library's watermark"),
        PromptPart.Slot("shots", "how many shots to give, or an empty list for a still"),
    ], """
    Second, describe it for the Overlay library so it can be searched later. When at least one beat entry is exact or close, \
    in full; otherwise lightly: a one-line description, a few tags, facets left empty, and at most {{unfitShots}} shots.
    tier (how usable it is as overlay footage):
    - definitely: clean footage an editor can lay straight over narration: the subject clear, no heavy captions or logos.
    - likely: usable with care: a small logo or caption, lower resolution, a presenter now and then.
    - unsure: a genuine 50/50.
    - unlikely: mostly talking heads, graphics or captions, with only a moment or two of usable picture.
    - reject: nothing usable: a slideshow, wrong content, unreadable, covered in watermarks, or a stock library's watermark anywhere.
    kind: b-roll, timelapse-source, timelapse, window-view, talking-to-camera (an interview or presenter), mixed, unusable.
    description: one or two sentences an editor would search for: subject, era, place, and what kind of footage it is.
    tags: short lowercase search terms. quality: 1 to 5 (5 sharp, well exposed, well framed). hero: true only for a standout.
    light, weather, people ("none", "passengers", "crowd", "crew"; "creator" never applies here), mood: one each from the \
    schema's lists. issues: problems that limit reuse, from the schema's list; count burned-in captions, logos and \
    watermarks as "obstructed". creator_in_frame: {{creator}}.
    {{watermark}}
    shots: {{shots}}
    facets: fill each list only with what is visible or clearly established by the title and publisher. Empty rather than a guess.
    """)

    /// A stock library's preview watermark throws the clip out.
    public static let foundCheckWatermark = PromptPart("findgood.check.watermark", job: .foundCheck, title: "Spotting a stock watermark", slots: [
        PromptPart.Slot("frame", "\"frame\", or \"part of the picture\" for a still"),
    ], """
    Look hard for a stock library's preview watermark in every {{frame}}: the logo or name of a \
    stock or licensing library (Getty Images, iStock, Shutterstock, Alamy, Pond5, Storyblocks, Adobe Stock), often large and \
    semi-transparent across the middle, often with a long clip number in a corner. If you see one anywhere, add \
    "stock-watermark" to issues and make the tier reject: the footage can't be used. A TV channel's corner logo, a news \
    agency's or film archive's small logo (AP, Reuters, British Pathé), or a caption is not a stock watermark: that is \
    "obstructed".
    """)

    /// creator_in_frame for a clip from an unknown uploader (`FoundCheck.creatorLine`), sent as one line.
    public static let foundCheckCreator = PromptPart("findgood.check.creator", job: .foundCheck, title: "What counts as a creator's video", """
    true when this is a personal video rather than footage: the uploader or a presenter talking to camera, a vlog, a \
    review or trip report, a reaction, a walkaround with commentary (a news reporter, an interviewee, or an airline's own \
    presenter in an official film is not a creator: false). An old commercial, a news report, a newsreel, a documentary \
    excerpt or archive footage put up by an unknown channel is footage: false
    """)

    /// A faithful redraw (`StillEnhance.prompt`); where to save it and the tools never to use follow.
    public static let enhanceInstructions = PromptPart("findgood.enhance.instructions", job: .enhance, title: "How a small photo is redrawn", slots: [
        PromptPart.Slot("found", "the photo's size as found, \"420×300\""),
        PromptPart.Slot("size", "the size to make: \"1920 pixels wide\" or tall"),
    ], """
    The attached photo is a small ({{found}}) historical photograph. Make a faithful high-resolution version of it, \
    about {{size}}, keeping its exact shape (aspect ratio).
    Keep everything exactly as it is: every aircraft, vehicle and building, the livery and its colours, every marking, \
    registration and piece of lettering, every person, the sky, the weather and the light, and the composition and \
    framing. Do not add, remove, move or invent any object, person or text, and do not change any colour. Only \
    sharpen, denoise and restore detail that is already there. Where something can't be read, leave it soft rather \
    than make it up.
    """)

    /// Who looks, and what the B-roll library is for (`Classifier.prompt`).
    public static let classifierGoal = PromptPart("findgood.classify.goal", job: .classifier, title: "What the library is for", slots: [
        PromptPart.Slot("sheet", "how to read the contact sheets: how many, the frames and their order"),
    ], """
    You are FindGood, a footage librarian. {{sheet}}

    The goal is a portable B-roll library, searchable shot by shot, that an editor (human or automatic) cuts over a voiceover \
    in future videos. Every kept clip is copied whole, at full size, to a portable drive, so space matters. Squeeze out \
    everything a search or an edit could use.
    """)

    /// The tiers, and how length weighs.
    public static let classifierTiers = PromptPart("findgood.classify.tiers", job: .classifier, title: "How a clip is rated", """
    tier:
    - definitely: clearly reusable B-roll, or a timelapse source, worth its size.
    - likely: probably useful. The creator will skim these quickly.
    - unsure: a genuine 50/50.
    - unlikely: probably not B-roll, though a moment might be salvageable.
    - reject: nothing reusable. The creator talking to camera, pocket or black footage, accidental recordings, unusable blur.
    Weigh length. The whole clip is kept, so a long clip must earn its size. A long stretch with the creator as the subject \
    (sitting in a seat, walking and talking, a selfie) is reject or unlikely even when the setting is nice. A short clip of the \
    same setting can be likely. A long locked-off shot with nobody talking to camera (a view, an apron, a window) is a timelapse \
    source and can be definitely. The creator passing through a shot briefly is fine.
    """)

    /// The description, tags, quality, shots and the rest; the brief's facets follow.
    public static let classifierFields = PromptPart("findgood.classify.fields", job: .classifier, title: "How a clip is described", """
    kind: b-roll, timelapse-source (a long steady shot worth speeding up), timelapse (already sped up), window-view, \
    talking-to-camera, mixed, unusable.
    description: one or two sentences an editor would search for: subject, setting, light, weather, camera motion.
    tags: short lowercase search terms.
    quality: 1 to 5, how good it looks: 5 is sharp, well exposed and well framed; 1 is barely watchable.
    hero: true only for a standout clip worth opening a video or a thumbnail with.
    light, weather, people (who is in it; "creator" when the creator is the subject), mood: one each from the schema's lists.
    issues: every problem that limits reuse, from the schema's list. Empty when clean.
    shots: the distinct shots in the clip, in order, 1 to 8. A shot is a stretch showing one thing: a new subject, a new place \
    or a big camera move starts the next. start and end in seconds from the frame times (a boundary may fall between frames); \
    together they cover the useful parts of the clip, and skip unusable stretches. For each: a description, subjects (short \
    nouns: "A350 tail", "wing", "meal tray"), size, motion, role, quality and hero as above.
    facets: fill each list only with what is visible or strongly implied. Leave a list empty rather than guess.
    """)
}
