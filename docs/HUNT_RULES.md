# Hunt rules

Simon's decisions, 2026-10-07: his own B-roll first, the found library (the Overlay library's clips
downloaded for earlier videos) second, the web third. Stop over-collecting. No creators (an unknown
uploader is not a creator: its picture is judged, 2026-10-12). A still is
the last resort. Pace is 3–5 s a clip.

## Finding anything, and saying where it came from (2026-10-17)

Simon: "it shouldn't be a verified list… not picking up people's random vlogs or spotter footage. They're the two hard
rules. Everything else, like news outlets, airline YouTube channels, they're all good… The search should be very broad,
very open… but make it clear where it came from."

- **Two hard rules, nothing else.** Personal videos (vlogs, reviews, trip reports, reactions, walkarounds) and spotters'
  clips are never used, whoever posts them (`creatorPhrases`, the finder's own word, the found check's `video_kind`
  spotter/personal, Simon's turn-downs). Any other channel's real footage is as good as a listed one: who posted it no
  longer ranks an option (`FindProject.options(for:)`, CutGood's `Placement.ranked`). Listed and unlisted channels are
  still told apart, as a label only ("known", "unlisted"; "YouTube channel nobody listed: X; judged by what it shows").
- **An open search.** The finder is told to look anywhere (`findgood.finder.sources`): any video site, news outlets and
  broadcasters national and local, the subject's own channels and newsrooms, the Moving Image Archive and other film
  archives, documentaries, museums, and anyone's upload of the real thing; and to judge by what a video shows.
- **Broad, then judged.** Each YouTube search lists 10 results for the finder (was 6; `FindRun.resultsPerSearch`); the
  finder leans towards broadcast news and the airlines' and makers' own ads and films, and a re-upload of an original ad,
  report or documentary is as good as long as it is the original, not a re-edit with someone's captions or commentary.
- **The Moving Image Archive for every beat.** No era rule (Simon: "why have we got this 2008 rule?"): searched for every
  footage beat, two searches a round (three to dig for), in the beat's years when it names them or its research does.
- **Where the story happened, in its language** (`Locality`; Simon: "if it's about Singapore Airlines… Singaporean… a
  Japanese airline… searching in Japanese, for Japanese sources"). No list of sources is searched one by one. A beat's
  countries are those its research says covered it (`Beat.Research.countries`, CutGood 0.25.0), else the countries and
  big airports' cities it names; the finder reads "where: Japan (also search in its language and towards its broadcasters)",
  on top of the broad search, not instead of it; and the
  research writes one of each picture's searches in the local language for a story from abroad, which FindGood runs
  itself. The broadcasters in `SourceList.builtIn` (handles checked on YouTube) are only known names.
- **Makers for aircraft types.** "A380" brings Airbus and "787" Boeing into a beat's organisations
  (`SourceList.makers`), so the maker's channel and newsroom are searched.
- **Where it came from.** Every candidate keeps how it was come by (`Candidate.foundBy`, kept on the clip's record as
  `Origin.foundBy` for the found library): "YouTube search “…”", "Searched inside Qantas: “…”", "Moving Image Archive
  search “…”", "The researcher's lead", "The finder's web search", "Wikimedia Commons search “…”", "On Qantas's page: …",
  "Already in the Overlay library (first by …)". Each option goes to CutGood with `found_by`, `source_page` (the page it
  was on), `published`, `fetched`, `channel_url` and `why` (the finder's reason) in its meta, trimmed to fit Good Junk's
  4000 characters (`GoodJunkWorker.fitted`); CutGood's beat viewer lists them with links to the original.
- **Quotes from transcripts** (`Quotes`). A clip found for a beat about someone speaking (a person, people named, an
  interview or talk in its research, or words like said, told, announced) is transcribed on the Mac as it comes in
  (Apple's on-device transcriber; `FindRun.Options.transcribeVoices`). The found check is shown the transcript's lines
  nearest each such beat with their times, and the finder's "the moment is about 3:12 in" (`Candidate.startHint`), and
  starts the stretch at the line.

## The kind of footage first (2026-10-15)

Simon, testing the Scoot video: a Tiger Airways beat got two spotters' clips ("surely there are 50 million
different Tiger Airways ads and news clips"), and Declan Ryan's rare interviews were thrown away. The hunt had
graded fit and picture quality; an editor grades the kind of footage first. So:

- **Every found video says what it is.** The found check answers `video_kind` (`FootageKind`, prompt
  `findgood.check.kind`): commercial, official (the subject's own film), news, archive, interview, talk, footage,
  spotter or personal (a creator's own video). It is kept on the record (`origin.videoKind`) and sent as
  `meta.video_kind` (a still is `photo`).
- **Spotters and creators are out, interviews are in.** A spotter's or a creator's own video is a creator's clip
  (Tier 4), whoever put it up, unless the uploader is Tier 1. Talking to camera alone no longer makes one: before,
  every interview from an unknown channel was binned. An unknown YouTube uploader the finder itself calls a
  creator's is a creator's too (`SourceList.judge`), and so is a found-library clip whose record says either
  (`Origin.effectiveTier`), so the spotters' clips already in the library never come back.
- **Searched by research and kind.** YouTube is searched three times a beat a round (was two): the research's
  searches for its pictures of footage, best first; then the kind an editor reaches for (`FindRun.kindSearches`:
  "<person> interview", "<airline, company, airport or product> commercial"); then the beat's ideas or readings.
  A known channel's search is still the last of them. The finder is told the same (`findgood.hunt.v6`): commercials,
  own films and the news before plain footage; a person on camera; a captioned social cut only when the original
  can't be found.
- **The research's leads are always looked at.** A lead FindGood can fetch as it is (a YouTube or Vimeo video, a
  Commons file, an image file) is proposed for its beat whether or not the finder proposes it.
- **Research before done.** A beat that must show a named thing (`mustShow` specific) with researched pictures of
  footage isn't done, and its found options aren't sent, until the first search for the research's first picture
  has been tried (`FindProject.awaitsResearch`), whatever your own B-roll and the found library gave it; once the
  rounds are over nothing waits. Before, two spotters' clips from the found library ended the Tiger Airways beat
  before the launch news was looked for.
- **Sent by kind.** A beat's options go out by kind first (`FootageKind.rank`: for an airline or company its
  commercials, films and the news, then archive, footage, a photo; for a person, them speaking first), then fit.
- **Learning from CutGood.** Before each hunt FindGood reads Good Junk's pick feedback (`GET /v1/feedback`,
  CutGood 0.22.0): an uploader Simon turned down as a random uploader or spotter is denied in the source list
  (`GoodJunkWorker.learnFromFeedback`), so its clips are never offered again.

## How hard to look (2026-10-17)

Simon: "there are certain beats that will take literally 3 minutes to find and then some that take like 20 minutes to
find or create… if it's just like, 'oh, a shot of a Qantas plane,' that should be pretty much instant." CutGood sends
each beat's effort in its meta (`effort`: `quick` or `dig`; nothing is Normal): the AI's guess from how hard the picture
is to find, as Simon left it on the beats page. `HuntEffort` holds the numbers. Normal is everything below, unchanged.

- **Quick** (his own B-roll or the found library has it): CutGood doesn't research it. Web round 1 only when your own
  B-roll and the found library gave it nothing (and none of its found clips is still being looked at); never round 2. No
  backup photos beside its footage; with nothing at all it still gets its photo round.
- **Dig** (worth twenty minutes; "we need the searching agent to go and find like 5, 6, 7 options… they'll be bad
  options" was the worry, so more is never padding):
  - **The real thing only.** The hunt's copy keeps only its show (`HuntEffort.prepared`): its literal reading (no broader
    or context one), no fallback or general rung, no findability (so no dropping after 3 searches). The finder is told
    (`findgood.finder.dig`): nothing but its show, never a lookalike or a stand-in, and to propose nothing rather than weak
    options. Your own B-roll's loose picks and unchecked keyword hits aren't sent for it.
  - **From different directions** ("two from one specific direction, two from another, two from another"). CutGood's
    research gives it three pictures from different directions; its YouTube searches take each road's first search, then
    each one's second (`HuntEffort.researchSearches`), five a round (others three). The finder may propose eight (others
    three), at most two from one direction. Its options go out two of each kind of footage (`FootageKind`: interview,
    news, commercial, archive, a photo…) before a third of one (`HuntEffort.directions`).
  - **Longer.** While the rounds go on it is done only at eight good options (`digGood`, six before 2026-10-17's "we want a
    lot more of the clips"), sent up to eight (`digTotal`; others
    the hunt's `total`). It goes to every round, not only while empty, and a hunt with a dig beat adds a round for its dig
    beats alone (`extraRounds`). Once the rounds are over the plain rule stands.
  - **Nothing real, said plainly.** With no counted option after every round it is reported `nothing_found` with what it
    tried ("Dug through every round and found nothing real. Tried: …", `HuntEffort.nothingNote`), and CutGood leaves it
    empty, marked "Couldn't find it", instead of animating it.

## When a beat is done

`FindProject.satisfied` for a hunt from CutGood (one with a `HuntQuota`), worked out by
`FindProject.done` from `FindProject.doneCount`. A beat is done when it has **two good options**
(`FindProject.goodEnough`): exact or close, from any counted source, Simon's own B-roll (an
AI-checked pick) counting like any other. One exact of his own no longer ends a beat by itself
(Simon, 2026-10-08: "finding the exact one wasn't the right approach"; before, a beat was done at
one own exact, an exact and one more, or three counted). Two close are enough: no third is hunted for.

Counted: exact or close, checked, not turned down or blocked, never a creator's (Tier 4; an unknown
uploader's, Tier 3, counts once checked), never one
offered for the beat before (Hunt Again). Loose fits never count.

Stills: for a beat that wants video (or either), a still never takes a video's place. It does not
count while the web rounds go on, so the beat keeps hunting for video; once the rounds are over
(`HuntQuota.roundsOver`) stills make up the two. A beat that wants a still counts stills as
its options. When sending, a video beat's stills go last, only after the rounds, and only while it
has fewer than two videos (`GoodJunkWorker.stillsLast`).

What it costs: the finder is asked for what the rule leaves (two for an empty beat, one beside one
good), never more, and skip-when-done (below) leaves a third clip unfetched once two are in. A beat
with one exact of your own now goes on to the found library and web round 1 for its second; a
beat with two close stops there instead of hunting a third. No round is added: round 2 is still only
for empty beats.

A FindGood project with no quota (one made in Gather by hand) is still measured by its coverage
target (3 videos, 2 stills), creators never counted.

## CutGood's settings (`overlay.hunt.*`)

CutGood sends `HuntCaps` with each hunt; FindGood keeps the keys and maps them onto the rule
(`GoodJunkWorker.caps`, `HuntQuota`):

| Key | Default | Now means |
| --- | --- | --- |
| `overlay.hunt.own` | 2 | The most of your own B-roll offered for a beat (and counted for it). |
| `overlay.hunt.found` | 2 | How many found-library clips are looked at (vision-checked) for a beat: the best of the text pick. 0 skips the found library. |
| `overlay.hunt.total` | 4 | The most options ever sent for a beat; a beat with that many counted is done whatever the rule says. CutGood's old default 5, sent while the key was never set on this Mac, is read as 4. |
| `overlay.hunt.fallback` | 2 | Unchanged: a made beat's footage fallback, your own B-roll only. |
| `overlay.hunt.stillMinPixels` | 1000 | The fewest pixels on a still's long edge (and its crop to the video's frame must keep half that). Smaller stills are deleted again and never sent. Read by FindGood from CutGood's settings on this Mac; CutGood's judge reads it too. |
| `overlay.hunt.stillMinPixelsRare` | 600 | The photo round's floor for an old subject ("Photo round" below); 300 while AI enhancing is on and Codex is here. |
| `overlay.hunt.enhanceRare` | on | AI enhance (Codex) a photo-round photo under 500 px for an old subject; without it such a photo isn't used ("Photo round"). |
| `overlay.hunt.upscaleRare` | off | Make a photo-round photo of 500 px or more bigger without inventing anything, where Real-ESRGAN is installed ("Photo round"). |
| `overlay.hunt.readings` | `varied` | How many good options each reading of a v8 beat aims for ("Readings" below): `varied` (up to four) or `two` (two in all). Read by FindGood from CutGood's settings on this Mac; not sent with the hunt. |

None of them decides "enough" any more: the done rule does.

## How a hunt goes

1. Your own B-roll: shortlisted by the free search, picked by AI from the clips' descriptions.
2. The found library, text first: the free search shortlists up to 10 of its clips a beat, one text
   request reads them against the beats (`OwnPicks`, no pictures), and only the best `found` (2) a
   beat, exact before close, never loose, are looked at with the found check. That look runs beside
   web round 1, not before it: round 1 leaves out the beats those clips would make done.
   A clip that already has a library description keeps it; the check only moves its version on.
3. Web round 1: every beat not done. The Moving Image Archive is searched only for a beat whose era
   starts in 2008 or before (it holds 1915–2008); a beat naming no era is taken to be now.
4. Web round 2: only beats with no counted option at all, and any beat round 1 left to the found
   library that it didn't cover.
5. No creators' last resort: creators (Tier 4: a creator's title, or denied) are not a source. Their YouTube results are never shown to the
   finder, a creator proposal is kept on the record but never fetched, and a creator clip already
   in the library is never offered or counted.

Along the way:

- **Skip when done.** Just before a clip would start downloading, and just before its check, if
  every beat it is for is done, it is left as it is (a proposal, or fetched and unchecked) for Hunt
  Again. A clip being checked again in full (a stale or sent clip's second look) is never skipped.
- **No repeat checks.** A checked clip remembers which beats its check judged (`checkedBeats`: the
  ones it was for and the rest of the sheet). Proposed again for one of those, its verdicts stand.
  For a beat it never judged, it stays checked (still offered meanwhile) and is looked at for just
  those beats; the matches for the others are kept.
- **No transcripts** while hunting (`FindRun.Options.transcribe` is off).
- **No vertical video for a landscape video** (Simon, 2026-10-08). A hunt says the shape of the video it
  is for (`BeatSheet.picture`, from the video's type in CutGood; it rides in each beat's `meta` through
  Good Junk; a hunt without it, from an older CutGood, is for a landscape one). For a landscape video a
  video clip whose picture is taller than wide (9:16, 3:4, 4:5) is never shortlisted from your own
  B-roll or the found library, never shown to the finder (a YouTube Short, or a listing with a portrait
  size), never downloaded when yt-dlp's look says its size, thrown out once the downloaded file shows it,
  never checked and never offered. Stills of any shape, square clips and clips of unknown size go on.
  Every option sends its size (`meta.width`, `meta.height`) so CutGood knows its shape. A project worked
  in FindGood itself takes any shape.

## Photo round (2026-10-09; every beat since 2026-10-15)

Since 2026-10-15 every footage beat gets the photo round, not only the empty ones (Simon: "can we just always
have a picture for every beat… it might not be good, but just as a backup, if I'm in a rush"): a beat with
footage gets up to two backup photos (it is told so), a beat with nothing gets its picture as below. Backups
have their own room: up to `PhotoRound.perBeat` (2) are sent beside the videos, never taking a video's place
(`postOptions`, `stillsLast`). Only a beat with no footage may have a tiny photo redrawn by AI; a backup under
500 pixels is left out. What follows describes the round for a beat with nothing.


Simon, looking at beats FindGood gave up on: "some of these gave up? Can we default to a highish res
image?" So, after the web rounds (and the parked clips that woke), a footage beat (wants video or
either) with nothing at all (no counted option of any kind: no video, no still, none of your own),
that the finder didn't give up on as unfilmable, gets one still-image round before it is reported
`gave_up` (`PhotoRound`, `FindRun.photoRound`). A beat with even one weak (close) video is left alone.
Only for a hunt from CutGood (a quota); once a hunt (`HuntQuota.photosTried`).

1. Wikimedia Commons is searched by the beat's readings, literal, broader then context (never the
   idea), then its subject's name and the words it is anchored on (a beat without readings: its
   subject, anchor and search ideas): at most 3 searches a beat (`PhotoRound.searchesPerBeat`), each one
   light request to Commons' API (no key), which answers with the original file's address, size,
   licence and author. Only pictures at the beat's minimum or more are listed.
2. One finder request for each few beats (`beatsPerHunt`, under the same "web searches at once"),
   stills only, at most 2 a beat (`PhotoRound.perBeat`): Commons' results first, then the press or
   media pages of the organisation the beat names, government and museum collections, agencies'
   handouts; never a stock library, a watermarked preview, a page of text or a video's screenshot.
   It is asked for the original image file, never a thumbnail. If the finder can't be asked, Commons'
   own best two stand in.
   **The open web, as a backup** (Simon: "use plain google images too as a backup"): Google Images has no
   free API and scraping it is against its terms, so FindGood never touches it. Instead the same
   request asks, as its last ask for a beat where Commons and the press pages have nothing usable, for
   a broad search of the open web with the finder's own web search (photo sites such as airliners.net,
   news articles, enthusiasts' and history pages): the direct image file at the largest size the site
   offers (a thumbnail or resized copy turned into the full one where the site allows), and the page
   it is on (`page`). It is folded into the one request, not a second one, because the finder already
   has the beats, Commons' results and its own searches in hand, and a second request would double
   the cost on exactly the beats that are hardest; the request count stays one per 3 beats.
   FindGood also tries the full-size file itself when an address is plainly a resized copy
   (`WebPhoto.fullSize`: WordPress's `-300x200`, a `?w=` or `?resize=` query), the copy if that fails.
3. Fetched as originals: a Commons thumbnail's address is turned back into its original's, a Commons
   file page is looked up for its original (`WikimediaCommons.original`). A still under its minimum
   (`StillSize.usable`: the long edge, and its crop to the video's frame keeping at least half of it)
   is deleted again (`Fetcher.Failure.smallStill`), never checked. A web photo meets exactly the same
   size rules, check and download cap (2 a beat) as any other (`Fetcher.stillTooSmall`). The rest get the found check's one
   look, as a clip does: since v7 a still that carries a watermark or a stock preview, or is mostly
   text (a document, a slide, a screenshot), fits none of its beats.
4. Sent with `meta.photo_round` and the photo's size (`meta.width`, `height`). A photo from any site but
   Commons (the open web or a press page) also carries `meta.source_page` and `meta.source_site`,
   because web photos are often copyrighted: CutGood shows "photo · from airliners.net" in the options
   list, tells the judge, and puts the page on the photo's marker in Final Cut. Landscape photos go
   before portrait ones for a landscape video (a headshot is allowed, after), then by fit.
5. Nothing usable: `gave_up` as before, its note now ending "and no photo either", so CutGood still
   makes an animation. The log says "B012: found a photo (2400×1600, Wikimedia Commons)." or
   "B012: no photo either; given up."

**Minimum size.** 1000 px on the long edge (`overlay.hunt.stillMinPixels`). For an old subject, when
nothing else was found, less will do (Simon: "the older the subject, the more acceptable a low-res
photo is"): `StillSize.minPixels(for:)` takes the latest year the beat names (its words, what it
shows, must-match, subject, its readings' subjects and searches, and the roles of the people in it, so
"chairman until 1966" counts; a decade counts as its last year). Before 1990, or no year but
historical words (vintage, wartime, biplane, newsreel…): 600 (`overlay.hunt.stillMinPixelsRare`), or 300
while AI enhancing is on and Codex is on this Mac (`StillEnhance.rareMinPixels`).
1990 to 2004: halfway, 800. 2005 on, or nothing to say it is old: 1000. The finder is told each
beat's minimum, and the log says why ("B004: an old subject (names 1971), so a photo down to 600
pixels will do.").

**AI enhance** (`overlay.hunt.enhanceRare`, on unless set off; Simon: "run it automatically for photos
under 500 px on their long edge"): a photo-round still under 500 px is used only for an old subject
(the rare tier above) and only once enhanced (`StillEnhance`). Codex, signed in on this Mac (the
finder's Codex model, else its backup's, else GPT-6.1 Sol; no role of its own, because CutGood's Models
pane offers every job on both CLIs and an image redraw only works on Codex), is asked with
`codex exec --enable image_generation -s workspace-write -i <photo> -` in a scratch folder to redraw it
about 1920 px on its long edge, faithfully: keep the aircraft, livery, markings, registration, people,
sky and composition; add, remove or invent nothing; only sharpen and denoise. Tested by hand: a 600×277
Commons photo became 1850×850 in 57 s (about 19,000 tokens), much sharper, composition kept, but it
still invents (clouds replaced, the sky bluer, a tail flag changed, lettering approximate). Through
FindGood's own code path (2026-10-09), a 330×137 Commons thumbnail of a 1959 Qantas 707 became 1947×808 in
77 s: sharp, composition kept, but a registration made up on the tail and the fuselage lettering
approximate. Codex once threw its image tool's picture away and resized the photo with ffmpeg instead,
so what is kept is always the image tool's own picture, found in Codex's `generated_images` by the
session `codex exec` prints (`StillEnhance.generatedPicture`); with none, the photo is left out. So the
original is kept beside it (a hidden `.<name>.original.<ext>`), its record's notes say "details may be
invented", and the option is sent with `meta.upscaled` "AI enhanced from 420×300", which CutGood shows
in the options list, the run log, the hunt table, the judge (told to prefer a real photo of usable
size when one exists) and an "AI enhanced" marker in Final Cut; FindGood sends AI-enhanced photos after
every real one. One at a time on this Mac, 3 minutes at most each. A failure (signed out, a usage
limit, out of time, no bigger picture) leaves that photo out with a line in the log; the hunt goes on.
A photo under 500 px for a newer subject, or with no Codex here, is left out ("Too small").

**Upscaling** (`overlay.hunt.upscaleRare`, off unless set): a photo-round still of 500 px or more but under
1000 px is made 1920 px on its long edge without inventing anything (`StillUpscale`), only where this Mac
has Real-ESRGAN (`realesrgan-ncnn-vulkan`): resampling alone (Lanczos) adds nothing, so it is never done
on its own. The original is kept beside it, and the option is sent with `meta.upscaled` ("Upscaled 3×
from 640×480").

What it costs, at most, per hunt: one finder request per few beats with nothing (3 beats a request,
the open web asked in the same request), one Codex enhance (about 20,000 tokens) per photo under 500 px
kept for an old subject (2 a beat at most),
up to 3 Commons searches a beat (light, no AI), up to 2 downloads and 2 checks (one look each) a beat,
one Commons lookup for a proposed file page. Only for beats that would otherwise have given up.

## Readings (v8 beats)

A beat made by the v8 beat pass (docs/BEATS_V8.md item 6) carries `readings`: its subject at a few
widths, narrowest first, each with 1–3 searches: literal ("Qantas A380"), broader ("Qantas"), context
("Sydney airport"), idea (a made picture). They reach FindGood in the beat's `meta` (Good Junk keeps
only its own beat fields and passes `meta` through as it is), and are read back into `Beat.readings`
(`HuntReadings`). An `idea` is the animation maker's and is never hunted. A beat without readings
hunts exactly as above.

- **Searched narrowest first.** Your own B-roll and the found library: the free search runs once per
  reading (the literal keeps the beat's must-match and people; broader and context don't), merged
  into the one shortlist, each reading its fair share, each clip labelled with the narrowest reading
  that found it. The text pick says each pick's reading and judges its fit against it; a context
  pick may be another airline's. The web: the two YouTube searches a round take the readings' searches
  in turn (the literal's first, then the broader's, then the context's), the archive the literal's
  subject; the finder is given the readings instead of the fallback ladder and search ideas, goes
  reading by reading with their own searches (at most one of its own per reading), and labels each
  proposal. The found check names the reading it saw and judges the fit against it.
- **Done.** While the rounds go on, a beat with readings is done when every reading has what it
  aims for (`HuntReadings.aims`). Simon hasn't settled how many (2026-10-08), so it is one setting,
  `overlay.hunt.readings` (CutGood's defaults, `org.cutgood.mac`), and `HuntReadings.Rule.standard`
  is the default when it isn't set:
  - `varied` (the default): the first reading that finds anything aims for two good options and each
    other reading one (a narrower reading with nothing yet still wants its one). With three readings
    that is four, the quota's `total`, which still caps it.
  - `two`: two in all, the best of the first reading that finds anything and one from the next reading
    that finds anything (until one does, the reading after the first is asked for it). A beat with one
    reading aims for two of it.

  Options of no known reading count for the first. Once the rounds are over, the plain rule (two good)
  stands. To try `two`: `defaults write org.cutgood.mac overlay.hunt.readings two` (FindGood reads it
  at each hunt); to change the default, the one line `Rule.standard` in `Readings.swift`.
- **Sent.** Each reading's share goes first (narrowest first, best first within it), then the rest,
  so a beat's room goes to different readings before a third of one. Every option of a beat with
  readings is sent with `meta.reading` (literal, broader or context), which CutGood shows beside the fit.

What it costs: no new round and no new request kind. Per beat and round: YouTube searches stay two,
the archive one, the finder's proposals at most three (`Hunter.perBeat`), the own and found text picks
one request for many beats as before. The finder is held to the readings' own searches plus one a
reading. What grows: a beat with readings wants up to four good options instead of two, so a beat
that two of its own (or two literal) would have made done now goes on to web round 1 for its broader
and context options: up to two more downloads and checks for that beat, and a share of one finder
request. Round 2 is still only for beats with nothing.
