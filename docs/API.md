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
  and Drive copies onto records), its registry (`locations.json`: the master, the Drive mirror, the base's addresses),
  its id once (`library.json`) and its revision counter (`revision.json`). On the master it only files trips.

## Tokens and scopes

Every call except `GET /v1/health` (short answer) and `POST /v1/pair` needs `Authorization: Bearer <token>`.

| Scope | Allows |
|---|---|
| `read` | Search, facets, clips, sheets, transcripts, resolve, jobs, changes, libraries, backup status, `POST /mcp` |
| `preview` | `GET /v1/clips/{id}/preview` |
| `original` | `GET /v1/clips/{id}/original`, exports and their files |
| `intake` | `POST /v1/intake`, trip uploads, a mirror's journal |
| `suggest` | Suggestions and recording a use |
| `admin` | Everything |

Tokens live in `~/Library/Application Support/FindGood/vault-tokens.json`, which keeps only each token's SHA-256: the
token itself is shown once, when it's made. The file is yours alone (0600) from the moment it's written, and every
change holds a lock (`vault-tokens.json.lock`), so `findgood tokens` beside a running base never loses a change.

```
findgood tokens add --name "CutGood on the Air" --scopes read,preview,original
findgood tokens list
findgood tokens revoke <id or name>
findgood pair-code --scopes read,preview --name "iPad"     # 6 digits, 10 minutes, one use
```

A device without a token pairs with a code shown on the base: `POST /v1/pair {"code": "123456", "deviceName": "iPad"}`
→ `201 {token, tokenId, name, scopes, base}`. A code works once. Ten wrong codes in a row cancel every waiting code.

Errors are JSON, `{"error": "<code>", "message": "<plain words>"}`: `401 unauthorized` (no token, or one that doesn't
work), `403 forbidden` (the token lacks the scope, or a path leads outside its library), `404 not_found`,
`409 conflict` (the bytes aren't the ones asked for; a job isn't done), `413 too_large`, `416 range_not_satisfiable`,
`422 unprocessable` (a damaged chunk, something that isn't media), `501 not_available` ("This base can't do that yet.":
a part this base doesn't have), `503 unavailable` (a drive isn't attached).

Dates are ISO-8601. HTTP/1.1 with keep-alive. Bodies need a `Content-Length` (no chunked encoding).

## Endpoints

In the examples, `B=http://127.0.0.1:7788` and `T=<token>`.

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
character of a file's name can reach the headers raw). A contact sheet (`/sheet/{page}.jpg`) is sent only from the
library's own `.findgood/sheets` (a sheet linked elsewhere is a 403).

```
curl -s $B/v1/clips/fg1-…/original -H "Authorization: Bearer $T" -H "Range: bytes=0-1048575" -o first-mb.mov
```

### `POST /v1/resolve` (`read`)

`{clipId, sha256?, rendition: original|preview, startSec?, endSec?}` → a `RouteChoice`: `{clipId, routes: [{kind,
locationId, address, canSendSection, bytes, estimatedSeconds}], unavailable}`, fastest first by the speeds the base has
measured (`RoutePlanner` + `RouteSpeeds`): the copies on drives attached to the base (real paths), the base's API, and
the Google Drive mirror when the base backs up to it. With `sha256`, the record's hash decides (a record without one has
the copy here read in full first): when the id matches but the bytes don't, **409** and nothing is offered.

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
it saves a change to it, whoever made it (an API call, a mirror's journal, an arrival, a backup, the app). Each library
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
| `PUT /v1/uploads/{id}/chunks/{n}` | The chunk's bytes, with `X-Chunk-SHA256: <64 hex>`; a chunk whose bytes don't match is refused (422) before the receiver sees it. An empty file's one chunk is an empty body (`Content-Length: 0`) |
| `POST /v1/uploads/{id}/finish` | `UploadFinishRequest {sha256, batchFiles?}` → `UploadStatus` (filed, what's missing, or why not) with the `ArrivalReceipt` once the whole batch is filed and checked |
| `GET /v1/uploads/{id}` | → `UploadStatus {uploadId, batchId, state: receiving\|checking\|filed\|mismatch, chunkCount, chunksReceived, missingChunks, filedPath, sha256, problem, receipt}` |

An upload and its batch belong to the token that began them: to any other token (admin too) the `{id}` calls answer 404
as for an upload that isn't there, and beginning or starting over that upload, or adding a file to that batch, is
refused (400). Pieces are 1 MB to 256 MB (the app sends 64 MB), a file at most 4 TB and 131,072 pieces; anything else is
refused (400) before anything is made. Every folder under the master an upload needs (its place, its trip's receipt
folder, `.incoming/<batchId>`) must be a real folder inside the master: a link on the way is refused (400) before
anything is made or written.

Once a batch's receipt is written, clips the library already has get their verified master copy, and the other videos
wait on the to-index list for `findgood vault-index-arrivals`.

### `POST /v1/journal` (`intake`; a `JournalApplier` per library)

`{deviceId, entries: [JournalEntry], locationId?}` → `{appliedThrough, needsALook, rev, applied, refused}`. Entries go to
their library's applier (`libraryId`); one for a library the base doesn't have is refused. `locationId` is the mirror's
own location (a rename changes only its path there). The first batch a token sends naming one binds the token to it;
after that the token's renames, evictions and new copies count only there (a batch naming another location has those
entries refused; naming none means the token's own). `findgood tokens rebind` moves it. `rev` is the newest revision
after applying them.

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
(`claude mcp add findgood -e FINDGOOD_URL=http://studio:7788 -e FINDGOOD_TOKEN=fgt_… -- findgood mcp`); otherwise it
reads the libraries on this Mac (`--library <folder>`, or FindGood's own).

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

## The client

`VaultClient(base:token:)` has a typed call for every endpoint, `download(clip:rendition:to:range:resume:expectedSHA256:progress:)`
(Range downloads into a file that pick up where they stopped, with bytes per second reported as they go, for route
speeds), `downloadJobResult`, `intake(file:provenance:)` (streamed from disk), `sendChunk` (with its SHA-256) and
`VaultClient.pair(base:code:deviceName:)`. Errors come back as `VaultError` with the base's status, code and words.
