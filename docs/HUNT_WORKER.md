# The hunt worker

FindGood takes B-roll hunts from CutGood through Good Junk (`GoodJunkWorker`). This page covers how it keeps
going through a relaunch, how held clips get fetched, and how much it does at once.

## After a relaunch

- The hunt being worked is saved in `~/Library/Application Support/FindGood/goodjunk-current.json`, next to
  `goodjunk-worker.json` and `goodjunk-held.json`. It holds the hunt and segment, when this Mac took it, the
  Overlay options sent (`beat/clip`), your own B-roll sent per beat, and whether your own B-roll is done.
- Good Junk's claim gives a worker its own unfinished hunt back before anything else. When that is the saved
  hunt, FindGood says "Resuming … after a relaunch". It carries on from the project on the Overlay drive. It
  doesn't pick your own B-roll again or send an option twice. It uses both what it saved and what
  `GET /v1/hunts/:id` says, so either one is enough on its own.
- A cancelled run (Take hunts off, signed out, drives changed) gives the hunt back with
  `POST /v1/hunts/:id/release`. A clean quit does the same (the app waits up to 5 s) but keeps the saved file,
  so the hunt carries on after the relaunch if it comes back. A Good Junk without the call leaves the hunt
  to its 10-minute lease, as before.

## Held clips

A hunt that ends with parked clips is held open (`goodjunk-held.json`). A lane of its own fetches and checks
those clips, a batch of 4 at a time, beside whatever hunt is running. It no longer waits for the queue to
empty. The lane never works a project that another run is working. The Overlay run lock is counted within
the process (`RunLock`), so the lane and a hunt can both hold it. Another process (the command line) still
can't take it.

The held hunt's note says what is really waiting. Clips whose site rests on every route "wait for YouTube,
resting on every route". Clips left at the 3-hour limit "are fetched next".

The lane's log lines start with "Waiting clips for <segment>:". Gather doesn't treat them as the stage of the
search that is running.

## Files for CutGood

CutGood's agent on the iPhone has no drives. When it picks an option from a hunt, it asks Good Junk for that clip as
a file, maybe only a stretch of it (Good Junk's `docs/contracts/goodjunk.deliveries.v1.md`). A lane of its own
(`DeliveryLane.swift`) beside the hunt and link lanes polls every 15 s and takes one at a time: deliveries Simon
asked for, for a clip this Mac found or in a library it has attached. It finds the file under the library's root (by
the result's path, else by its record), exports it into a temporary folder and streams it up, then says it's done.

- A video: the stretch asked for, as an MP4 of at most 1080p in HEVC. When that is over 95 MB it tries 720p H.264,
  and when that is too, it fails with "ask for a shorter one".
- A still: the original file. A type Good Junk doesn't take (BMP, say) goes as a JPEG.
- Why it couldn't is sent in plain words, for the agent to say: "The Overlay SSD drive isn't attached." Nothing in
  the library changes. A Good Junk without deliveries rests the lane for half an hour.
- It reads only from the library the delivery names (its kind and name, as this Mac's heartbeat gives them), else it
  fails with "it isn't this Mac's to send". Only a regular video or picture file whose real place, every symlink
  followed, is inside the library's real root is sent; a clip id that isn't a plain id never reaches the catalog.
- Every call after the claim sends the claim's token. The lease is renewed every 2 minutes through the export and the
  upload; `409 lease_lost` stops it there, unsent and not failed.

## Finds for CutGood

The agent's `footage_find` queues an urgent hunt of one beat, under the reel's own production. A lane of its own
(`UrgentLane.swift`) claims them (`kinds: ["urgent"]`) every 15 s, one at a time, beside the hunt being worked, so a
find never waits behind a long Overlay hunt. It searches as a hunt does, sharing the run lock, site rests and photo
turn, with at most 2 searches, 2 downloads and 3 checks at once and a 20-minute limit. It's never held open for
parked clips. Its log lines start with "Find for CutGood:"; Gather's strip stays on the hunt. A Good Junk that hands
the lane an ordinary hunt gets it back, and the lane rests for half an hour.

## Gather

- The run timer counts from the hunt's `first_claimed_at` (or `claimed_at`), so it doesn't restart on each
  claim. When the hunt was taken more than once it says so: "taken 3 times".
- The hunt's notes have their own buffer from the moment it was taken, so a long hunt never loses its start.
- The "Sent N more options" note that comes every two minutes doesn't change the stage, so beats aren't
  all shown as "Searching now".
- "No progress for N min" shows once no beat has got its options for 15 minutes.

## How much at once

| Setting (UserDefaults, `org.cutgood.findgood`) | Default | Range | What |
|---|---|---|---|
| `checksAtOnce` | 5 | 1–8 | Clip checks (an AI request each) |
| `youTubeDownloadsAtOnce` | 3 | 1–4 | YouTube downloads per route |
| `youTubeSearchesAtOnce` | 2 | 1–4 | YouTube searches per route, in a lane of their own |
| `webSearchesAtOnce` | 3 | 1–4 | Finder requests (Settings) |

Example: `defaults write org.cutgood.findgood youTubeDownloadsAtOnce -int 2`. The app and the `findgood`
command line both read these settings (`FindGoodSettings.applyLimits`).

- A download's places (the site's turn and a fetch slot) are given back as soon as the file is off the site.
  After that comes local work: converting the file, finding scenes, making contact sheets and transcribing.
  That work has its own limit (4 at once) and never holds a place a download could use.
- Searches (`ytsearch…`, a channel's own search) have their own places at the gate, so they never queue
  behind long downloads. Both lanes share the site's pause between requests. A bot-wall rest from either
  lane rests the site on that route for both, with the same back-off as before.
