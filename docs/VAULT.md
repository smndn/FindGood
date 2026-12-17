# FindGood as a media vault

Status: being built on branch `vault` (December 2026). This page is the contract every part is built against. The
parts are connected (kit and CLI): see "As built" under each section and [How the parts connect](#how-the-parts-connect).
The Swift shapes are in `Sources/FindGoodKit/Vault/VaultTypes.swift`. Change them here and there together.

## The idea in one paragraph

A **library** is a body of footage with a permanent ID, an organisation and its own "what to look for" (its brief).
Its files can sit in several **locations**: the master copy (the RAID), mirrors (the travel SSD, holding the full
catalogue and a cached subset of the files at the same relative paths), and backups (a plain Google Drive mirror of
the master's folder layout). Every clip record says which locations hold it, verified by a full-file SHA-256. One
FindGood app runs everywhere; on the Mac Studio it runs in **home base** mode, which adds a background service that
takes trip uploads, indexes, backs up to Drive, and answers CutGood, PilotGood, PackGood and agents over HTTP and MCP.
Every other copy of the app is a mirror that syncs with the base when it can reach it.

Decided with Simon (2026-12-16):

- One app, with a **home base** switch on the Studio. No separate server product, no master/sub-libraries: a mirror
  holds *the same library* (same ID) with fewer files.
- Libraries belong to an organisation (a Good Junk org when signed in). "B-Roll" becomes "Flight Formula B-roll".
  Each library has its own brief: aviation names aircraft and airline; tech names brand and product; a bird library
  names species and park. Place, time, camera, GPS, sun and speech are always worked out for free.
- Where a clip is read from: the **fastest route**, measured, not a fixed order. Typically the local drive, then the
  base over the LAN, then (away) Google Drive or the base over Tailscale, whichever has been faster lately. The base
  can send just a section of a long clip; Drive sends whole files.
- Google Drive is a **plain, unencrypted mirror** of the master's folder layout (RawFootage), usable as a backup on
  its own. Final Cut libraries (FCPX-Files) are left off. Uploads respect Google's 750 GB/day cap and run slowly.
- Trip ingest: cards go to a trip SSD, Simon drags it into FindGood, FindGood uploads to the base (pausable,
  resumable, overnight over hotel Wi-Fi). The base files it into the RAID and sends back an **arrival receipt** with
  every file's SHA-256. Only then does the app say **Safe to clear**. Nothing goes to the travel SSD automatically.
- 360 footage (`.insv` + `.lrv`) must be searchable: grouped into capture bundles, sheets made from the `.lrv`.
  Reframing is later (PilotGood).
- Overlay and Music are libraries like any other. Public Domain stays on the warehouse and attaches as a remote library.

## Safety rules (every part)

1. Nothing is ever deleted from a master location. Files on the RAID are only ever added (ingest), never moved,
   renamed or overwritten. A name already taken gets " 2".
2. A copy only counts once its full SHA-256 matches. Name and size find candidates; they never prove anything.
3. A file whose only verified copy is in one location can never be evicted from it. Eviction goes to the Trash.
4. Readers (CutGood, PilotGood…) never write into a library. Agents may *suggest* (tags, keep/reject); Simon decides.
5. One writer per file: the base writes the master catalogue; a mirror writes its own sidecars and its own journal.
6. Development and tests use temporary folders only. Never the real drives, never real Google Drive, never Good Junk.

## Identity

| What | Where | Shape |
|---|---|---|
| Library | `.findgood/library.json` gains `id` (`lib_` + 26 lowercase base32 chars, made once, never changed), `org` (`{id?, name}`), `formerNames` (so CutGood's `<kind>:<old name>` still resolves), `brief` stays in `brief.json` | `LibraryInfo` + `OrgRef` |
| Location | `.findgood/locations.json` (`findgood.locations.v1`) | `VaultLocation` |
| Clip | `id` (`fg1-…`, unchanged), plus `sha256` (full file, hex), `rev` (the base's revision counter for this record), `locations` (`[ClipLocation]`) | `ClipRecord` additions |
| Device | `deviceId` (`dev_…`) in FindGood's Application Support (`device.json`), one per Mac, made once by `VaultDevice.current()` under a lock so two processes agree | `VaultDevice` |

`locations` and `rev` live in the catalogue (`.findgood/catalog/<id>.json`), **not** in sidecars beside media: a
verify pass must not rewrite files CutGood watches. Sidecars gain only `sha256`. Within `findgood.clip.v2` these are
added fields; readers ignore them.

A `ClipLocation` with no `path` sits at the record's `source.relativePath` under the location's root, which is true for
the RAID, the mirror (Copier already copies to the same relative path) and the Drive mirror.

As built (`Vault/Identity/`): reading never writes. A `library.json` from before the vault has no `id` until FindGood
next writes it (`label`, `Library.ensureIdentity()`, `rename(to:)`, `setOrg`), under a lock on `.findgood` so two
processes never make two ids (`label` takes the same lock). `LocationVerifier` sets a record's `sha256` from the master's
copy only when that file is the right size and has the clip's `fg1-` fingerprint; any other copy read before then keeps
its own hash, unverified. A link is never a copy, and neither is a file reached through a linked folder that leads out of
its location (`VaultPath.file` refuses such a path; the verifier checks the real place of the file it opened and reads
that very file) nor one file reached two ways (the same device and inode: a hard link, a folder linked into the RAID, a
root that is the master's): that copy is `sameFile` and doesn't count, and the master's copy always does. `findgood vault-init --library <folder> [--org …] [--name …] [--master <root>] [--master-uuid …]
[--yes]` brings a library in (a dry run without `--yes`); see `docs/RECORD_FORMAT.md` for the fields.

Revisions (`Vault/Identity/Revisions.swift`): the base counts in `.findgood/revision.json`, which names the folder
it claimed (its real path and drive UUID). `Library.save`/`write` on that folder gives a record whose catalogue entry
changed the library's next revision, under a `flock` on the catalog folder (the counter is written first, so a number
can be skipped but never given twice). Anywhere else (a mirror, a copied folder) a save writes `rev` as the record
has it: mirrors never count. `VaultServer.start` claims every library it serves (`ensureIdentity` + `claimRevisions`).
A record from before the base counted has no `rev` and counts as 0. `Library.update(id)` reads, changes and writes a
record as one step under that lock, so a use recorded by the base and one by the CLI at the same moment are both kept.

A `revision.json` that is there but can't be read (cut off by a power cut) is never written over and never skipped:
`claimRevisions` and every counting save throw in plain words, and the base won't start (`VaultError` `cant_start`)
until it is moved aside (the base then counts on from the catalogue's highest revision). The counter is written to a
scratch file, flushed (`F_FULLFSYNC`), renamed, and its folder flushed. `Library.committedRevision()` is the counter read
under the catalog lock held shared: every revision up to it has its record written, which is what the change feed
reads before the records (it never sends or promises a revision past it, so none is ever skipped).

**Every writer that reads a record and writes it back** does it under that lock: `Library.update(id) { … }`, or, for one
that works on its copy for a while (a classification, a transcript, a shot index, a journal entry),
`Library.save(record, changedFrom: asRead)`: the record is read again under the lock and only what this writer changed
is laid over it (`RecordMerge`: fields one by one, `locations` copy by copy, `usage` and the classification's `tags` as
lists, the classification's other fields one by one; exactly the writer's record when nobody else changed it). So a use
recorded through the API, an arrival's verified master copy and hash, or a mirror's rating saved during a long
`findgood index` run is never written over. The journal applier, arrivals, the Drive backup's catalogue, `vault-init`,
the pipeline, shot indexing and describing, copying, Music and Overlay take-in, hunts, the Good Junk worker, the CLI's
`accept` and `retier`, and the app's review saves all write this way.

## Routes

`RouteChoice` lists every way to get a clip's bytes on this Mac right now, each with an estimate from recent measured
speed (`RouteSpeeds`, kept in Application Support): `local` (a file on an attached location, hash-checked when it was
copied), `base` (the home base's API, LAN or Tailscale address; can send a section), `drive` (Google Drive mirror,
whole file). Fastest first; the UI shows the others as options.

As built (`Vault/Routes/`): `RoutePlanner` is pure. A `local` route reads only the section asked for too
(`canSendSection` true). A copy hashed to another clip is never a route; a copy not yet verified is (FindGood can't
read anything until a verify pass otherwise). `base` needs the clip's master copy in the record. Routes never measured
are ordered by assumed speeds (local 400, base 40, Drive 8 MB/s), which keeps them local, then base, then Drive; their
`estimatedSeconds` stays nil. `RouteSpeeds` is a rolling average (each transfer moves it 30%; under 1 MB doesn't count)
in `~/Library/Application Support/FindGood/route-speeds.json`.

The base's `POST /v1/resolve` goes through `RoutePlanner` with the base's `RouteSpeeds`: the copies on drives
attached to the base, the base itself (asked over HTTP: its `.base` location in `locations.json`, else a stand-in with
`HomeBase`'s `identity.json` id), and Drive when the base backs up. Local addresses are real paths. With `sha256`, only a
hash already known decides: the record's own, or what the base's background check (`VaultVerifier`) found for the file
as it is now (same size and date). A clip not checked yet is answered 409 `not_checked_yet` and queued for that check,
which the base runs itself: one file at a time on a queue of its own (never Swift's shared threads), a pause between
files, at most 64 waiting. The check reads the copy here (`LocationVerifier`) and notes the result on the record through
the catalogue lock (from the clip's own source file it becomes the record's hash). A reader's call never reads an
original and never writes. A mismatch is 409 `conflict` and nothing is offered. `/original` (and previews, exports)
reads only the library's own places: its folder and the drives its `locations.json` lists that are attached here; a
record's paths never count as places, and a source root anywhere else is refused (403).

## Mirror sync (journal)

A mirror never edits the master catalogue. It appends `JournalEntry` lines to `.findgood/journal/<deviceId>.jsonl`:
`setReview`, `setRating`, `addTags`/`removeTags`, `renameLocal`, `evictLocal`, `requestDelete`, `addClip`. On sync the
base applies them in order and answers with its changes since the mirror's last `rev` (`GET /v1/changes`).

| Change | Rule |
|---|---|
| Tags | Merged; a removal only removes what it saw |
| Review, rating | Latest wins (hybrid logical clock). Both sides changed since last sync, or keep vs reject: goes to **Needs a look** |
| Rename | Renames the mirror's file only. The clip ID keeps it linked |
| Evict | Allowed only when another location holds a verified copy with the same `sha256` |
| Delete the clip | A request Simon confirms on the base. Never automatic |
| New clip on the road | Marked **Only copy** until an arrival receipt comes back |

What a mirror caches is a saved rule (`MirrorRule`): libraries, a search filter (e.g. no talking-to-camera, quality ≥ 3,
time-lapses in), trips, and a size budget.

As built (`Vault/Mirror/`): `VaultClipRecord` is a `ClipRecord` (its `rev`, `sha256`, `locations` are the record's)
plus `onlyCopy` (worked out: no verified original matching the hash at a master or backup location, from
`locations.json` and the applier's master ids) and `extraTags` (tags for a clip not classified yet, kept in
`.findgood/mirror/tags-waiting.json` and merged into its tags once it is). `FileMirrorRecordStore` writes the catalogue
through `Library`: `put` keeps the `rev` given (a mirror taking the base's records, catalogue only), `commit` is the
base's save (next revision, sidecar updated). An older `.findgood/mirror/records-meta.json` is moved into the records the
first time the store opens and renamed `.old`. `JournalApplier` saves only through `commit`, takes master ids from
`locations.json`, and conforms to `JournalApplying`; `VaultJournals` routes a batch's entries to each library's
applier (a library the base doesn't have: refused). A rename uses the batch's `locationId`. `RemoteTransport(client:)`
sends `POST /v1/journal` and pages `GET /v1/changes?library=…&detail=1`, and brings the library's `locations` from
`GET /v1/libraries`; `MirrorSync` keeps the mirror's `locations.json` as the base has it (its own entries kept). Sidecars
a mirror writes use the sidecar encoder (no `rev`, no `locations`). A 360 recording (`facts.capture360`) is copied with
every member beside it (all to `.partial`, all read back, then all moved), and evicted whole (every member to the Trash).

Safety (review round 1): a journal speaks only for its own drive, the location the base maps the device to, else the
batch's `locationId`, never a master, backup or base location and never one mapped to another device. `renameLocal`,
`evictLocal` and `addClip` touch only that location; `addClip` never sets an existing record's hash or ends **Only copy**
(only `markArrived` or a base verify does). Clip ids and paths from a journal or a record are checked (`MirrorPaths`:
inside the mirror, no hidden part, no link on the way) before anything is read, written or trashed. Evicting reads the
file on the mirror in full and needs a verified original of that same hash at a place that isn't a mirror. Review and
rating conflict only with someone else's change since the entry's `baseRev`, never the same mirror's earlier entries;
a tag removal keeps tags added after `baseRev` by anyone else (reported back as refused, to remove again after a sync).
The applier saves Needs a look and delete requests before the seqs it applied; the journal (`<deviceId>.lock`) and the
mirror's state (`state.json.lock`) are written under an `flock`, so the app and the CLI never lose each other's lines.
Each copy has its own `.partial`, written and read back past the file cache, moved with `RENAME_EXCL`.

Review round 2. A journal's location is only ever a location id (`loc_` and 26 letters and digits): a path is refused,
and the base never turns one into a folder (it finds folders only through its own `locations.json`). A clip a mirror met
on the road (`addClip`, new to the base) gets the source root `mirror:<location id>`, which is no path, so the base
serves nothing for it until its trip arrives (`markArrived` then gives it the filed file). Journals need the `mirror`
scope (an app's `intake` token is refused whole), and a token speaks for one Mac: the first batch binds it to its
`deviceId` (`VaultTokens.claimDevice`, kept as the token's `deviceId`), and a batch naming another Mac, or a Mac another
token holds, is refused (an admin moves it with `VaultTokens.rebindDevice` / `findgood tokens rebind --device`).

Each mirror journal has its own id (`jnl_…`, `MirrorJournal.identity`), made when the journal is first written and kept
in its cursor with where it was made (the folder's real path and its drive's UUID). A journal found in another folder or
on another drive (a re-made or second mirror drive, a Migration Assistant copy, a cloned SSD) gets a new one. Batches
carry it, the base refuses a batch without one, and the applier counts seqs per device and journal
(`applier-state.json` v2, `journals` by `<deviceId>/<journalId>`), so a second journal from one Mac starting again at 1
is never taken for the first. A v1 state's per-device seqs are kept and handed once to the journal that carried them
(`continuesDevice`, set on a journal that had no id). Every change to the applier's state holds a `flock`
(`applier-state.json.lock`), so the app's base and `findgood serve` applying at once lose nothing.

A paired device keeps to its own drive (follow-up round): the base (`HomeBase` gives `VaultJournals` its tokens) binds
each token to the mirror location the first journal batch from it names (`VaultTokens.claimLocation`, kept as the
token's `locationId` in `vault-tokens.json`): one location per token, and never one another token already holds or a
master, backup or base location. From then on that token's batches rename, evict and add only on its own location,
whatever location or device id they name (a batch naming none speaks for the token's own); a batch naming another one
has those entries refused, in words that say whose drive it is. Tags, review, rating and delete requests aren't tied to
a drive. An admin moves a token to another drive, or frees it to take the next one it syncs with, with
`VaultTokens.rebind` (`findgood tokens rebind <id or name> [--location loc_…]`); `findgood tokens list` shows each
token's drive. Without tokens (`VaultJournals(appliers:)`, `DirectTransport`) the batch's `locationId` is taken as before.

## Ingest and arrival receipts

The Ingest page groups a dropped folder by trip (month / route, as `TripSummary`) and by **capture bundle**
(`CaptureBundle`): an Insta360 recording's `.insv` lens files + `LRV_` preview, a DJI clip + `.LRF` + `.SRT`, an iPhone
`.MOV` + `.AAE`, any file + its `.xml` sidecar. A bundle arrives, is verified and is cleared as a whole.

Upload: `TransferJob`s in a queue, 64 MB chunks each with its own SHA-256, resumable after sleep or Wi-Fi drops,
pausable, with a speed limit. On the base: into `.incoming/<batchId>/` on the master, read back in full and checked,
`F_FULLFSYNC`, then filed into `RawFootage/<MONTH-YY>/<ROUTE>/<camera>/` (never over anything), and `ArrivalReceipt`
(`findgood.arrival.v1`) written beside it as `arrival.json` + `ARRIVAL.txt` and sent back. The app then shows
**Safe to clear** for that bundle. Transcripts for clips with a voice share ≥ 3% are queued on the base.

As built (`Vault/Ingest/`): the base's `/v1/uploads…` speak ingest's own shapes (`UploadCreateRequest`,
`UploadFinishRequest`, `UploadStatus`; errors carry plain words in `message`). `IngestReceiver` is the server's
`UploadReceiving`: each chunk, spooled to disk by the server and checked against `X-Chunk-SHA256`, is copied into the
upload's copy (and hashed again) before the call returns. An upload and its batch belong to the token that began them
(others are told it isn't there); folders under the master are walked from its real path and a link on the way is
refused before anything is made; a move the base was cut off in the middle of counts only once the file at its place
reads back with the checked SHA-256. **Safe to clear** (`ClearanceBook`) is asked per batch and dropped folder, and needs
each trip file still at the size and date it had when it was hashed, and it keeps only receipts the base signed (HMAC-SHA256
over the receipt's canonical JSON, written by hand so it never depends on `JSONEncoder`: keys in byte order, files by sent
path, whole numbers and seconds, strings escaped only where JSON must be; with the uploading token's key, `ArrivalReceipt.signed`; the base signs every receipt
it sends, a `LocalUploadEndpoint` with a key of its own). What it keeps on disk it seals with its own key (the app's is in
the Keychain, `VaultLink.clearanceBook`), and at launch it reads back only receipts whose seal checks: a receipt file put
in `Application Support/FindGood/ingest/receipts` by anything else never counts. A bare receipt from before the seal
never counts: it was signed with a pass from before signed requests, which crossed the network as it was (its trip is
sent again; files already on the base are checked there, not sent twice). When the Keychain can't give the book's key
right now (locked, access refused), the Ingest page says so and nothing shows as Safe to clear: the book reads and
writes nothing until the key reads again (it asks again every few seconds while it's used), keeps the receipts the base
signed meanwhile in memory, and never makes a new key in its place (only a key that isn't there at all is made).
The page asks it through `TripCheck`: every recording
found on the dropped folder *now* (`TripScan`: a walk and a `stat` per file, nothing read whole), each file judged in the
newest batch of that folder that has it; a file in no batch is new (sent by dropping the folder again, as a new batch); a
file not at the size and date it was hashed at is flagged, never safe; and the trip is clear (`allSafe`: "the cards can be
cleared", Reveal in Finder) only when every recording found is Safe to clear and the folder holds nothing else that isn't
sent (a package, a hidden file that isn't the Mac's own). It is asked again when the page appears, when the app becomes
active, every 20 seconds while the page is open, and right before Reveal in Finder.

A capture bundle is filed under **one number**: the sender names its files (`UploadCreateRequest.bundleId` and `bundle`),
and the base picks, once and before the first is filed, the smallest number under which every one is free, so a taken
name gives every file " 2" (never just some), and the receipt lists exactly where each went. `CaptureBundler` groups
numbered 360 files (`VID_…_00_004 2.insv` with `LRV_…_11_004 2.lrv`). A batch begun with another token (this Mac paired
again, or its pass taken back) answers `not_yours` (409); the queue marks it stranded in plain words and **Send Again**
(`UploadQueue.sendAgain`) sends it as a new batch: each file that already arrived carries `alreadyFiledAt`, and the base
reads that copy back in full and counts it if it matches, so nothing is sent or filed twice. A refused pass (401) makes the
trip wait for pairing again rather than failing its files. When a batch's receipt is written, `ArrivalFiling` (the
receiver's `onFiled`): a clip the library already has (by the filed file's `fg1-` fingerprint) gets its verified master
`ClipLocation` and, the first time, its `sha256` from the receipt (through `JournalApplier.markArrived`, so a clip a
mirror added on the road stops being the only copy and takes the filed file as its source); a 360 bundle's other files
give their hashes to `capture360.bundle.members`; every other filed video goes on the to-index list
(`HomeBase/to-index.json`, `ArrivalIndexList`). `findgood vault-index-arrivals --library <lib>` (`ArrivalIndexing`)
runs the free pass (no AI) over just those files (`Pipeline.run(source:within:)` walks only their folders) and gives
each new clip the verified master copy and hash its receipt proved. Transcripts: not queued yet (see below).

## Google Drive backup

`DriveBackup` plans what the master holds that the Drive mirror doesn't (by relative path + size, then SHA-256),
uploads with rclone (`copy`, never `sync`, never delete), `--drive-stop-on-upload-limit`, a daily budget under 750 GB,
a schedule (overnight) and Pause. Each upload is verified against the SHA-256 Drive reports (`rclone lsjson --hash`)
and recorded as a `ClipLocation` with role `original` at the Drive location. Leaves out FCP libraries and anything
outside the folders chosen (default: RawFootage). Tests use rclone's local backend or a fake; no real account.

As built (`Vault/Backup/`): the ledger, plan and status live in the base's state folder,
`Application Support/FindGood/HomeBase/backup/<Drive location id>/` (`BackupLedgerStore.locate`), never on the master. A
ledger an older build left in `<master>/.findgood/backup/` is copied over once and left as it was. `BackupCatalogue`
registers the Drive location in `locations.json` (`googleDrive`, role `backup`, the rclone remote as its root) and, after
every run, gives each clip whose file is verified on Drive a `ClipLocation` there (catalogue only; sidecars untouched).
A clip is found by its master copy, else its source file; the first time, with its fingerprint checked, the master's hash
from the ledger becomes the record's. A 360 recording counts only when every member is verified. `DriveBackup` is the
server's `BackupReporting` (`GET /v1/backup`).

The schedule and the folders backed up live in the base's settings (`HomeBaseSettings.backupSchedule`, default
overnight, and `backupFolders`, default `["RawFootage"]`), which `HomeBase.start` hands to `DriveBackup`. Settings ›
Backup saves the schedule there (a running base restarts so the backup takes it); the folders have no control on the
page yet and are changed in `HomeBase/settings.json`. A folder is relative to the master; one
named like the master itself (the master *is* the RawFootage folder, with no RawFootage inside it) means the whole
master (`HomeBase.backupFolders`).

## The home base service

`findgood serve` (and the app's home base mode, which runs the same `VaultServer`): HTTP on the Mac's LAN and
Tailscale addresses, default port 7788. Tokens per device/app with scopes `read`, `preview`, `original`,
`intake`, `suggest`, `mirror` (a FindGood Mac's journal; only a code made for a Mac gives it, and only to a Mac that
asks for it), `admin`, and a kind: `device` (FindGood on a Mac: signs every request, never accepted as Bearer) or `app`
(CutGood, PilotGood, an agent; may also be sent as Bearer until it signs). A pairing code says which when it's made
(Settings › Home base › Add a Device asks: "This is another Mac with FindGood" or "This is an app: CutGood, PilotGood, an
agent"; `findgood pair-code --for mac|app`), and the base gives the token that kind, whatever the device says.
`findgood tokens add` makes `app` tokens. A token from before kinds counts as `device` and is marked `legacy`: it was
made before signed requests, when a Mac's pass crossed the network as it was, so it can do nothing but be replaced:
every call with it but the hello is refused ("Pair this Mac again: its pass is from before FindGood stopped sending
it.") and the base signs no receipt with it, until that Mac is paired again. The open-source default listens only on
127.0.0.1.

**Pairing goes only over Tailscale, or on the base itself** (docs/API.md, "Pairing"). The code is six digits, short
enough to try every one offline in about two seconds against a pairing's proof that was seen on the way (review round 4,
C1). Tailscale's WireGuard link is encrypted and authenticated, so nothing in the path sees the proof; that's why the
code can stay short. The base takes `POST /v1/pair` only from loopback to loopback, or from a Tailscale address to one of
its own Tailscale addresses (the connection's own addresses, never a header: `VaultPairingChannel`); the Mac sends one
only to a `….ts.net` name or Tailscale address it reaches through Tailscale, or to itself (`VaultPairingRoute`). After
pairing, requests may go over the home network too: they and their answers are signed.

State: the base's identity (`identity.json`) and its settings stay in the fixed folder,
`Application Support/FindGood/HomeBase/`, beside the tokens. Settings › Home base › Base state folder moves only the
working state (export jobs, upload spools, the backup's ledger, pause flag and run lock, the to-index list); choosing,
changing or clearing it never makes the base a new base. The command line (`findgood backup …`, `serve`,
`vault-index-arrivals`) works in the folder the app chose unless `--state` says otherwise
(`HomeBaseSettings.workingStateFolder`), so `findgood backup pause` pauses the app's backup and the two share one run
lock. Housekeeping (hourly, and at start) deletes only what FindGood made: `jobs/job_…` folders whose `job.json` names
that job and says done or failed, a day after they finished, and the server's own `incoming-bodies/body-<uuid>` /
`intake-<uuid>` spools after seven days (all of them at start). Symlinks are never followed; anything else in the
folder is left alone.

**Free space** (`DiskSpace`, `Vault/HomeBase/DiskSpace.swift`): the base never fills a drive. It keeps 10 GB free on
each drive it writes to, or 2% of a smaller drive (`HomeBaseSettings.keepFreeBytes` changes the 10 GB; no control on the
page). Free space is `volumeAvailableCapacityForImportantUsage`, else `statfs`. Before a streamed body is spooled into
`incoming-bodies/` the server asks the spool folder's drive about its declared length (`HTTPServer.Options.space`), and
an intake asks the Overlay library's drive (the route's `beforeBody`), so a body with no room is answered **507** without
being read. `IngestReceiver` asks the master's drive when an upload begins (the whole file: it is staged in `.incoming/`
on the same drive and renamed into place, so it takes its size once) and again at every piece (what is still to come),
and `VaultService.intake` asks before it copies. The words name the drive: "The home base is out of space on LocalRAID:
it needs 64 MB more and keeps 10 GB free." The sender takes a 507 as `UploadError.noSpace`: that trip is held
(`Batch.full`, its files paused with the words, activity `baseFull`; the Ingest bar says "<base>'s drive is full" with
the base's words) and nothing of it is sent or retried until Resume, which asks again. A drive that can't be asked is
never refused (writing to it says so). Settings › Home base shows the free space on the state folder's drive and the
master's.

Trust (docs/API.md, "Trust"): the base keeps K = SHA-256 of each token, and FindGood's own clients never send the token
after pairing:

- **Signed requests.** Every call carries `Authorization: FindGood-HMAC id=<token id>, ts=, nonce=, sig=` (HMAC-SHA256
  with K over method, path and query, time, nonce, the body's SHA-256, which goes in `X-Content-SHA256` (a chunk's is
  its `X-Chunk-SHA256`), and the headers the base acts on: `Content-Type`, `Range` and every `X-FindGood-*`). The base refuses a time more than five minutes off its clock and a
  nonce seen in ten minutes (kept on disk beside the tokens, so a restart or the other server sharing them refuses it
  too), so a relay can't learn K, change a request or send it again.
- **No redirects.** No vault call follows one; a 3xx is an error in plain words (an impostor's redirect of the hello to
  the real base is how round 3 got the token, F1).
- **Hello.** Before anything goes to a base not proved lately on this network, `POST /v1/hello {nonce, keyId}` →
  `{baseId, tokenId, proof}`, the proof HMAC-SHA256 under K over the nonce, base id and token id; a wrong proof or another
  base id stops the call in plain words with nothing sent. A proof holds two minutes at most, only on the network path it
  was made on (`VaultNetworkWatch`), and not after a call that couldn't get through, was redirected or refused.
- **Pairing** sends a proof of the code, never the code, and gets the new token sealed (AES-GCM, a key from the code and
  both sides' nonces) with a proof over the exchange; neither the code nor the token crosses the network. The six-digit
  code is the weak point (a seen exchange can be broken by trying a million codes), so pairing goes only over Tailscale
  or on the base itself, and both ends check (above). A Mac already paired refuses a base with another id (Forget first
  to set up a new base). A refusal nothing proves says "Couldn't confirm this is your home base. Check you're on your
  home network or Tailscale." and never "pair again".
- **Signed answers.** The base signs every answer to a signed request (`X-FindGood-Answer`: HMAC under K over the
  request's nonce, the status, the body's SHA-256 and `Content-Range`), and FindGood's clients take no answer it didn't
  sign for that request: a forged change feed, export job, upload status or download is refused in FindGood's own words
  (never the answer's), and a download's bytes from it aren't kept.
- Receipts are signed with K, and kept sealed on the Mac (above). Pairing with an address off the local network,
  link-local and the tailnet shows a warning under the connection.

| Endpoint | Purpose |
|---|---|
| `GET /v1/health` | Base name, version, libraries, locations online, queue sizes |
| `POST /v1/pair` | `{nonce, codeProof, deviceName, scopes, kind}` → `{tokenId, …, baseId, nonce, sealedToken, proof}`: a code traded for a token, neither in the clear; only over Tailscale or loopback |
| `POST /v1/hello` | `{nonce, keyId}` → `{baseId, tokenId, proof}`: the base proves it holds the token's key before anything is sent |
| `GET /v1/libraries` | Libraries with id, kind, name, org, counts, sizes, locations |
| `POST /v1/search` | `{text, mode: hybrid\|visual\|spoken\|facets, filters, libraries, limit, cursor}` → shot-level hits `{clipId, shotId, startSec, endSec, score, why, thumbUrl, sheetUrl, previewUrl}` |
| `GET /v1/facets?library=` | Filter values and counts from that library's brief |
| `GET /v1/clips/{id}` | The record (light), `rev`, locations with online state |
| `GET /v1/clips/{id}/sheet/{page}.jpg` | Contact sheet |
| `GET /v1/clips/{id}/transcript` | Timed words |
| `GET /v1/clips/{id}/preview?start=&end=` | Browse copy, Range supported |
| `GET /v1/clips/{id}/original` | The original, Range supported (scope `original`) |
| `POST /v1/resolve` | `{clipId, sha256?, rendition, startSec?, endSec?}` → routes; refuses when the id matches but the bytes don't |
| `POST /v1/clips/{id}/export` | `{start, end, handles, codec: passthrough\|prores422hq\|h264}` → job; result has its SHA-256 |
| `POST /v1/intake` | Upload or URL + provenance → clip id (deduped by `fg1` + `sha256`); Overlay only |
| `POST /v1/clips/{id}/usage` | Append a use |
| `POST /v1/clips/{id}/suggest` | Tags / review / rating suggestions into FindGood's review list |
| `GET /v1/changes?since=` | Change feed (mirrors, app caches) |
| `POST /v1/journal` | A mirror's journal entries (scope `mirror`; `journalId` required) |
| `POST /v1/uploads`, `PUT /v1/uploads/{id}/chunks/{n}`, `POST /v1/uploads/{id}/finish`, `GET /v1/uploads/{id}` | Resumable trip upload → `ArrivalReceipt` |
| `GET /v1/jobs/{id}` | Job state |
| `GET /v1/jobs/{id}/result` | The export, Range supported, as often as asked; kept a day after it was made, then 410 "expired" (never removed for being read) |
| `POST /mcp` | MCP over streamable HTTP; `findgood mcp` gives the same over stdio |

MCP tools (small results unless asked): `findgood_search`, `findgood_clip`, `findgood_sheet`, `findgood_transcript`,
`findgood_resolve`, `findgood_export`, `findgood_intake`, `findgood_record_use`, `findgood_suggest`, `findgood_job`,
`findgood_libraries`.

PilotGood and other apps keep only `{clipId, sha256, rendition, startSec, endSec}` references, never their own
catalogue; they search through the API and file clips in through `intake`, which returns the existing id for bytes
it already has.

As built (`Vault/HomeBase/HomeBase.swift`): `HomeBase` is the one switch. `HomeBaseSettings` (`isOn`, `port`, `listen`,
`libraryFolders`, `masterRoot`, `driveRemote`, `backupSchedule`, `backupFolders`) live in `Application Support/FindGood/HomeBase/settings.json`.
`HomeBase.start` gives each library its id, registers the master (add-only) in the footage library's `locations.json`
when it has none (a different master is refused), and starts `VaultServer` with `IngestReceiver` (+ `ArrivalFiling`),
`VaultJournals` (a `JournalApplier` per library, and the base's tokens so each device keeps to its own Mac id and drive), `DriveBackup` (+ `BackupCatalogue`) and no preview maker. Its status
lists the addresses: 127.0.0.1 for `local`; else the Mac's LAN addresses, its own Tailscale address (on its Tailscale
interface) and its MagicDNS name (`tailscale status --json`, when installed). `HomeBase.pairingHost` picks the one Add a
device shows with the code: the MagicDNS name, else the Tailscale address, nil when Tailscale isn't running. Those addresses go into each library's `locations.json` as the base's
`.base` location, so mirrors learn them with the next sync. `findgood serve` runs the same `HomeBase`
(`--master`, `--drive`, `--settings`).

## How the parts connect

```
trip SSD ─ UploadQueue ─HTTP─▶ VaultServer /v1/uploads ─▶ IngestReceiver ─▶ RAID (filed, receipt)
                                                            └─ ArrivalFiling ─▶ records (master copy, sha256) / to-index list
mirror ─ MirrorJournal ─ RemoteTransport ─HTTP─▶ /v1/journal ─▶ VaultJournals ─▶ JournalApplier ─▶ FileMirrorRecordStore.commit
   ◀── MirrorSync ◀── /v1/changes?library&detail (records by rev) ◀── Library (revision.json on the base)
DriveBackup (rclone copy + lsjson) ─▶ ledger in HomeBase/backup/<loc>/ ─▶ BackupCatalogue ─▶ records (Drive copy)
/v1/resolve ─▶ RoutePlanner(locations.json, record.locations, RouteSpeeds)
```

Not wired yet: queuing transcripts for arrivals (the free pass can transcribe; no separate queue), previews
(`PreviewMaking` is nil: originals are served), Good Junk accounts and base discovery, the app's screens (the app
integrator codes against `HomeBase`), and syncing a mirror's own location into the base's registry (the base learns
of a mirror's copies only through `addClip`).

## Accounts

Signed in to Good Junk (the existing Clerk sign-in), the org list comes from the account and a mirror can find its
base. Without an account everything works on one Mac; a device is paired to a base with a code shown in Settings ›
Home base, over Tailscale.

## The app's pages (as built)

The vault pages run on the real kit; made-up data only with `--vault-fixture` and in snapshot tests.

- **Libraries** (`VaultLibrariesLive`): the B-roll, Overlay and Music folders chosen in FindGood plus any made on the
  page (kept in the setting `vault.libraryFolders`), read from `library.json`, `brief.json` and `locations.json`; counts
  from the records the app already has. Reading never writes. A library is written only by New Library, Rename, What to
  Look For, and **Set Up for the Vault** (a card button with a one-line OK, shown on a library from before the vault;
  it runs `VaultInit` with the B-roll's archive as the master). Public Domain shows when its tab is on. Organisations are
  typed (the last one is remembered) until Good Junk lists them.
- **Where everything lives** (top of Libraries, `VaultStorageMap` + `VaultStorageMapPanel`): this Mac's part
  (`VaultMacRole`: **home base** when Settings › Home base is on, **travel Mac** when paired with one, else **on its
  own**), then three places side by side: the **travel mirror** (a copy of the catalogue, the clips chosen to carry, and
  changes not yet synced), the **home base** (the master archive, add-only; each library's catalogue, `.findgood`; the
  base's state folder) and the **Drive backup** (footage only, upload only). Each lists its drives by name with whether
  they're here, away as they should be ("at the Studio", "with your travel Mac") or off. A dashed line says **Good Junk
  holds none of the library**: no footage, no catalogue, no ratings or tags; it signs in and relays CutGood's web hunts.
  Below, the setup steps for this role (choose this Mac's part, where trips are filed, Set Up for the Vault, pair a
  travel Mac, plug in the travel drive, changes waiting to sync, the Drive backup), each with the button that does it
  (a Settings tab or the library's Set Up sheet). Each card's **Where it lives** shows the library's four parts the same
  way (`VaultLibraryPart`): footage (master, add-only), catalogue (`.findgood`, the master on the base, a copy on a
  mirror), travel mirror (with **N to sync** from its journal's unacknowledged entries and **N only here** for clips
  whose only checked copy is on the mirror) and Drive backup. All of it is worked out from what the page already reads
  (`VaultThisMac` from `HomeBaseSettings`, the pairing and the base's tokens); nothing is written. Settings › Home base
  opens with the same three parts and what this one puts on this Mac (`VaultRoleSection`); Settings › Backup says what
  Drive holds and doesn't. `--vault-fixture-role base|travel|standalone` picks the Mac `--vault-fixture` pretends to be.
- **Where it is / Get it**: the clip's `locations` + `RoutePlanner` (`RouteSpeeds.shared`). A clip with no locations
  shows nothing. Local opens the file; the base sends a section (an export job) or the original into
  `~/Movies/FindGood Fetched/`, checked by SHA-256, and records the speed; Drive is `rclone copyto` (copy only).
- **Ingest › Send home** (`VaultIngestLive`): `CaptureBundler` → `IngestPlanner` → `UploadQueue` (HTTP to the paired
  base, or `LocalUploadEndpoint` into `HomeBase.shared.receiver()` on the base) → `ClearanceBook`; each recording's state
  is `IngestBundleState.derive` over the kit's `TripCheck` (each recording on the folder now, by `ClearanceBook.status`
  in its own batch: same batch, exact paths, every member's SHA-256 in the receipt, size and date on the card unchanged
  since hashing); the screen only adds waiting, sending, paused, checking, not sent and problem from the jobs. A card file
  changed or gone is never Safe to clear; the trip line "Every recording FindGood found on this folder is safe to clear" (it speaks for the folder, never the cards) and Reveal in Finder show only when
  `TripCheck.allSafe`, otherwise the bar says why (`attention`). Dropping the folder again (or Send New) sends what's new on
  it; Send Again resends a recording changed since it was sent (whole, beside the old copy) or a trip begun before pairing
  again. A new pairing (the pass's fingerprint in `Destination.key`) remakes the queue.
  No base: the trip is listed and nothing is sent. A trip left sending when FindGood quit carries on at the next launch
  (`VaultIngestLive.resumeAtLaunch`) without Ingest being opened, when this Mac is the base (once it takes trips in) or
  is paired with one; the device id it is sent under is `VaultDevice.current()`.
- **Settings › Home base** (`VaultBaseLive`): the switch saves `HomeBaseSettings` and starts or stops `HomeBase.shared`
  (at launch only when left on); devices are its tokens; Add a Device asks whether it's another Mac with FindGood or an
  app and makes a pairing code for that, shown with the base's Tailscale address (one at a time: a new code, or Cancel,
  stops the one shown from working, `VaultTokens.cancelPairCode`). With Tailscale off on the base it says "Turn on
  Tailscale on this Mac to pair another device." and makes no code. Another Mac pairs with the base's Tailscale address
  and a code (the field asks for it, placeholder `simons-mac-studio.tail2b4c.ts.net`, and keeps Connect off for anything
  else; `VaultLink`: address in the setting `vault.base`, token in the Keychain, service `org.cutgood.findgood.base`).
- **Settings › Backup** (`VaultBackupLive`): `HomeBase.shared.backup()` on the base; the paired base's `GET /v1/backup`,
  read only, elsewhere. FindGood never runs `rclone config`: Open Terminal copies the command.
- **Pairing** (`VaultLink`): FindGood asks for the `mirror` scope by name (`VaultLink.wantedScopes`) and says it is a
  `device`, so a code made for an app is refused in plain words; the base's id and the token's id come back and are kept with the address (`PairedBase.baseId`, `tokenId`), and
  every client the app makes for the base (`VaultClient`, the trip uploads' `HTTPUploadEndpoint`, both from `VaultLink`)
  proves it before sending anything and signs every request. Pairing again with a base that has another id is refused
  (Forget first). A pairing from before base ids is pinned to the id the first good hello proves (`VaultLink.check`).
