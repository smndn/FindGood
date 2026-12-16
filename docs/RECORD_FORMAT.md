# FindGood record format (`findgood.clip.v2`)

There is one JSON record per clip. It lives in `.findgood/catalog/<id>.json`, and in a `.findgood.json` sidecar beside the clip once the clip is copied into the library. The record is the source of truth. The SQLite index and the app's filters are built from records and can be rebuilt at any time.

Version 1 records still read. Their `entities` become `facets`, and their `bestMoments` stand in for shots. Free facts and sheets in an older shape are dropped and recomputed, never the whole record. A record that cannot be read is left alone, not overwritten.

## The contract with CutGood

FindGood and CutGood are separate apps. They share no running code at the library boundary: CutGood (and anything else, such as a cloud copy) reads a FindGood library folder, never FindGood's internals. What a reader can rely on:

- `.findgood/library.json` says which library a folder is: `{"schema": "findgood.library.v1", "kind": "broll" | "overlay" | "music", "name": …}`. B-roll is your own footage; Overlay is footage found online; Music is the music CutGood makes ([below](#music-the-music-library)). A folder from before this file existed is B-roll. They never mix, so a reader can treat them as separate sources. Music is never footage: a reader searching footage leaves a Music library out.
- Since the vault, `library.json` also holds `id` (`lib_` + 26 lowercase base32 characters: made the first time FindGood writes the file, never changed, the same on every drive holding this library), `org` (`{"id"?, "name"}`, who it belongs to) and `formerNames` (every name it had before, oldest first). A file without them is from before the vault; reading it never adds them. Renaming a library keeps the old name in `formerNames` and leaves the folder's name alone, so **a reader that matches a library by name must also check `formerNames`**: CutGood's `MediaResolver.Library.isNamed` checks the id, `<kind>:<name>`, the name, the kind and the folder name, and should check each former name the same way (`broll:<old name>` still resolves).
- A clip in the library is the media file plus `<file>.findgood.json` beside it, in this format. A sidecar is written only once the copy is complete, so a clip without one is not in the library yet. The sidecar is the record without `locations` and `rev` (below), so a verify pass or a sync never rewrites a file CutGood watches; it does carry `sha256` once it is known.
- `schema` names the format. Within `findgood.clip.v2`, changes only add fields, and readers ignore fields they don't know. Renaming or removing a field, or changing what one means, makes a new schema (`findgood.clip.v3`) and a note here; FindGood keeps reading the old one and rewrites records as it meets them.
- `id` is stable for the same bytes, so a reader can remember clips by id across moves, renames and drives.
- `.findgood/` (catalog, sheets, SQLite index, record index in `cache/`, snapshot) belongs to FindGood and can change at any time. Readers use the sidecars.
- A library can sit right inside another's folder (a drive that was one library, later split into a B-roll and an Overlay folder, keeps the old `.findgood` at its top). Its clips are its own: a reader walking the outer library leaves out any folder holding a `.findgood` of its own.
- On the same Mac, CutGood also looks in the two folders chosen in FindGood, read from FindGood's settings (`org.cutgood.findgood`): `library` is the B-roll library, `overlay` the Overlay library. FindGood keeps those keys, and keeps them as absolute paths.
- Readers never write into the library. Decisions such as keep/reject are FindGood's.

## Top level

| Field | What it holds | Cost |
|---|---|---|
| `id` | `fg1-…`: a hash of the size plus 1 MB from the start, middle and end. It stays the same when the file is moved or renamed. | free |
| `source` | The root folder, the path from it, size and modified date. `folders` is derived from the path. | free |
| `media` | Duration, displayed size, fps, codec, recorded time (UTC, plus the camera's local time when it wrote one), GPS, make and model. | free |
| `facts` | What the Mac works out itself (see below). | free |
| `sheet` | Contact sheet layout and each frame's time. | free |
| `classification` | The AI's reading (see below). | one AI request |
| `review` | `keep` or `reject`, with the date. Only a reviewed keep is ever copied. | you |
| `library` | Where the copy is, once copied. | |
| `problem` | Why the clip could not be read or classified. | |
| `origin` | Overlay only: where a found clip came from (below). | |
| `usage` | Overlay and Music: the finished videos that used it, `[{project, at}]`, oldest first. A music track's come from CutGood's note and add `videoId`, `segmentId`, `segmentTitle` and `how` ("sent"). | |
| `rating` | Overlay only: 1–5, given after a video is finished, to decide what stays on the drive. | you |
| `foundFor` | Overlay only: every Good Junk beat the clip was offered for, `[{productionId, segmentId, beatId, at}]`, oldest first. Added when FindGood posts it as an option for a hunt from CutGood. A clip found for one production is there for every later one. | |
| `shotIndex` | The clip split into the shots an editor would use, each framed and, for B-roll, described in the shot language (below, and `docs/SHOT_LANGUAGE.md`). Absent until indexed. | free, then about one AI request per ten B-roll shots |
| `music` | Music only: how a track was made and what it sounds like, copied from CutGood's note (below). Present on every record in a Music library, empty for a track dropped in by hand. | free |
| `sha256` | The vault: the whole original's SHA-256, lowercase hex, once it was read in full (below). In the sidecar too. | one full read |
| `rev` | The vault: the home base's revision of this record, raised on every change it applies. Catalogue only, never in a sidecar. | |
| `locations` | The vault: every place the clip's bytes are (below). Catalogue only, never in a sidecar. | |

## `locations`: where the bytes are (the vault)

The vault ([VAULT.md](VAULT.md)) keeps a library's files in several places: the master (the RAID, only ever added to), mirrors (the library folder on an SSD), and backups (Google Drive). They are listed once per library in `.findgood/locations.json` (`{"schema": "findgood.locations.v1", "locations": [{id, name, kind, role, root, volumeUUID, addresses, addOnly}]}`); `kind` is `volume`, `googleDrive`, `base` or `remote`, `role` is `master`, `mirror` or `backup`. A drive is found by its `volumeUUID` however it mounts, else by its `root` folder.

Each record's `locations` says which of them hold the clip:

| Field | What it holds |
|---|---|
| `at` | The location's `id` (`loc_…`). |
| `path` | From the location's root; absent when it is the record's `source.relativePath` (the RAID, a mirror and the Drive mirror keep the same folders). Never absolute, never with `..`: FindGood refuses such a path. |
| `role` | `original`, `proxy` or `sheet`. |
| `sha256`, `bytes` | The bytes there, when they were read. |
| `verified` | When the bytes there were last read in full and matched the record's `sha256`. **A copy without it doesn't count as a copy**: name and size find candidates, only the hash proves one. |
| `remoteId` | Google Drive's file id, when known. |

The record's own `sha256` is set the first time the master's copy is read in full, and only when that file is the right size and has the clip's `fg1-` fingerprint. A copy read before then is noted with its own hash but not `verified`. A link is never a copy. `findgood vault-init` gives an older library its id and locations; the copies it lists are unverified until a verify pass reads them.

These fields are new within `findgood.clip.v2`: readers that don't know them ignore them. A FindGood from before the vault drops them when it rewrites a record, so once a library is in the vault, only a FindGood with the vault should write to it. The record cache (`.findgood/cache/records-v3.sqlite`) is kept apart from older versions' (`records-v2`) for the same reason.

## `origin`: found footage

| Field | What it holds |
|---|---|
| `url` | The page it was found on: a video page, an article, a newsroom post. |
| `publisher`, `channel` | Who put it out ("Singapore Airlines", "RTÉ News"), and the channel or account when that differs. |
| `title`, `published` | As the publisher gave them. |
| `fetched` | When FindGood fetched it. |
| `project` | The Find project it was fetched for. |
| `sourceKind` | How the finder ranked the source: official channel, news outlet, archive, re-upload… An unknown uploader's clip the finder called `creator` is a creator's (never offered or counted). |
| `videoKind` | FindGood 0.17.0: what kind of video the found check saw: `commercial`, `official`, `news`, `archive`, `interview`, `talk`, `footage`, `spotter` or `personal` (`FootageKind`). A `spotter` or `personal` clip is a creator's, whoever put it up. Absent for a still, and for a clip not checked since. |
| `credit`, `notes` | A credit line to use on screen, when one is needed, and anything else worth knowing (the video's own address when it was found inside an article). |

Found files live under `Found/<project>/` in the Overlay library, whole, as fetched (or converted to HEVC when macOS couldn't play what the site sent). A still (a photograph or document) has `media.durationSeconds` 0 and `media.codec` `"still"`; its sheet is the picture itself, and its classification has no `shots`.

**Pruning** (`findgood prune`) only ever offers found clips you haven't kept: ones you rejected, and ones
never used in a finished video and not found for any production in the last few months (6 by default)
or the last few productions (5 by default). Clips rated 4 or 5, or reviewed as keep, always stay.

Which moments of a found video suit which beat of a script live in the Find project (`.findgood/projects/<project>/project.json`, `candidates[].matches`: beat, fit `exact`/`close`/`loose`/`none`, start and end seconds, note), not in the record: one video can serve several projects.

## `music`: the Music library

CutGood files every music track it makes (picked or not) in a library of kind `music`, beside the Overlay library: `Made/<YYYY-MM>/<YYYY-MM-DD> <vibe> · <provider> · <take id>.mp3`, with its note beside it, `<file>.cutgood.json` (`cutgood.music-note.v1`). CutGood owns the note; FindGood only reads it. FindGood watches `Made/` (at launch, and when it changes) and takes each track in: the same `fg1-` id as any clip, `source`, `library`, `media` (the sound's `durationSeconds` and `codec`, such as `mp3` or `pcm`; `width` and `height` 0), and `music` and `usage` from the note. No AI is asked: what a track sounds like was heard by Good Junk before CutGood filed it. When the note changes (CutGood adds a use when a video is sent to Final Cut), the record is read again from it. A track without a note is taken in with what can be measured and an empty `music`. Music is never classified, sheeted, shot-indexed, offered by a hunt or pruned.

| Field | What it holds |
|---|---|
| `takeId`, `goodJunkId` | The take in CutGood and in Good Junk. |
| `provider`, `providerName`, `model` | Who made it: `lyria`, "Lyria 3.5", `lyria-3.5`. |
| `made` | When it was made. |
| `vibe`, `why`, `prompt`, `exclude` | What was asked for: the vibe in a few words, why, the prompt sent, and what to leave out. |
| `madeFor` | The video and segment it was made for: `videoId`, `videoTitle`, `segmentId`, `segmentTitle`, and the stretch, `fromSeconds`, `toSeconds`. |
| `measured` | CutGood's own beat tracker: `seconds`, `tempoBPM`, `beats`, `bars`. The tempo is never the listener's guess. |
| `heard` | What Good Junk's listener heard, or absent when it wasn't heard: `description` (a sentence or two), `instruments`, `mood`, `energy` (low, medium, high), `density` (sparse, medium, busy), `hasDrums`, `hasVocals`, `changes` (what happens over time), `goodFor`, `weakSpots`, `model`, `at`. |
| `noteRead` | The note as last read, `{modified, bytes}`: a note that changed since is read again. |

The Music tab (⌘4) finds a track when every word is in its description, mood, instruments, vibe, prompt, good-for, or the videos it was made for and used in; filters are Used / Not used and who made it.

## `shotIndex`: shots, free on the Mac, then described

Found videos are cut at their edit points (ffmpeg's scene detector over every frame, when ffmpeg is installed; else the picture changes in `facts`); your own footage is one take. A shot of 8 seconds or more, and every own take, becomes its good windows: steady, sharp, a different view each. Apple Vision scores every piece on the Mac. `version` is `ShotFinder.version`: a newer one finds the shots again, keeping descriptions where a shot's id and edges are unchanged.

| Field | What it holds |
|---|---|
| `version`, `at`, `method` | How the shots were found: `ffmpeg`, `frames` (no ffmpeg) or `take` (own footage). |
| `cuts` | Every cut point found, in seconds. |
| `picture` | `aspect` (width over height), `active` (the picture inside any black bars), `bugs` (logo bugs and wordmarks on every shot), `captioned` (share of shots with captions burned in: high on a news site's re-cut), `marks` (the small solid logos that can be painted out, as found). Rectangles are `{x, y, w, h}` fractions of the frame from the top left. |
| `shots[]` | In time order: `id` (`s7`, or `s7w2` for a window of shot 7), `start`, `end`, `flags` (short, black, frozen, title, view-change, repeat), `looks` (Vision's aesthetics, −1…1, compare within a clip), `sharp`, `motion`, `hash` (a 64-bit picture hash, hex), `sameAs` (`<clip id>#<shot id>` showing the same picture), `captions` (caption bands), `face`, `subject` (what draws the eye), `framing`, `use`, `about`. |
| `framing` | `any` (the largest clean rectangle from 1.2:1 to 2.4:1: the default), `keep` (the picture's own shape), `fill` (16:9), `vertical` (9:16), each `{rect, aspect, keeps}`; `clean`, the same on the painted copy, avoiding only what painting can't remove; `paintOut` when every bug on it is painted out. |
| `cleaned` | `relativePath` (in the library), `marks`, `at`: the copy with the small logos painted out (`<name>.clean.<ext>` beside the clip). Readers use it, with each shot's `clean` framing, when the file is there. |
| `use` | From the AI's triage: broll, talking, graphic, title, unusable. Own footage is broll unless the clip is someone talking to camera. |
| `about` | B-roll only: `description`, `subjects[]` (`type`, `name` from the shared list in CutGoodCore's `ShotNames`, `sure` seen/likely/guess, `evidence`, `variant` such as a livery, `new` when the list lacked it), `view`, `action`, `size`, `motion`, `role`, `render`, `era` (`from`, `to`, `evidence`), `problems`, `quality`, `mood`, `search`. |
| `described` | `model`, `promptVersion`, `at` of the AI pass; absent until it ran. |

Readers take the described B-roll shots (`use` broll, an `about`, no `sameAs`, not short, black or a title) in place of `classification.shots`; until a clip is described, its classifier shots stand. A shot's feature prints, used only to confirm two shots are the same picture, live in `.findgood/prints/<id>.json`, and names the AI added in `.findgood/names.json`.

## 360 recordings

One raw Insta360 recording has one clip. Its `source` and `fg1-` fingerprint belong to the primary `.insv` (normally the `_00_` lens). A second lens, preview, or photo never creates another clip. A flat export such as an MP4 is still an ordinary video.

- `facts.capture360.bundle` holds the capture ID (primary relative path), kind and ordered `members`. Each member has `relativePath` under the source root, `role` (primary, lens, preview, photo or sidecar), `bytes` and an optional `sha256`. A listing alone does not verify a copy.
- `facts.capture360.analysisPath` names the member used for `media`, speech, transcript, picture changes and sheet. FindGood tries the LRV first, then the primary lens. Dimensions and frame rate describe that view. `previewModified` helps a rescan notice a replacement preview.
- If neither file yields pictures, the record keeps its bundle and folder facts. `problem` reads “No preview yet”, `orientation` is `unknown`, and `analysisPath`, `media` and `sheet` are absent. The next scan tries again.
- Search includes the word `360` and the Kind filter value `360` even before classification. This is independent of the AI's `classification.kind`, so a recording can also be a window view, for example.

## `facts`: free, local, recomputed when their `version` changes

| Field | How |
|---|---|
| `camera` | The file's model tag, tidied ("DJI OsmoAction4" → "DJI Osmo Action 4"), otherwise the camera folder name. |
| `month`, `day` | The camera's local date when it wrote one, else the UTC date, else a folder like `MAY-26`. |
| `orientation`, `slowMotion` | Picture shape; slow motion means 90 fps or more. |
| `routeAirports` | IATA codes in the folder names (`BOM-KUL-ADL`). Month names never count. |
| `gpsPlace` | GPS matched to the bundled airport list. Within 8 km it's that airport, otherwise that airport's city. It always has a country and a region. |
| `sun` | The sun's elevation at the recorded time and place, and from that night, blue hour, golden hour or day. Only worked out when there's GPS. |
| `speech` | Apple's sound classifier on the audio: how much of the clip has a voice, the longest stretch, the stretches themselves, and other sounds heard for at least a sixth of the clip (aircraft, rain, crowd…). |
| `visual` | Small frames compared by colour: where the picture changes sharply, and overall movement (near 0 means locked off). |

The quick facts (place, camera, month, route, sun) are recomputed on every pass. Speech and picture changes are only redone when `version` changes.

## `classification`: one request per clip

These are asked for every clip whatever the brief says. Answers outside a list are dropped, so filters only ever hold known values.

| Field | Values |
|---|---|
| `tier` | definitely, likely, unsure, unlikely, reject |
| `kind` | b-roll, timelapse-source, timelapse, window-view, talking-to-camera, mixed, unusable |
| `quality` | 1–5, how good it looks |
| `hero` | a standout clip for an opening or thumbnail |
| `light` | day, golden-hour, blue-hour, night, indoor |
| `weather` | clear, partly-cloudy, overcast, rain, fog-haze, storm, snow, not-visible |
| `people` | none, passengers, crowd, crew, creator |
| `mood` | calm, busy, dramatic, luxurious, gritty, playful |
| `issues` | reflections, dirty-window, shaky, obstructed, too-dark, blurry, overexposed |
| `description`, `tags`, `reason` | free text |
| `shots[]` | the distinct shots inside the clip (below) |
| `facets` | the brief's own lists (below) |
| `model`, `effort`, `promptVersion`, `briefId`, `tokens`, `at` | how it was asked and what it cost |

### `shots[]`: what search and automatic overlay use

Each shot has `start` and `end` in seconds, a `description`, `subjects` (short nouns), a `size` (wide, medium, close, detail, pov), a `motion` (static, pan, tilt, handheld, gimbal, moving-vehicle, zoom), a `role` (establishing, cutaway, detail, transition, reveal, atmosphere), a `quality` and `hero`.

Times come from the contact sheet's frame stamps, which are coarse. So each edge is snapped onto a detected picture change when one falls within half a frame's spacing.

## `facets`: set by the brief (the aviation preset)

| Key | Filter | Values |
|---|---|---|
| `airlines` | Airline | free text: usual English name |
| `aircraft` | Aircraft | free text: "Boeing 787-9", else the family, e.g. "Airbus A320 family" |
| `registrations` | (search only) | exactly as painted |
| `airports` | Region, Country, Airport | IATA codes, only when the shot is at the airport |
| `cabin_class` | Cabin class | first, business, premium-economy, economy |
| `seat_product` | Seat product | free text, only when clearly recognisable (Qsuite, Allegris…) |
| `flight_phase` | Flight phase | check-in, lounge, boarding, taxi, takeoff, climb, cruise, descent, landing, deplaning, not-flying |
| `setting` | Setting | terminal, lounge, apron, runway, aircraft-exterior, cabin, seat, galley, window-view, in-flight-exterior, city, landscape, hotel, food, transport, other |
| `visible_text` | (search only) | signage, flight numbers, gates |

Another kind of channel writes its own brief with its own facets, e.g. a tech reviewer with `product` and `brand`. Each facet becomes a filter automatically.

## Where a clip "is"

`places` is derived, not stored. The GPS place comes first, then any airports the AI saw, and only if there's neither, the route airports from the folder names. Region, Country and Airport filters match any of them.
