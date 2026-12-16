# FindGood

FindGood is its own Mac app, released on its own schedule ([RELEASING.md](RELEASING.md)). This is its own standalone repo: the Swift packages it shares with CutGood (`CutGoodCore`, the Codex/Claude Code runner, contact sheets and scene changes; `CutGoodShots`; `CutGoodDownloads`) are vendored under `Packages/`, with `CutGoodCore` trimmed to the files FindGood needs. They were copied from the CutGood monorepo at FindGood 0.26.2; changes made there don't reach here unless they're copied over. CutGood reads FindGood's library through the sidecar format, not its code: see [the contract](docs/RECORD_FORMAT.md#the-contract-with-cutgood).

FindGood is the front end for collected footage. It keeps two footage libraries, each on its own drive, and never mixes them:

- **B-roll**: your own footage, distilled from the archive (the RAID). FindGood reads the archive and never writes to it. It classifies every clip from a contact sheet with Claude Code (or Codex), ranks the clips into tiers, and after you review them copies the kept clips, whole and at full quality, onto the B-roll drive.
- **Overlay**: footage found online (official channels, news sites national and local, archives, YouTube…), fetched project by project and pruned as videos are finished. Any drive or folder can be the Overlay library.

Each library says what it is in `.findgood/library.json`. CutGood's overlay step reads both and knows which is which.

A third kind, **Music**, holds the music CutGood makes, never footage: a `Music` folder beside the Overlay library, which CutGood makes the first time it files a track (or FindGood, from the Music tab). CutGood copies each track into `Made/<month>/` with a note saying how it was made, what it sounds like and where it was used; FindGood takes it in from the note ([the record](docs/RECORD_FORMAT.md#music-the-music-library)).

## Windows

- **Search** (the main window, ⌘1 B-roll, ⌘2 Overlay, ⌘3 Memes): the footage on one library's drive, read only.
  - Type words, and FindGood offers the filters they name as chips ("qantas a380" → Airline: Qantas, Aircraft: Airbus A380). **Said** searches what was said instead of what's shown.
  - The filter sidebar has its own search box ("Find a filter…"), Place (countries that open to their airports and cities), the common filters, and **More filters**.
  - Name variants share one filter: aircraft by family ("Airbus A380-800" is Airbus A380), and airlines when one name is another plus Airways or Airlines.
  - Hovering over a card skims through it. The detail panel keeps the technical side (tier, sounds, file, tokens) behind ⓘ.
  - **Show in Finder** on each card selects the whole media file, ready to drag into another app. It uses the library copy when available, otherwise the source file. The same action is on footage cards in Gather, including your B-roll.
- **Music** (⌘4, a tab of Search): the tracks CutGood made, newest first. Each plays where it is (one at a time, with a bar to move through it) and shows what it sounds like (or, not heard yet, the vibe it was asked for), its mood and instruments, tempo, length, who made it, the video it was made for, and the videos that used it. Words find a track by its description, mood, instruments, vibe, prompt, what it's good for and its videos; Used / Not used and who made it narrow them. Drag a track out into Final Cut or CutGood.
- **Gather** (⇧⌘G, or the Gather button): bringing footage in. Runs belong to the app, so closing this window doesn't stop them, and FindGood keeps running with no windows open.
  - **From the archive** covers the archive and the B-roll library.
    1. **Trips**: the archive and the B-roll drive side by side, with how far each trip has got. Tick trips, run the free pass (no AI), then **Classify** (with a token estimate first). Model and effort are under **AI settings**.
    2. **Review**: each tier, biggest first. `K` keep, `R` reject, `U` undo, arrows move.
    3. **Copy kept** is on the B-roll card.
  - **From the web** holds Find projects on the Overlay drive, one per video or segment, each in three steps:
    1. **Script**: paste it, and **Break into beats**. **How to look** holds the finder's instructions.
    2. **Beats**: what the viewer should see for each line, with what must match (aircraft, airline, era, place, person), video or still, or nothing to find. Correct any before hunting.
    3. **Footage**: each beat with the options found, your own B-roll that could serve it, and what else was tried. **Hunt** goes after every beat still short of three video options (two stills for a still beat).
  - A hunt goes in this order: your own B-roll, then clips already in the Overlay library, then the web, then the check. For a hunt CutGood sends, your own B-roll is picked by AI from its descriptions: the free search shortlists about 20 clips a beat (another airline's footage never makes the list), then one text-only request (split in parts for a big hunt; no contact sheets, so it's cheap) reads each beat against its shortlist, from each clip's description, shot list with times and facts, and picks up to three: exact, close or loose, the moment to take, and why. A clip that breaks what the beat must match isn't picked. The picks go to CutGood checked; when the AI can't answer (not installed, over its limit, a reply that won't read), the search's top three go instead, unchecked, as before. The **Your B-roll** list in a Find project is still the free search.
  - On the web: the finder (Codex with web search, Claude Code as the fallback) proposes pages and files, with FindGood's own YouTube results to hand, and its own search of the [Moving Image Archive](https://www.movingimagearchive.com) (public-domain films 1915–2008, searched by describing the shot, in the beat's years when its era is known), which comes first among archives, ahead of archive.org. A shot from the Moving Image Archive comes in as its whole film when that's within the length limit, else just the shot; the record names the archive as publisher, the film's producer, collection and rights in its credit, and where the shot sits in the film in its notes. FindGood fetches each whole, at its best quality, with its own yt-dlp and Deno (kept up to date in Application Support), converting to HEVC only what macOS can't play. It takes one or two downloads at a time per site, and a site that pushes back rests on that route while the others carry on (YouTube's "confirm you're not a bot" rests half an hour, then longer). YouTube requests carry proof-of-origin tokens from bgutil's helper, also kept up to date by FindGood. **Download routes** (the project's ⋯ menu) adds other ways out, named and in order, such as the warehouse over Tailscale (`socks5h://warehouse:1080`) or the iPhone's mobile data (plugged in with Personal Hotspot on, `microsocks -i 127.0.0.1 -p 1081 -b <this Mac's address on the iPhone's network>`, then `socks5h://127.0.0.1:1081`): this Mac goes first, then each route in order, for yt-dlp and FindGood's own requests alike. The sheet shows where each route reaches the web from and what's resting on it. Rests are kept in Application Support (`rests.json`), shared by every hunt, the app and the command line, so a new hunt or a relaunch goes straight to a route that isn't resting. A route that can't be reached is skipped for three minutes. Nothing waits for a resting site: when every route to it is resting, its searches are skipped and its clips parked ("LATER"), and the hunt goes on with everything else. Each hunt also has a time limit (3 hours; `huntDeadlineHours`, or `--deadline`), after which it finishes with what it has and parks the rest. A hunt from CutGood that ends with clips parked stays open for them (up to 8 hours; `heldHuntHours`, or `--hold`) while the next hunt goes ahead; when their site wakes they're fetched and checked between hunts and their options sent to the same hunt, which is then reported done, with a note in plain words on what waited. A stop or a timeout ends a download or AI request and everything it started: asked first, then made to, five seconds later. Each video is then read like B-roll and checked against its beats: exact, close or loose, and the moment to take. The whole video stays; the moments are notes. A stopped hunt picks up where it left off.
  - **Source tiers.** Every found clip's source has a tier, worked out by FindGood from who published it, never taken from the finder's word: **1** news outlets and broadcasters and their archives, film archives (the Moving Image Archive, British Pathé, AP, Reuters, NFSA, archive.org) and the subject itself (the airline, airport, maker or company the beat names: its own channel, newsroom, media centre or site, marketing films and press b-roll included); **2** museums, governments, universities, trade press; **3** unknown channels and sites, and re-uploads (judged by the picture); **4** individual creators, reviewers, vloggers, spotters, explainer channels. YouTube is a host, not a source: a channel's tier comes from the source list, by its id, @handle or name. An unknown YouTube channel is Tier 3 (unknown); a verified badge alone doesn't change that, but a verified channel whose name is an organisation the beat names (its subject, what must match, its people) is Tier 1. A title that reads like a creator's (review, trip report, vlog, "I flew", reaction, POV, explained, unboxing, "first class experience"…) is Tier 4 (a creator) unless the channel is listed. Tier 3 is **unknown** (2026-10-12: "a random channel uploading 2004 American Airlines commercials is completely fine"): an unknown channel or site is fetched and judged by its picture, and counts like any other once the check says it is clean footage; the check turns a creator's own video (talking to camera, a vlog) into Tier 4. **Tier 4** is a creator by its title or the denylist and is not a source at all (2026-10-07): never fetched, offered or counted, and a creator clip already in the library stays there unused; options sort by fit, then tier. The finder sees each YouTube result's channel, @handle, badge and tier, and never a creator's result. One of a beat's two YouTube searches runs inside the channel of an organisation it names, when FindGood knows its handle (`https://www.youtube.com/@qantas/search?query=…`), never adding a request. A creator's video is never fetched. When a hunt has enough, how it goes and what CutGood's numbers mean: [docs/HUNT_RULES.md](docs/HUNT_RULES.md). The finder is told to search the newsroom of every organisation a beat names; a page on a listed newsroom with several videos becomes one candidate per video, with the page's licence wording ("For editorial use only") as their credit, and a media library behind a sign-in is noted for fetching by hand. CutGood shows the source on each option (`EXACT · BBC NEWS`, a creator's in amber as `CLOSE · CREATOR`).
  - **The source list** is `.findgood/sources.json` in the Overlay library, made on first use from a built-in list and editable: `channels` (YouTube channel ids or @handles, with a name and tier), `sites` (domains), `newsrooms` (an organisation, its domain, newsroom pages and channel handle), `learned`, `denied` and `blocked`. A keep in a Find project teaches it: a kept clip's unlisted channel or site is learned (Tier 1 when verified or the finder called it news, an archive or official, else Tier 2); a rejected Tier 3 clip's channel is denied. A list from an older FindGood gains the new built-in entries and keeps everything else.
  - **No stock footage.** A stock library's preview carries its watermark, so it is never used. Nothing is fetched from Getty Images (any country's site), iStock, Shutterstock, Alamy, Pond5, Storyblocks or Adobe Stock ("Stock library preview: Getty Images"); this list is in code. The check also looks at every frame for a stock library's watermark (a logo or name, often large and see-through across the middle, often with a clip number in a corner). A clip with one is thrown out whatever else the check said: no beats, never offered, never a last resort ("Thrown out: a stock library's watermark is in the picture"), and its channel or site goes on the `blocked` list, so nothing more of theirs is fetched. A listed source (a broadcaster, an archive such as AP, Reuters or British Pathé, the subject's own) is never blocked, only that clip; a TV channel's corner logo is not a stock watermark. Clips still offered that were checked before this (`findgood.found.v3`) are checked again on the next hunt of their beats, from their saved contact sheets, without downloading anything. You can add your own `blocked` entries, like `denied` ones.
  - **Taking back what was sent.** Options already sent to CutGood are withdrawn when their clip is thrown out later: a stock watermark seen on a second look, a stock library's own site, an uploader blocked since, or your own reject (in Review or in the project). Signed in, FindGood sweeps the clips it sent (`foundFor` on each sidecar) after every hunt and every 10 minutes while idle. It checks again up to 6 clips a sweep that were sent with an earlier check (from their saved contact sheets), then sends each thrown-out option's withdrawal to Good Junk (`POST /v1/hunts/withdraw`) with the reason, for every hunt of that segment, open or finished. CutGood drops it from the beat's options and from a pick, and says why. A withdrawal Good Junk took is noted on the sidecar (`foundFor[].withdrawn`), so it is sent once and survives a relaunch; one that couldn't be sent goes on the next sweep.
  - A beat that names its subject (`MUST SHOW (person, specific): Bill Franke …: their face: an interview, a press photo, a conference, or a named lower-third`) says so to the finder, the check and the B-roll picks. A clip counts for a beat that must show a named person only when that person can be identified. Found footage also records `named_people` (from the title, captions, lower-thirds, or plainly them), so a person found once is found locally next time; a library's saved brief is not changed by it.
  - A project still on an earlier default **How to look** takes the new default when it's next hunted; one you edited keeps your words.
  - The drives and the brief (what the AI is told about the footage) live in Gather's header.

## The library folder

```
<library>/
  .findgood/brief.json          the brief
  .findgood/sources.json        Overlay only: the source list and its tiers
  .findgood/catalog/<id>.json   a record for every clip seen, kept or not
  .findgood/sheets/<id>.jpg     contact sheets
  .findgood/index.sqlite        search index, rebuilt from the records
  .findgood/cache/              the records as last read, so the next launch reads only what changed (docs/PERFORMANCE.md); delete at will
  MAY-26/MAA-BOM/ACTION4/DJI_…MP4                 kept clip, same folders as the source
  MAY-26/MAA-BOM/ACTION4/DJI_…MP4.findgood.json   its sidecar: everything FindGood knows
  MAY-26/MAA-BOM/ACTION4/DJI_…MP4.sheet.jpg       its contact sheet
```

An Overlay library has the same layout, plus `.findgood/projects/<project>/project.json` for Find projects (the script, its beats, and every candidate with how it fits each beat). Fetched files go in `Found/<project>/`, named `Publisher - Title [id]`. Its records carry `origin` (where each clip was found: the page, publisher, channel with its id, @handle, badge and followers, the source's `tier` and `tierReason`, and the credit).

The sidecar JSON is the source of truth, and SQLite is only a cache. The folder is self-describing, so it can be uploaded to the cloud as-is. A clip's id is a fingerprint of its bytes (its size plus 1 MB from the start, middle and end), so it doesn't change when the file is moved or renamed.

## Running

```
scripts/fetch-sparkle.sh                 # once on a fresh clone, before swift build/test (Sparkle into Vendor/, gitignored)
/tmp/xcode-dd/xcode-lane.sh findgood-spm bash -c 'swift test --scratch-path "$XCODE_DD"'   # build + test on this Mac
scripts/make-app.sh [--install]          # /tmp/xcode-dd/findgood-spm/FindGood.app and findgood
scripts/make-app.sh --preview            # app-only /tmp/xcode-dd/findgood-spm/branding-preview/FindGood.app
scripts/release.sh --notes "…"           # a signed, notarised release that installed copies update to
swift run FindGoodApp --library <folder> --overlay <folder> --source <folder>

# The released app carries the CLI; link it once to run it from anywhere:
#   ln -sf /Applications/FindGood.app/Contents/Helpers/findgood /usr/local/bin/findgood
findgood index  --source <raid folder> --library <library> [--only MAA-BOM] [--paths list.txt] [--limit 10] [--jobs 6]
                [--model gpt-6.1-sol] [--effort medium] [--claude] [--reclassify] [--local-only]
findgood report --library <library> [--tier definitely]
findgood search --library <library> qantas fog
findgood music  --library <music> [--take-in] [--used | --unused] playful strings

# Find, in the Overlay library:
findgood project  --library <overlay> --name "ANA 777" --script segment.md
findgood beats    --library <overlay> --project ana-777
findgood hunt     --library <overlay> --project ana-777 [--beats B001,B002] [--rounds 2] [--cookies-from safari]
findgood coverage --library <overlay> --project ana-777
findgood fetch    --library <overlay> <url>      # try the downloader on one address
findgood routes   --library <overlay> --proxy socks5h://100.1.2.3:1080   # where each route reaches the web from
```

`--local-only` does only the free work on the Mac: camera, month, place (GPS and the airports in folder names), sun position, voices and sounds (Apple's sound classifier), picture changes, and contact sheets. It makes no AI requests. What each clip records is described in [docs/RECORD_FORMAT.md](docs/RECORD_FORMAT.md).

The default AI is Claude Opus 5.5 at medium, through Claude Code on the Claude subscription. It costs about 8,000 to 12,000 tokens a clip, or about $0.08 to $0.12 API-equivalent. If it hits its usage limit, the run moves to Codex (`gpt-6.1-sol`). `--codex` starts on Codex instead, and `--no-fallback` stops at the limit. Long clips (10 min+) get two contact sheets (`--sheets paged`).

`findgood compare` runs the same clips through several model:effort pairs side by side; see [docs/MODEL_COMPARISON.md](docs/MODEL_COMPARISON.md) for the September 2026 results.

In the app, the **Ingest** screen lists the source's trips and how far each has got. From there you run the free pass, then Classify (with a token and cost estimate first), then review a trip. Clips are classified one per request, because batching several contact sheets scrambled which description went with which clip.

## Home base and vault

On the Mac that holds the master footage (the Studio), FindGood can be the **home base**: it takes trip uploads and
files them into the RAID with an arrival receipt, applies changes made on travel drives (mirrors), backs the master up
to Google Drive, and answers CutGood, PilotGood, PackGood and agents over HTTP and MCP. The design is
[docs/VAULT.md](docs/VAULT.md); the API is [docs/API.md](docs/API.md); Drive backup is [docs/BACKUP.md](docs/BACKUP.md).

### Setting it up

1. **Pick the libraries.** In FindGood, choose your B-roll, Overlay and Music folders (or make libraries on the
   Libraries page). The home base serves those.
2. **Set where trips go.** On the Studio, in Settings › Home base, set **Trips go to** to the RAID's RawFootage folder.
3. **Turn on the home base** on the Studio: Settings › Home base › **This Mac is the home base**. Leave the Studio on.
4. **Install Tailscale on both Macs** (the Studio and the laptop), signed in to the same tailnet, and leave it on.
   Pairing only works over Tailscale (or on the Studio itself): the 6-digit code is short, and Tailscale's encrypted
   link keeps it away from anyone else on the network.
5. **Pair the laptop.** On the Studio, in Settings › Home base, choose **Add a device** › **This is another Mac with
   FindGood**: it shows a code and the Studio's Tailscale address (like `simons-mac-studio.tail2b4c.ts.net`). On the
   laptop, in Settings › Home base, type that Tailscale address and the 6 digits. The code works once, for 10 minutes.
   The laptop keeps to its own travel drive. Once paired it reaches the Studio at home or away.
6. **Optional, Google Drive backup.** Install rclone (`brew install rclone`), run `rclone config` once to connect
   Google Drive, then in Settings › Backup type the Drive folder (like `gdrive:FlightFormula/RawFootage`) and start it.
   It copies a little each night and never deletes anything.

```bash
# Bring a library into the vault: its permanent id, its organisation, the RAID as its add-only master (dry run without --yes).
findgood vault-init --library <folder> --org "Flight Formula" --name "Flight Formula B-roll" --master /Volumes/LocalRAID/FlightFormula/RawFootage --yes

# Run the home base (the app's Settings › Home base does the same): trips filed into --master, Drive backup of it.
findgood serve --library <folder> --listen lan --master /Volumes/LocalRAID/FlightFormula/RawFootage --drive gdrive:FlightFormula/RawFootage

# MCP for an agent (on this Mac, or against a base with FINDGOOD_URL and FINDGOOD_TOKEN).
claude mcp add findgood -- findgood mcp

# Who may reach the base.
findgood tokens add --name "CutGood on the Air" --scopes read,preview,original
findgood tokens list
findgood pair-code --for app --scopes read,preview --name "iPad"   # pair over Tailscale, or on the base itself

# Google Drive backup (plain mirror, upload only; state in the base's folder, never on the master).
findgood backup plan|run|status|pause|resume --master <root> --remote <remote:path> [--library <folder>]

# The free pass over videos that arrived from trip uploads.
findgood vault-index-arrivals --library <folder>
```
