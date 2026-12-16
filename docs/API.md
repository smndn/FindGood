# The home base API (`findgood.vault.v1`)

The home base (`findgood serve`, or the app's home base mode) answers CutGood, PilotGood, PackGood, mirrors and agents
over HTTP and MCP. What it's for and how the parts fit: [VAULT.md](VAULT.md). The code: `Sources/FindGoodKit/Vault/Server/`
(`VaultServer`, `VaultService`, `VaultClient`, `VaultMCP`).

```
findgood serve [--library <folder>]... [--port 7788] [--listen local|lan|all] [--name "Studio"] [--state <folder>]
               [--master <RawFootage folder>] [--drive <remote:folder>] [--settings]
```

`findgood serve` and the app's home base mode both run `HomeBase` (Vault/HomeBase/), which wires every part in:
trip uploads into `--master`, mirrors' journals, the `--drive` backup. `--settings` takes Settings › Home base instead.

- Without `--library`, it serves the B-roll and Overlay libraries chosen in FindGood.
- `--listen local` (the default) answers only on 127.0.0.1. `lan` listens on every interface but lets in only this Mac,
  the local network (10/8, 172.16/12, 192.168/16, link-local 169.254/16 and fe80::/10, unique-local fc00::/7) and
  Tailscale (100.64/10, `fd7a:115c:a1e0::/48`), judged by the address's bytes; everything else is turned away. `all` lets
  anyone who can reach it try (every call still needs a token).
- Its own state (jobs and their files, upload scratch, the Drive backup's ledger in `backup/<location id>/`, the
  to-index list of arrived videos, `identity.json` with the base's location id, `settings.json`) lives in
  `~/Library/Application Support/FindGood/HomeBase/` (`--state` to move it). In a library it writes only what's below
  (a use, an intake into `Found/intake/` of the Overlay library, suggestion lines, a mirror's applied journal, arrivals
  and Drive copies onto records, a hash its own background check learned), its registry (`locations.json`: the master,
  the Drive mirror, the base's addresses), its id once (`library.json`) and its revision counter (`revision.json`). On
  the master it only files trips. A `revision.json` it can't read stops it from starting (`cant_start`, in plain
  words): a base counting from a guess would never tell mirrors what changed.

## Tokens and scopes

Every call except `GET /v1/health` (short answer), `POST /v1/pair` and `POST /v1/hello` needs a token, presented one of
two ways:

- **Signed** (`Authorization: FindGood-HMAC …`, [below](#signed-requests)): the token never leaves the device. Any
  token can sign; FindGood's own clients always do, and only to a base that has proved itself first (see
  [Trust](#trust-hello-signed-requests-pinning-signed-receipts)).
- **`Authorization: Bearer <token>`**: only for a token made for an outside app (`kind: app`: CutGood, PilotGood, an
  agent). A FindGood device's token (`kind: device`) is **never** taken as Bearer (401, and not noted as used), because
  anyone who saw it on the network could then sign receipts with it. Answers to Bearer requests aren't signed.

Each token has a kind. `findgood tokens add` makes `app` tokens (`--kind device` for one that must sign). A pairing
makes the kind its code was made for: Settings › Home base › Add a Device asks ("This is another Mac with FindGood" makes
a `device` code, "This is an app: CutGood, PilotGood, an agent" an `app` code), and so does `findgood pair-code --for
mac|app`. The base takes the kind from the code, never from the request; an `app` token never gets `mirror`. A token made
before kinds existed has none and counts as `device`: an outside tool that used such a token as Bearer needs a new `app`
token. Such a token is also marked `legacy` (`findgood tokens list` says so): it was made before signed requests, when a
Mac's pass crossed the network as it was, so it can do nothing but be replaced. Every signed call with it, whatever the
scope (health and reads included), is refused with `403 legacy_pass` ("Pair this Mac again: its pass is from before
FindGood stopped sending it."; signed, so the Mac shows these words) and isn't noted as a use, and the base signs no
receipt with it. Only `POST /v1/hello` (so the Mac can prove the base and show the words) and `POST /v1/pair` work,
until that Mac is paired again (over Tailscale, [Pairing](#pairing)).

**CutGood** (and PilotGood, agents) use an `app` token with Bearer until they adopt signing; send it only over Tailscale
or on the base itself (it crosses the network in plain HTTP). Signing is a few lines (below) and then the token never
travels.

| Scope | Allows |
|---|---|
| `read` | Search, facets, clips, sheets, transcripts, resolve, jobs, changes, libraries, backup status, `POST /mcp` |
| `preview` | `GET /v1/clips/{id}/preview` |
| `original` | `GET /v1/clips/{id}/original`, exports and their files |
| `intake` | `POST /v1/intake`, trip uploads |
| `suggest` | Suggestions and recording a use |
| `mirror` | A mirror's journal (`POST /v1/journal`): Simon's ratings, reviews and tags made on another of his Macs, and that Mac's own drive's copies. For FindGood on his own Macs only |
| `admin` | Everything |

Tokens live in `~/Library/Application Support/FindGood/vault-tokens.json`, which keeps only each token's SHA-256: the
token itself is shown once, when it's made. The file is yours alone (0600) from the moment it's written, and every
change holds a lock (`vault-tokens.json.lock`), so `findgood tokens` beside a running base never loses a change.

```
findgood tokens add --name "CutGood on the Air" --scopes read,preview,original [--kind app|device]   # app by default
findgood tokens list
findgood tokens revoke <id or name>
findgood tokens rebind <id or name> [--location loc_…] [--device dev_…|any]
findgood pair-code --for app --scopes read,preview --name "CutGood"   # 6 digits, 10 minutes, one use; --for mac|app; over Tailscale or on the base
```

A device without a token pairs with a code shown on the base ([Pairing](#pairing), below), only over Tailscale or on
the base itself: the code and the new token never cross the network. A code works once. Wrong codes never cancel a waiting code (a stranger on the LAN can't kill
the one Simon just made): each address gets five, then waits longer after each (5 s, 10 s, 20 s … up to five minutes,
`429`), right codes included, and past 30 wrong codes in a minute from everywhere every address waits out the minute.
Only the base itself cancels codes (Settings › Home base, or `findgood` with the tokens file). `scopes` is what the
device asks for: it gets those the code allows. Asking for nothing in particular gets everything the code allows
**except `mirror`**, which only a device that names it gets, and only with a code made for a Mac: Add a Device's code
for a Mac allows `mirror` and FindGood on a Mac asks for it; a code for an app never gives it. `kind` in the request is
what the device says it is: a request that says another kind than the code was made for is refused (`403 wrong_kind`,
in plain words) without using the code up, and without it the token is the code's kind. `baseId` is the base's own id:
keep it, and trust no other base with the token.

A token speaks for one Mac and one mirror drive: the first journal it sends binds it to that batch's `deviceId`, and the
first naming a drive binds it to that `locationId` (`findgood tokens list` shows both). `findgood tokens rebind` moves or
frees them (say, after a Mac was paired again).

Errors are JSON, `{"error": "<code>", "message": "<plain words>"}`: `401 unauthorized` (no token, one that doesn't
work, a signature that doesn't check, or a device's token sent as Bearer), `401 clock_skew` (a signed request's `ts` more
than 5 minutes off the base's clock), `401 replayed` (a signed request's nonce was already used), `403 forbidden` (the token lacks the scope, speaks for another Mac or drive, or a path leads outside its
library), `403 legacy_pass` (a pass from before signed requests: pair that Mac again), `403 pair_over_tailscale` (a
pairing that didn't come over Tailscale or from the base itself), `404 not_found`, `409 conflict` (the bytes aren't the ones asked for; a job isn't done), `409 not_checked_yet`
(resolve: the base hasn't read those bytes yet; ask again in a few minutes), `413 too_large`,
`416 range_not_satisfiable`, `422 unprocessable` (a damaged chunk, something that isn't media, a signed request's body
that isn't the one its `X-Content-SHA256` declared), `501 not_available`
("This base can't do that yet.": a part this base doesn't have), `503 unavailable` (a drive isn't attached), `507 insufficient_storage` (a drive on the base
hasn't room for it with 10 GB kept free; a body is refused before it is read, and an upload when it begins and at every
chunk; the message names the drive and how much more it needs). FindGood's
client adds `421 not_your_base` of its own: the Mac at that address didn't prove it's the paired base, or answered with
a redirect, and nothing (more) was sent to it.

### Signed requests

```
Authorization: FindGood-HMAC id=<token id>, ts=<unix seconds>, nonce=<32–128 lowercase hex>, sig=<64 hex>
X-Content-SHA256: <64 hex: SHA-256 of the body; of no bytes when there is none>
```

- K = SHA-256 of the token's text (32 bytes): the base keeps exactly that, the device works it out.
- `sig` = hex HMAC-SHA256(K, `METHOD` `\n` `path+query` `\n` `ts` `\n` `nonce` `\n` `body SHA-256 hex` `\n` `signed
  headers`), UTF-8, where `path+query` is the request target exactly as sent on the request line (percent-encoded,
  `?query` included).
- The signed headers are every header the base acts on, in one fixed form: a line `content-type:<value>`, a line
  `range:<value>` (each with an empty value when the header isn't sent), then a line `x-findgood-…:<value>` for every
  `X-FindGood-*` header sent, sorted by name; names lowercased, values with the spaces and tabs around them taken off,
  the lines joined with `\n`. So a request carrying an `X-FindGood-*` header it didn't sign, or with its `Range` or
  `Content-Type` changed on the way, never checks (401). Send a `Content-Type` with every body (FindGood's clients send
  `application/octet-stream` when there is no other), or the HTTP library may add one after you signed.
- `id` is the token's id (`tok_…`): pairing returns it, `findgood tokens add` prints it, and `POST /v1/hello` says it.
- A trip chunk (`PUT /v1/uploads/{id}/chunks/{n}`) signs its `X-Chunk-SHA256` (already checked against the bytes), so it
  needs no `X-Content-SHA256`.
- The base checks the signature as soon as the head arrives: a token it doesn't know, a `ts` more than 5 minutes off
  its clock (`clock_skew`), a wrong `sig`, or a nonce it has taken in the last 10 minutes (`replayed`) is a 401 before
  any body is read. Then the body must match the declared SHA-256 (422). A body sent without `X-Content-SHA256` is 400.
- Nonces are remembered on disk beside the tokens file (`vault-tokens.json.nonces`, yours alone), so a request captured
  on the way is refused after the base restarts too, and by another server sharing the tokens (the app's base and
  `findgood serve`). The file stays bounded: a nonce is forgotten 10 minutes after its `ts`, and past 50,000 the oldest
  are forgotten and a request signed at or before them is refused as `replayed` too (it can't be checked).

```
ts=$(date +%s); nonce=$(openssl rand -hex 32); body='{"text":"wing"}'
bh=$(printf %s "$body" | shasum -a 256 | cut -c1-64)
K=$(printf %s "$T" | shasum -a 256 | cut -c1-64)
sig=$(printf 'POST\n/v1/search\n%s\n%s\n%s\ncontent-type:application/json\nrange:' "$ts" "$nonce" "$bh" | openssl dgst -sha256 -mac HMAC -macopt hexkey:$K | awk '{print $NF}')
curl -s $B/v1/search -H "Authorization: FindGood-HMAC id=$ID, ts=$ts, nonce=$nonce, sig=$sig" -H "X-Content-SHA256: $bh" \
  -H "Content-Type: application/json" -d "$body"
```

No FindGood client follows an HTTP redirect from a base: the 3xx is an error in plain words, and nothing is sent where it
points.

Dates are ISO-8601. HTTP/1.1 with keep-alive. Bodies need a `Content-Length` (no chunked encoding).

## Endpoints

In the examples, `B=http://127.0.0.1:7788` and `T=<token>` (an `app` token, for Bearer; a device's token signs instead,
as above).

### `POST /v1/pair` (no token)

See [Pairing](#pairing).

### `POST /v1/hello` (no token)

`{nonce, keyId}` → `{baseId, tokenId, proof}`. `nonce`: 32 to 128 lowercase hex characters (FindGood sends 64, from 32
random bytes). `keyId`: hex SHA-256 of K (K = the 32 bytes of SHA-256(token)): it names which token's key to prove without
giving the token away. `proof` = hex HMAC-SHA256(K, `findgood-hello-v2` `\n` nonce `\n` baseId `\n` tokenId), so neither
id can be swapped on the way. `tokenId` is the id to sign requests with. The base keeps only K, so it can answer;
something else answering at the address can't. A key the base doesn't know is `401`. See
[Trust](#trust-hello-signed-requests-pinning-signed-receipts).

```
curl -s $B/v1/hello -d '{"nonce":"<64 hex>","keyId":"<64 hex>"}'
```

### `GET /v1/health` (no token; more with `read`)

Name, version, time; with a token: libraries, locations online, queues (`jobs`, backup files waiting), the token's
scopes, and which optional parts this base has (`features`: `uploads`, `journal`, `backup`, `previews`).

```
curl -s $B/v1/health -H "Authorization: Bearer $T"
```

### `GET /v1/libraries` (`read`)

`[{id, kind, name, org, clips, bytes, online, locations, formerNames}]`. `clips` and `bytes` count what's on the
drive (kept or found clips).

```
curl -s $B/v1/libraries -H "Authorization: Bearer $T"
```

### `POST /v1/search` (`read`)

```json
{"text": "qantas a380 dusk", "mode": "hybrid", "filters": {"airlines": ["Qantas"]}, "libraries": ["broll"],
 "limit": 20, "cursor": null, "minimumQuality": 3, "heroOnly": false, "from": "2026-05-01", "to": "2026-05-31"}
```

The same search as FindGood's Search window (every word must match somewhere; filters from the library's brief).
`mode`: `hybrid` (default: what's seen, then what was said), `visual`, `spoken` (transcripts), `facets` (no hits; each
filter's values with counts). `libraries` takes ids, names or kinds; all footage libraries when left out.

→ `{hits: [{clipId, libraryId, shotId, startSec, endSec, score, why, description, path, thumbUrl, sheetUrl, previewUrl}], total, nextCursor, facets}`.
`shotId` is the shot index's (`s7`, `s7w2`) when the clip has one, else the classifier's shot by number (`c3`).
`score` only orders hits within one answer. `cursor` is the last answer's `nextCursor` (a whole number, 0 or more):
anything else is a `400`; one past the end gives no hits.

```
curl -s $B/v1/search -H "Authorization: Bearer $T" -d '{"text":"wing sunrise","limit":5}'
```

### `GET /v1/facets?library=<id|name|kind>` (`read`)

`{libraryId, facets: [{id, title, values: [{value, count}]}]}`.

```
curl -s "$B/v1/facets?library=broll" -H "Authorization: Bearer $T"
```

### `GET /v1/clips/{id}` (`read`)

The clip, light: `{id, libraryId, rev, sha256, path, bytes, durationSec, width, height, fps, codec, recorded,
description, tags, tier, review, rating, camera, places, origin, usage, shots, sheetPages, hasTranscript, locations}`.
`?detail=1` adds the whole record. `rev` and `sha256` are the record's own; `locations` are the record's copies, each
with its location's name and whether the base can reach it now (a record from before the vault lists the file here).

```
curl -s $B/v1/clips/fg1-0123456789abcdef01234567 -H "Authorization: Bearer $T"
```

### `GET /v1/clips/{id}/sheet/{page}.jpg` (`read`)

The contact sheet, page 1 and on. Range supported.

### `GET /v1/clips/{id}/transcript` (`read`)

`{clipId, engine, locale, segments: [{start, end, text}]}`; 404 when there's none.

### `GET /v1/clips/{id}/original` (`original`) and `GET /v1/clips/{id}/preview?start=&end=` (`preview`)

The file, sent from disk a megabyte at a time, with `Range` (`206` and `Content-Range`; suffix ranges such as
`bytes=-1000`; `416` outside the file; several ranges at once get the whole file). Read from the library copy, else the
source; only a regular media file whose real path (every symlink followed) is inside its folder. A path that leads
outside is refused with 403. The preview is the original for now (a browse-copy maker plugs in as `PreviewMaking`).
`/original` names the file in `Content-Disposition`: `filename` in plain ASCII and `filename*=UTF-8''…` exactly (no
character of a file's name can reach the headers raw). Only the library's own places are ever read: its folder, and the
drives its `locations.json` lists that are attached to the base (the master). A record's paths are never trusted as
places: a source anywhere else is a 403, and a clip a mirror told the base about (`addClip`; its source root is
`mirror:<location id>`, no path) is served once its trip arrives. A contact sheet (`/sheet/{page}.jpg`) is sent only from the
library's own `.findgood/sheets` (a sheet linked elsewhere is a 403).

```
curl -s $B/v1/clips/fg1-…/original -H "Authorization: Bearer $T" -H "Range: bytes=0-1048575" -o first-mb.mov
```

### `POST /v1/resolve` (`read`)

`{clipId, sha256?, rendition: original|preview, startSec?, endSec?}` → a `RouteChoice`: `{clipId, routes: [{kind,
locationId, address, canSendSection, bytes, estimatedSeconds}], unavailable}`, fastest first by the speeds the base has
measured (`RoutePlanner` + `RouteSpeeds`): the copies on drives attached to the base (real paths), the base's API, and
the Google Drive mirror when the base backs up to it. With `sha256`, only a hash already known decides (the record's, or
what the base's own background check found for the file as it is now): when the id matches but the bytes don't,
**409 `conflict`** and nothing is offered. A clip whose bytes haven't been checked yet is **409 `not_checked_yet`**: the
base reads it in the background (one file at a time, on a queue of its own, at most 64 waiting; more is "ask again
later") and writes the hash itself. A reader's call never reads an original and never writes the catalogue.

```
curl -s $B/v1/resolve -H "Authorization: Bearer $T" -d '{"clipId":"fg1-…","sha256":"<64 hex>","startSec":10,"endSec":14}'
```

### `POST /v1/clips/{id}/export` (`original`)

`{start?, end?, handles?, codec: passthrough|h264|prores422hq}` → `202` with a job. `passthrough` keeps the original's
streams (fastest), `h264` is 1080p, `prores422hq` uses the ProRes 422 preset. Handles are added inside the clip.

```
curl -s $B/v1/clips/fg1-…/export -H "Authorization: Bearer $T" -d '{"start":12,"end":18,"handles":1,"codec":"passthrough"}'
```

### `GET /v1/jobs/{id}` (`read`) and `GET /v1/jobs/{id}/result` (`original`)

`{id, kind, clipId, state: queued|running|done|failed, created, finished, request, problem, result: {fileName, bytes,
sha256, contentType, durationSec, url}}`. The result downloads with Range. A job running when the base stopped reads as
failed.

### `POST /v1/clips/{id}/usage` (`suggest`)

`{project, at?, videoId?, segmentId?, segmentTitle?, how?}` → `{clipId, uses, rev}`. Appends to the record's `usage`.

### `POST /v1/clips/{id}/suggest` (`suggest`)

`{addTags?, removeTags?, review?: keep|reject, rating?: 1–5, note?, by?}` → `202 {id, clipId, queued}`. One line in the
library's `.findgood/suggestions.jsonl` (`findgood.suggestion.v1`, with the token's name) for FindGood's review list.
**It never changes the clip's review, rating or tags.**

### `GET /v1/changes?since=<rev>&library=<id|name|kind>&detail=1&after=<…>&limit=1000` (`read`)

`{since, rev, changes: [{rev, at, libraryId, clipId, what: added|changed, record?}], more, after?}`. A change is a
record whose revision (`ClipRecord.rev`) is after `since`: the base gives a record the library's next revision whenever
it saves a change to it, whoever made it (an API call, a mirror's journal, an arrival, a backup, the app). It never
skips one: the newest revision whose record is written is read (under the catalogue's lock) before the records, and
nothing past it is sent; a record saved meanwhile comes with the next ask. Each library
counts its own revisions, so follow one with `library`. `since=0` lists every record (one from before the base counted
has revision 0, `what: added`). `detail=1` puts each whole record in (`record`, catalogue fields too; at most 500 a
page). Ask again with `since` set to the answer's `rev`; when `more`, add `after` from the answer as well.

### `POST /v1/intake` (`intake`)

Files found footage into the Overlay library under `Found/intake/`, never over anything (a taken name gets " 2"): copied
to a hidden `.partial` there, flushed to the disk, read back and checked by SHA-256, and only then given its name (an
atomic rename that never replaces a file). `Found` and `Found/intake` must be real folders, not links (403). It makes a
minimal record (source, library copy, origin, `sha256`, a verified copy here) that FindGood's own pipeline reads
later. The same bytes (same `fg1` id and SHA-256) give back the clip already there with `existed: true`, and nothing is
written. Videos and pictures only. Two ways to send it:

- The file as the body, its provenance in `X-FindGood-Provenance` (JSON, or base64 of the JSON):
  ```
  curl -s $B/v1/intake -H "Authorization: Bearer $T" -H "Content-Type: application/octet-stream" \
       -H "X-FindGood-Provenance: $(printf '{"fileName":"Qantas - Farewell 747.mp4","url":"https://…","publisher":"Qantas"}' | base64)" \
       --data-binary @farewell.mp4
  ```
- `multipart/form-data` with a `provenance` part (JSON) and a `file` part:
  ```
  curl -s $B/v1/intake -H "Authorization: Bearer $T" -F 'provenance={"fileName":"farewell.mp4","publisher":"Qantas"};type=application/json' -F file=@farewell.mp4
  ```

Provenance: `{fileName, url?, publisher?, channel?, title?, published?, credit?, notes?, project?, library?}` →
`201 {clipId, sha256, bytes, libraryId, path, existed}`. Fetching an address for you isn't there yet (501).

### Trip uploads (`intake`; `IngestReceiver` behind `HomeBase` with a master)

The ingest part's shapes (Vault/Ingest/UploadEndpoint.swift; `HTTPUploadEndpoint` is the app's side):

| Call | Body → answer |
|---|---|
| `POST /v1/uploads` | `UploadCreateRequest {uploadId, batchId, tripFolder, batchFiles, fromDevice, sentPath, destinationPath, bytes, chunkSize, sha256?, restart}` → `201 UploadStatus`; the same upload again answers where it got to |
| `PUT /v1/uploads/{id}/chunks/{n}` | The chunk's bytes, with `X-Chunk-SHA256: <64 hex>` (what a signed chunk's signature covers); a chunk whose bytes don't match is refused (422) before the receiver sees it. An empty file's one chunk is an empty body (`Content-Length: 0`) |
| `POST /v1/uploads/{id}/finish` | `UploadFinishRequest {sha256, batchFiles?}` → `UploadStatus` (filed, what's missing, or why not) with the `ArrivalReceipt` once the whole batch is filed and checked, **signed** (`signature`, below) |
| `GET /v1/uploads/{id}` | → `UploadStatus {uploadId, batchId, state: receiving\|checking\|filed\|mismatch, chunkCount, chunksReceived, missingChunks, filedPath, sha256, problem, receipt}` |

An upload and its batch belong to the token that began them: to any other token (admin too) the `{id}` calls answer 404
as for an upload that isn't there, and beginning or starting over that upload, or adding a file to that batch, is
refused (400). Pieces are 1 MB to 256 MB (the app sends 64 MB), a file at most 4 TB and 131,072 pieces; anything else is
refused (400) before anything is made. Every folder under the master an upload needs (its place, its trip's receipt
folder, `.incoming/<batchId>`) must be a real folder inside the master: a link on the way is refused (400) before
anything is made or written.

Once a batch's receipt is written, clips the library already has get their verified master copy, and the other videos
wait on the to-index list for `findgood vault-index-arrivals`.

Every receipt the base sends carries `signature`: hex HMAC-SHA256 over its canonical JSON, with the uploading token's
key (SHA-256 of the token). The canonical JSON is `{batchId, files, fromDevice, libraryId, locationId, schema,
verifiedAt}` with sorted keys and no spaces, `files` in order of `sentPath` (then `filedPath`), each file
`{bytes, filedPath, sentPath, sha256}`, `verifiedAt` in whole seconds since 1970, and no `signature`
(`ArrivalReceipt.canonicalData`). The app keeps a receipt (and says Safe to clear) only when its signature checks.

### `POST /v1/journal` (`mirror`; a `JournalApplier` per library)

`{deviceId, journalId, entries: [JournalEntry], locationId?, continuesDevice?}` → `{appliedThrough, needsALook, rev,
applied, refused}`. Entries go to their library's applier (`libraryId`); one for a library the base doesn't have is
refused. A token without `mirror` is refused whole (403), so an app that files footage in can't decide ratings,
reviews or tags.

- `journalId` (`jnl_…`, required: 400 without one) is the mirror journal's own id (`MirrorJournal.identity`): a seq is
  a duplicate only of the same journal's from the same device, so a second or re-made mirror drive on one Mac, or a
  Migration Assistant copy (each its own journal id), is never swallowed. `continuesDevice`: a journal kept before
  journals had ids, which carries on from the device's old seqs once.
- `deviceId`: the first journal a token sends binds the token to it; a batch naming another Mac, or a Mac another token
  holds, is refused whole (403, saying whose it is).
- `locationId` is the mirror's own location, a location id (`loc_` and 26 letters and digits), never a path. The first
  batch a token sends naming one binds the token to it; after that the token's renames, evictions and new copies count
  only there (a batch naming another location has those entries refused; naming none means the token's own).
  `findgood tokens rebind` moves it.

`rev` is the newest revision after applying them.

### `GET /v1/backup` (`read`; `DriveBackup` behind `HomeBase` with a Drive remote)

`[BackupStatus]`.

### `POST /mcp` (`read`, and each tool's own scope)

MCP over streamable HTTP, answered as plain JSON (one JSON-RPC message or a batch per request). The token's scopes
decide which tools work. Over HTTP, `findgood_intake` never reads a file by path on the base: send files to
`POST /v1/intake`.

## MCP

```
claude mcp add findgood -- findgood mcp
```

`findgood mcp` speaks MCP over stdio. With `FINDGOOD_URL` and `FINDGOOD_TOKEN` set it talks to a base
(`claude mcp add findgood -e FINDGOOD_URL=http://studio:7788 -e FINDGOOD_TOKEN=fgt_… -- findgood mcp`), proving it first
(`FINDGOOD_BASE_ID` pins it) and signing every request (the token never leaves the Mac; its id comes from the hello, or
`FINDGOOD_TOKEN_ID`); otherwise it reads the libraries on this Mac (`--library <folder>`, or FindGood's own).

| Tool | Does | Scope |
|---|---|---|
| `findgood_search` | Shots by words, filters, mode; short lines `clipId shotId start–end · description (why)` | `read` |
| `findgood_clip` | One clip: file, length, description, shots, review, uses | `read` |
| `findgood_sheet` | The contact sheet as a picture (at most 1568 px on its long edge) | `read` |
| `findgood_transcript` | What was said, with times, optionally in a stretch | `read` |
| `findgood_resolve` | Where the bytes can be got from; refuses a different file | `read` |
| `findgood_export` | A stretch as a file (passthrough, h264, prores422hq) → job | `original` |
| `findgood_job` | An export's state and, when done, its file and SHA-256 | `read` |
| `findgood_intake` | File a found video or picture (by path, on the agent's Mac) | `intake` |
| `findgood_record_use` | Note that a clip was used | `suggest` |
| `findgood_suggest` | Suggest tags, keep/reject, a rating: Simon decides | `suggest` |
| `findgood_libraries` | The libraries | `read` |

Answers are short (ids, times, one line each); `detail: true` on `findgood_search` and `findgood_clip` gives the full JSON.

## Trust: hello, signed requests, pinning, signed receipts

The base answers on a LAN address or a Tailscale one, over plain HTTP. On another network (hotel Wi-Fi), something else
can hold the base's name or address, and anything in the path sees every request. So FindGood's clients (`VaultClient`,
the trip uploads' `HTTPUploadEndpoint`, `findgood mcp` with `FINDGOOD_URL`, the app through `VaultLink`):

1. **Never send the token.** After pairing, every request is [signed](#signed-requests) with K = SHA-256(token). A relay
   or impostor that sees a request learns neither the token nor K, so it can't sign a request or a receipt of its own;
   it can't change a request (the signature covers method, path, query, body and the headers the base acts on) or send
   it again (time and nonce).
2. **Take only the base's own answers.** The base signs every answer to a signed request ([below](#signed-answers)), and
   the clients take no answer it didn't sign for that very request: the change feed, export jobs and their files,
   resolve, upload status and receipts, downloads and every other call. An answer made up or changed on the way is
   refused with `not_your_base` in FindGood's own words, never the answer's, and nothing of it is kept (a download's
   bytes from it are thrown away).
3. **Never follow a redirect.** Every vault session's task refuses redirects, and a 3xx, or an answer from another
   address than asked, is `not_your_base` in plain words with nothing more sent. (Round 3's F1: an impostor redirected
   the hello to the real base, was taken as proved, and then got the bearer token.)
4. **Pin the base.** At pairing the base says its `baseId`; the app keeps it with the address (`PairedBase.baseId`), and
   a Mac already paired refuses to pair with a base that has another id (Forget first, to set up a new base). A pairing
   from before ids is pinned to the id of the first good hello.
5. **Prove it before anything goes out.** To a base not proved in the last two minutes on this network path (an
   `NWPathMonitor` change forgets every proof), or since a call that couldn't get through, was redirected or was refused,
   the client sends `POST /v1/hello` with a fresh nonce, and checks the `proof` with K and the `baseId` against the pinned
   one. On a mismatch it stops with `not_your_base`, in plain words, having sent nothing else. Trip uploads wait and try
   again (the trip stays queued). A refusal nothing proves (a 401 to the hello, or to a call) says "Couldn't confirm this
   is your home base. Check you're on your home network or Tailscale." and never tells Simon to pair again (pairing
   through an impostor would pin it).
6. **Count only signed receipts.** `ClearanceBook.add(_:key:)` keeps a receipt only when its `signature` checks with the
   uploading token's K (`UploadEndpoint.receiptKey`), and what it keeps on disk it seals with this Mac's own key (in the
   Keychain), reading back at launch only what that seal checks. Neither a device echoing the app's own hashes back nor a
   file dropped into the receipts folder can make Safe to clear appear.
7. **Warn about the address.** Pairing with an address that is neither on a private network (10/8, 172.16/12,
   192.168/16, fc00::/7, a `.local` or one-word name), link-local (169.254/16, fe80::/10), this Mac, nor Tailscale
   (100.64/10, `fd7a:115c:a1e0::/48`, `*.ts.net`) shows a warning under the connection (`VaultTrust.addressWarning`).

What it doesn't do: encrypt. Footage and answers cross the network in plain HTTP, so anything in the path can read
them. FindGood's own clients notice a change (requests and answers are both signed, so a changed one is refused), but a
relay can still read everything, and can keep a request from arriving. Away from home, use the base's Tailscale address
(encrypted by Tailscale). An `app` token sent as Bearer crosses as it is and its answers aren't signed, so keep those to
Tailscale or the base itself.

### Signed answers

```
X-FindGood-Answer: ts=<unix seconds>, sig=<64 hex>
```

- `sig` = hex HMAC-SHA256(K, `findgood-answer-v1` `\n` the request's nonce `\n` `ts` `\n` status `\n` SHA-256 of the
  answer's body `\n` `content-range:<value>`), K the key of the token that signed the request, the `Content-Range` value
  empty when there is none.
- Every answer to a request whose signature checked carries one, refusals included (no scope, `clock_skew`,
  `replayed`, a body that isn't the one signed, a drive that's full), so their words can be shown. An answer to an
  unsigned request (Bearer, no token) or to a signature that doesn't check carries none.
- A file's body is the bytes this answer sends: a Range answer (206) is signed over that part's own bytes and its
  `Content-Range`. A whole export is signed with the SHA-256 its job worked out, a whole original with the one the base
  already knows; anything else is read once to sign it (and kept while the file stays the same), so a large file the
  base has no hash for yet can take a while to start.

## Pairing

**Only over Tailscale, or on the base itself.** The code is six digits, so whoever sees a pairing's `codeProof` can try
all million codes offline in about two seconds and open the token (review round 4, C1), and something in the path *while
Simon pairs* could answer as the base. Tailscale's WireGuard link is encrypted and authenticated end to end, so nothing
in the path sees the proof, and loopback never leaves the Mac. That's why the code can stay short. Both ends check:

- **The base** (`VaultPairingChannel`) takes `POST /v1/pair` only when the connection came from 127.0.0.0/8 or ::1 to a
  loopback address, or from Tailscale's ranges (100.64.0.0/10, `fd7a:115c:a1e0::/48`) to one of the base's own Tailscale
  addresses (read from its Tailscale interface, `utun…`, never from a header: a LAN peer whose `X-Forwarded-For` says
  100.x is still a LAN peer, and a 100.x peer arriving on the LAN interface is refused). An IPv4 address carried in IPv6
  (`::ffff:a.b.c.d`) is judged as itself. Anything else is `403 pair_over_tailscale` ("Pair over Tailscale: open FindGood
  on this Mac with Tailscale on and use the Studio's Tailscale address."), answered before the body is read: it never
  uses the code up and never counts as a wrong code. Nothing else on the base hands out a pass over the network.
- **The device** (`VaultPairingRoute`, inside `VaultClient.pair`) sends a pairing only to a `*.ts.net` name or a
  Tailscale literal, or to `localhost` / 127.0.0.0/8 / ::1. Anything else is refused before a byte is sent. A `*.ts.net`
  name is looked up first and the pairing goes to the Tailscale address it gives (so a hostile DNS answer pointing it at
  the LAN is refused, not followed), and the route is checked: a UDP socket connected toward that address (nothing is
  sent) must pick one of this Mac's own Tailscale addresses as its source, so with Tailscale off on the Mac nothing goes.

After pairing, the Mac keeps the Tailscale address it paired at (its `….ts.net` name when that's what was typed), which
works at home and away. Traffic after pairing may use a home network address too (a Mac paired earlier at one keeps it):
every request and answer is signed ([Trust](#trust-hello-signed-requests-pinning-signed-receipts)), so the short code is
the only part that needs Tailscale's encryption.

Settings › Home base › Add a device shows the base's Tailscale address beside the code (`HomeBase.pairingHost`: its
MagicDNS name, else its Tailscale address), or, with Tailscale off on the base, "Turn on Tailscale on this Mac to pair
another device." and no code. `findgood pair-code` prints the address too. An app on the base itself pairs at
`127.0.0.1`.

The exchange itself: the code and the new token never cross the network (`VaultPairing`). With C = SHA-256 of the six
digits (the base keeps exactly that for a waiting code):

1. The device sends `POST /v1/pair {nonce, codeProof, deviceName?, scopes?, kind?}`: `nonce` 64 hex from 32 random
   bytes, `kind` what the device is (`device` or `app`; left out, the code decides), and `codeProof` = hex
   HMAC-SHA256(C, `findgood-pair-v2 request` `\n` nonce `\n` kind (`device` when left out) `\n` scopes `\n` deviceName),
   where scopes is the sorted list joined by commas, or `*` when not given.
2. The base finds the waiting code whose C makes that proof (a wrong one is `403`, and slows that address down: `429`,
   never cancelling a code), makes the token, and answers `201 {tokenId, name, scopes, kind, base, baseId, nonce, sealedToken,
   proof}`. With the transcript T = `findgood-pair-v2` `\n` device nonce `\n` base nonce `\n` baseId `\n` tokenId `\n`
   kind `\n` scopes `\n` name `\n` base, and two keys from HKDF-SHA256(C, salt: device nonce + base nonce as text,
   info `findgood-pair-v2 seal` / `findgood-pair-v2 proof`, 32 bytes): `sealedToken` is base64 of AES-GCM's combined
   nonce, ciphertext and tag sealing the token under the seal key with T as authenticated data, and `proof` is hex
   HMAC-SHA256(proof key, T).
3. The device checks the proof and opens the seal. An answer that doesn't (something at the address that doesn't know
   the code, handing out its own token and base id) is refused: "Couldn't confirm this is your home base. Check you're
   on your home network or Tailscale."

A request carrying `code` itself (an older FindGood) is refused (400) without using the code.

A refused pairing can't be signed (the device and the base share nothing yet), so FindGood's client shows its own words
for it, chosen by the status and `error` code (a wrong code, a code for the other kind, too many tries, not over
Tailscale), never the answer's `message`.

A Mac already paired never switches to a base with another id by pairing (Forget first). The long-term fix for the short
code is a PAKE (CPace or SPAKE2+) or a ≥100-bit code; until then, Tailscale is what keeps the proof out of sight.

## The client

`VaultClient(base:token:tokenId:pinnedBaseId:)` has a typed call for every endpoint (each proving the base first, then
signed, above), `download(clip:rendition:to:range:resume:expectedSHA256:progress:)` (Range downloads into a file that
pick up where they stopped, with bytes per second reported as they go, for route speeds), `downloadJobResult`,
`intake(file:provenance:)` (streamed from disk, hashed first for its signature), `sendChunk` (with its SHA-256) and
`VaultClient.pair(base:code:deviceName:scopes:kind:)` (→ the token, `tokenId` and `baseId` to pin; only to a Tailscale
address or this Mac, else `pair_over_tailscale` with nothing sent). Errors come back as
`VaultError` with the base's status, code and words.
