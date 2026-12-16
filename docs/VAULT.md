# FindGood as a media vault

Status: being built on branch `vault` (December 2026). This page is the contract every part is built against.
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
| Device | `deviceId` (`dev_…`) in FindGood's Application Support, one per Mac | `VaultDevice` |

`locations` and `rev` live in the catalogue (`.findgood/catalog/<id>.json`), **not** in sidecars beside media: a
verify pass must not rewrite files CutGood watches. Sidecars gain only `sha256`. Within `findgood.clip.v2` these are
added fields; readers ignore them.

A `ClipLocation` with no `path` sits at the record's `source.relativePath` under the location's root, which is true for
the RAID, the mirror (Copier already copies to the same relative path) and the Drive mirror.

As built (`Vault/Identity/`): reading never writes. A `library.json` from before the vault has no `id` until FindGood
next writes it (`label`, `Library.ensureIdentity()`, `rename(to:)`, `setOrg`), under a lock on `.findgood` so two
processes never make two ids. `LocationVerifier` sets a record's `sha256` from the master's copy only when that file is
the right size and has the clip's `fg1-` fingerprint; any other copy read before then keeps its own hash, unverified. A
link is never a copy. `findgood vault-init --library <folder> [--org …] [--name …] [--master <root>] [--master-uuid …]
[--yes]` brings a library in (a dry run without `--yes`); see `docs/RECORD_FORMAT.md` for the fields.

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

## Ingest and arrival receipts

The Ingest page groups a dropped folder by trip (month / route, as `TripSummary`) and by **capture bundle**
(`CaptureBundle`): an Insta360 recording's `.insv` lens files + `LRV_` preview, a DJI clip + `.LRF` + `.SRT`, an iPhone
`.MOV` + `.AAE`, any file + its `.xml` sidecar. A bundle arrives, is verified and is cleared as a whole.

Upload: `TransferJob`s in a queue, 64 MB chunks each with its own SHA-256, resumable after sleep or Wi-Fi drops,
pausable, with a speed limit. On the base: into `.incoming/<batchId>/` on the master, read back in full and checked,
`F_FULLFSYNC`, then filed into `RawFootage/<MONTH-YY>/<ROUTE>/<camera>/` (never over anything), and `ArrivalReceipt`
(`findgood.arrival.v1`) written beside it as `arrival.json` + `ARRIVAL.txt` and sent back. The app then shows
**Safe to clear** for that bundle. Transcripts for clips with a voice share ≥ 3% are queued on the base.

## Google Drive backup

`DriveBackup` plans what the master holds that the Drive mirror doesn't (by relative path + size, then SHA-256),
uploads with rclone (`copy`, never `sync`, never delete), `--drive-stop-on-upload-limit`, a daily budget under 750 GB,
a schedule (overnight) and Pause. Each upload is verified against the SHA-256 Drive reports (`rclone lsjson --hash`)
and recorded as a `ClipLocation` with role `original` at the Drive location. Leaves out FCP libraries and anything
outside the folders chosen (default: RawFootage). Tests use rclone's local backend or a fake; no real account.

## The home base service

`findgood serve` (and the app's home base mode, which runs the same `VaultServer`): HTTP on the Mac's LAN and
Tailscale addresses, default port 7788. Bearer tokens per device/app with scopes `read`, `preview`, `original`,
`intake`, `suggest`, `admin`. The open-source default listens only on 127.0.0.1.

| Endpoint | Purpose |
|---|---|
| `GET /v1/health` | Base name, version, libraries, locations online, queue sizes |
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
| `POST /v1/journal` | A mirror's journal entries |
| `POST /v1/uploads`, `PUT /v1/uploads/{id}/chunks/{n}`, `POST /v1/uploads/{id}/finish`, `GET /v1/uploads/{id}` | Resumable trip upload → `ArrivalReceipt` |
| `GET /v1/jobs/{id}` | Job state |
| `POST /mcp` | MCP over streamable HTTP; `findgood mcp` gives the same over stdio |

MCP tools (small results unless asked): `findgood_search`, `findgood_clip`, `findgood_sheet`, `findgood_transcript`,
`findgood_resolve`, `findgood_export`, `findgood_intake`, `findgood_record_use`, `findgood_suggest`, `findgood_job`,
`findgood_libraries`.

PilotGood and other apps keep only `{clipId, sha256, rendition, startSec, endSec}` references, never their own
catalogue; they search through the API and file clips in through `intake`, which returns the existing id for bytes
it already has.

## Accounts

Signed in to Good Junk (the existing Clerk sign-in), the org list comes from the account and a mirror can find its
base. Without an account everything works on one Mac; a device is paired to a base with a code shown in Settings ›
Home base.

## The app's pages (as built)

The vault pages run on the real kit; made-up data only with `--vault-fixture` and in snapshot tests.

- **Libraries** (`VaultLibrariesLive`): the B-roll, Overlay and Music folders chosen in FindGood plus any made on the
  page (kept in the setting `vault.libraryFolders`), read from `library.json`, `brief.json` and `locations.json`; counts
  from the records the app already has. Reading never writes. A library is written only by New Library, Rename, What to
  Look For, and **Set Up for the Vault** (a card button with a one-line OK, shown on a library from before the vault;
  it runs `VaultInit` with the B-roll's archive as the master). Public Domain shows when its tab is on. Organisations are
  typed (the last one is remembered) until Good Junk lists them.
- **Where it is / Get it**: the clip's `locations` + `RoutePlanner` (`RouteSpeeds.shared`). A clip with no locations
  shows nothing. Local opens the file; the base sends a section (an export job) or the original into
  `~/Movies/FindGood Fetched/`, checked by SHA-256, and records the speed; Drive is `rclone copyto` (copy only).
- **Ingest › Send home** (`VaultIngestLive`): `CaptureBundler` → `IngestPlanner` → `UploadQueue` (HTTP to the paired
  base, or `LocalUploadEndpoint` into `HomeBase.shared.receiver()` on the base) → `ClearanceBook`; each recording's state
  is `IngestBundleState.derive`. No base: the trip is listed and nothing is sent.
- **Settings › Home base** (`VaultBaseLive`): the switch saves `HomeBaseSettings` and starts or stops `HomeBase.shared`
  (at launch only when left on); devices are its tokens; Add a Device makes a pairing code. Another Mac pairs with the
  base's address and a code (`VaultLink`: address in the setting `vault.base`, token in the Keychain, service
  `org.cutgood.findgood.base`).
- **Settings › Backup** (`VaultBackupLive`): `HomeBase.shared.backup()` on the base; the paired base's `GET /v1/backup`,
  read only, elsewhere. FindGood never runs `rclone config`: Open Terminal copies the command.
