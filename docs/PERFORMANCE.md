# Performance

How FindGood keeps its work proportional to what changed, and how to measure it. Written 2026-12-01 after FindGood
0.24.0 (2588) was found burning about one core for days on the Mac Studio.

## Idle work

FindGood left alone should do nothing. What used to happen: FindGood's own sidecar save woke its `Yours/`/`Memes/`
watch (macOS 27's atomic write makes a `…findgood.json.sb-XXXX` scratch file, which the filter let through), and a
file that could never be finished was taken in again on every look. Each look also read the whole library. That
meant a look every ~9 s, and each look cost seconds.

What stops it now:

- **The watch** (`OwnMediaWatch`, `TakeIn.swift`) counts only changes a take-in would act on:
  - media files (or CutGood's music notes) appearing, changing, moving or going;
  - folders of them moved in or out;
  - the watched folders themselves made, moved or deleted.

  It ignores this process's own events. FindGood asks for a look itself after it saves a file into the folders:
  Paste a Link and the link lane do (`LookTrigger.saved`). It never counts:
  - sidecars or their scratch files;
  - sheets, cleaned copies, `._` files, hidden files, or anything in a hidden folder (a download still under way);
  - Finder tags or other label-only changes;
  - a folder's own date moving.

  Dropped or coalesced events, a volume mounted or unmounted, and the library folder itself moving all count, so the
  take-in looks again and reconciles.
- **Looks** (`TakeIn`, `MusicTakeIn`) run one at a time. Asks that arrive meanwhile fold into a single extra look. A
  look starts by walking `Yours/` and `Memes/` (paths, sizes and times of the media and their sidecars). If that
  matches what the last look saw, it stops (about 2 ms). Otherwise it reads records through each file's sidecar and
  catalog entry, and only re-reads those whose stamps moved. It never loads the whole library. Fingerprints are kept
  by path, size and time.
- **Nothing is redone forever:**
  - A file waiting for a describer has its free work done once, then waits. When Settings changes or a CLI signs in,
    the app hands the take-in a describer (`TakeIn.describe(with:library:)`).
  - A picture that held no words isn't read again this session.
  - Failures aren't retried until the describer changes or the app relaunches.
  - Two own copies of the same bytes: the record stays with the one it has; the copy is left alone.
  - A file dated ahead of the clock is settled once its size holds still.
  - Files still arriving are looked at again with backoff: 4 s, then up to a minute.
- **Nothing unchanged is written.** `Library.save` compares bytes before writing. An unchanged save therefore wakes no
  watch and leaves the catalog folder's date alone (CutGood's Quick Find uses that date as its stamp). A take-in that
  changes nothing sends no event, and the app publishes only real changes.
- **Diagnostics.** `TakeIn.stats` / `MusicTakeIn.stats` (`LookStats`) count each look's trigger and what it cost. Each
  look is also logged and signposted (subsystem `org.cutgood.findgood`, category `take-in`):

  ```sh
  log stream --level debug --predicate 'subsystem == "org.cutgood.findgood"'
  ```

## Reading a library

`LibraryStore` (`Library.loadRecords`, `Library.record`) keeps one reading of each library per process. The app, the
take-in, hunts and the Good Junk worker all share it.

- **Catalog.** Each read lists `.findgood/catalog` with `readdir` + `fstatat` and opens no file. Only new or changed
  files are read, a few at a time on the performance cores, each thread with its own decoder. Another program's
  in-place edit is seen on the next read.
- **CutGood's finds** (`Found/next-*`, `Found/Recordings`):
  - Each folder is listed once (`NextLibrarySidecars.scan`, shared with CutGood's pruning). It's listed again only
    when its date or `Found/`'s moves (and every 30 s anyway).
  - Usage notes are grouped by file.
  - Each find is merged exactly as `NextLibrarySidecars.record` merges its JSON, but without a JSON round trip per
    record.
- **`record(id)`** reads that clip's own catalog entry. For one of CutGood's finds it also reads that find's notes,
  using the receipts already scanned. It never scans the whole library.
- **A file that can't be read** keeps what was read of it before. It's never written to the index as current, and
  isn't read again until it changes.

### The record index

`RecordIndex` stores one row per catalog entry, with the file's time and size. A row is split into:
- the record without its transcript and shot index (`light`);
- the transcript and the shot index, each kept apart;
- the shot index's described B-roll shots (`spans`, what `ShotIndex.spans()` gives). Search, hit ordering and shot
  hits need only these.

It lives in `.findgood/cache/records-v2.sqlite` on the library's drive (SQLite, WAL), or in
`~/Library/Caches/FindGood/records` when the drive is remote or read-only. It's written in the background, one writer
per library, and only rows that changed are written. Version 1 (a whole record per row) is ignored and deleted when
version 2 is first written.

A new process starts from the index and checks every row against its file's time and size. It reads only the light
part and the spans.

### Lazy details

A record opened from the index carries neither its transcript nor its shot index (`ClipDetails`). It knows whether it
has each (`hasTranscript`, `hasShotIndex`) and its shot spans (`indexSpans`). That covers opening, browsing, search,
hit ordering, shot hits, filters, thumbnails (the contact sheet's times are in the light part) and the spoken shelf.

The first thing that asks for `transcript` or `shotIndex` reads them from the record's own row. That might be the
clip's detail pane, a save, a hunt, a delivery, a pick, the shot indexer or pruning. If the row is gone or changed
since (the index rebuilt, or the file changed), they're read from the record's file instead.

Copies of a record share the box until one of them changes it, so `transcript` and `shotIndex` keep value semantics.
Encoding a record reads them, so a save writes the same bytes as before.

A record read from its file (a cold open, `record(id)`, a take-in) has them decoded as before. CutGood's finds that
FindGood hasn't catalogued are read from their sidecars, as before.

The spoken search doesn't decode records' transcripts one by one. The first spoken search reads every transcript's
lines from the index in one query and keeps them as plain lines with their lowercased text. After that, a changed
clip's lines are replaced. Matching, ordering, hit timing and the neighbouring-line rule are `ClipSearch.spoken`'s.

The index is thrown away and rebuilt from the files, in the background, when:
- it's another version, or was made for another library label;
- it's damaged;
- it fails a spot check against the files.

Meanwhile the library opens the old way: the legacy `catalog.snapshot.json`, then the files changed since. The
snapshot is still read when there's no index, but is written only when no index can be kept. An older FindGood reading
an older snapshot still gets the right records (it reads every file changed since), just more slowly.

Delete `.findgood/cache` at any time.

## Search

`SearchCatalog.run` goes through `CatalogState` (`SearchEngine.swift`):
- every clip's words go in a dictionary of distinct words, each listing the clips that contain it;
- every filter value has a bit set of its clips;
- typing a word means one byte search over the distinct words, narrowed to the words the previous keystroke matched;
- filters and counts are bit operations and per-clip value lists;
- ranking keeps `ClipSearch.rank`'s exact order, using keys worked out once.

Search words still match inside words ("a38" finds "a380"), because a word of letters, digits and hyphens can only
match inside one run of them.

Two things still go the plain way: CutGood's marked clips of a recording, and clips the catalog doesn't know yet.
`legacyRun` is the plain pass, kept as the reference.

The catalog changes one clip at a time (`SearchCatalog.update`, which the app calls instead of making a new catalog).
For a changed, added or removed clip, it takes out and puts back only that clip's:
- words and their postings;
- filter values and bit sets;
- place tally;
- shot words (`ShotCache`);
- spoken lines, if the spoken search has been used.

Nothing else is read or worked out again, with one exception. When a change moves which spelling names an airline or
aircraft family (`mergedNames`), only the clips spelled the renamed way are refiled.

The app says which clips changed when it knows (a take-in, a review, a hunt's finds); otherwise each clip is compared
with the one filed. Equal records are a pointer comparison, so that check costs a few milliseconds. The filter hints
(`QueryVocabulary(catalog:)`) are counted from the bit sets, not the records.

Searches hold a read lock and a change takes the write lock. A cancelled search stops early, and an update older than
the last one applied is dropped. A catalog made with another brief starts afresh, as does a library reload.

The review of 2026-12-01 measured SQLite FTS5 joined with facet tables as slower than the in-memory scan. FTS5 also
can't match the middle of a word, which is why the index lives in memory.

## Switches (for checking against the old way)

| Environment | Off means |
|---|---|
| `FINDGOOD_LIBRARY_STORE=0` | every `loadRecords` reads the snapshot and changed files as before |
| `FINDGOOD_RECORD_INDEX=0` | no index; the snapshot is written as before |
| `FINDGOOD_SEARCH_ENGINE=0` | searches use the plain pass |

## Measuring

`Benchmarks` is a SwiftPM package that runs on synthetic libraries only. Build it through the lane, both
for this checkout and for an exported older commit (the baseline):

```sh
# The baseline: an older commit of this repo, exported (not a worktree). Its Package.swift finds Packages/.
mkdir -p /Volumes/SimonBotStudioSSD/xcode-dd/findgood-bench-src/base
git archive <commit> | tar -x -C /Volumes/SimonBotStudioSSD/xcode-dd/findgood-bench-src/base
cp -R Vendor /Volumes/SimonBotStudioSSD/xcode-dd/findgood-bench-src/base/
cd Benchmarks
/tmp/xcode-dd/xcode-lane.sh findgood-bench bash -c 'FINDGOOD_PACKAGE=/Volumes/SimonBotStudioSSD/xcode-dd/findgood-bench-src/base swift build -c release --scratch-path "$XCODE_DD/base"'
/tmp/xcode-dd/xcode-lane.sh findgood-bench bash -c 'FINDGOOD_BENCH_NEW=1 swift build -c release --scratch-path "$XCODE_DD/new"'
# A fixture (2,000 hunt finds, 1,000 CutGood finds in 4 folders with 2 notes each, 60 own files, 20,000 B-roll clips, 40 tracks):
B=/Volumes/SimonBotStudioSSD/xcode-dd/findgood-bench/new/release/findgood-bench
$B gen --dir /Volumes/SimonBotStudioSSD/xcode-dd/findgood-bench-data/fixture --catalog 2000 --next 1000 --next-folders 4 --uses 2 --own 60 --broll 20000 --tracks 40
# Every scenario on a fresh clone of the fixture:
bash run.sh <bench binary> <label> <fixture> <work folder> 120
```

A baseline from before FindGood left the CutGood monorepo (0.26.2 and older) has the old layout: export
`apps/findgood packages/apple/CutGoodCore packages/apple/CutGoodShots packages/apple/CutGoodDownloads` from the CutGood
repo, then link `apps/findgood/Packages/CutGoodCore` to `../../packages/apple/CutGoodCore` inside the export so the bench
finds Core, and pass `FINDGOOD_PACKAGE=<export>/apps/findgood`.

Use real paths under `/Volumes`, not `/tmp/xcode-dd`: FSEvents reports resolved paths. Run nothing else heavy while
measuring, because idle and CPU numbers are sensitive to other lanes. The scenarios are:
- `soak`: the app's take-in wiring left alone for 120 s, with or without the troublesome files (one undescribed
  picture, one file dated tomorrow, one duplicated picture) and with or without a describer;
- `look`: a no-change look;
- `open`: a fresh process, cold or warm, plus a second read in the same process;
- `lookup`: `record(id)`;
- `change`: one record changed, and one usage note added, by another process;
- `burst`: 30 drops and 60 record touches;
- `search`: typing and filters on 20,000 clips.

## Results, 2026-12-01

Mac mini M4 (4 performance cores), macOS 27, release builds, fixture on the external APFS SSD. Overlay: 3,060 records
(2,000 hunt finds, 1,000 CutGood finds in 4 folders with 2 notes each, 60 own files). B-roll: 20,000 clips. Before is
main 208818fa (the code of FindGood 0.24.0 for everything measured here); after is this branch.

| Scenario | Before | After | |
|---|---|---|---|
| Idle 120 s, problem files, no describer: CPU | 183 s (152% of a core) | 0.067 s (0.055%) | 2,700× |
| … file events / logical writes | 218 / 774 KB | 36 / 410 KB (the two files taken in, once) | |
| … memory footprint at the end | 3,351 MB | 44 MB | |
| Idle 120 s, problem files, with a describer: CPU | 148 s (122%) | 0.063 s | 2,300× |
| Idle 120 s, nothing to do: CPU | 0.22 s | 0.009 s | 24× |
| A look that finds nothing new: CPU | 4.0 s | 2.0 ms | 2,000× |
| `record(id)` | 3.6 s | 0.25 ms | 14,000× |
| Overlay read again in the same process | 3.9 s | 7 ms | 550× |
| One clip changed by another program, then read | 3.9 s | 21 ms | 190× |
| One usage note added, then read | 4.1 s | 60 ms | 70× |
| Overlay opened warm (new process): wall / CPU | 4.1 s / 4.1 s | 0.29 s / 0.53 s | 14× / 7.6× |
| Overlay opened cold (no snapshot or index): wall / CPU | 6.4 s / 4.5 s | 1.7 s / 0.7 s | 3.9× / 6.4× |
| B-roll opened warm: wall / CPU | 2.2 s / 2.2 s | 0.80 s / 2.5 s | 2.7× / 0.87× |
| B-roll opened cold: wall / CPU | 17.1 s / 5.1 s | 5.5 s / 3.3 s (+2.1 s CPU writing the index in the background) | 3.1× / 1.6× |
| B-roll read again in the same process | 2.1 s | 43 ms | 49× |
| Search with counts, 18 queries: p50 / p95 | 535 ms / 2.5 s | 33 ms / 301 ms | 16× / 8.4× |
| Burst of 30 drops and 60 record changes: CPU / last take-in | 204 s / 101 s | 1.2 s / 9.5 s | 170× |

Caveats:
- One synthetic fixture and one Mac. The Studio (M2 Max, its own drives and libraries) will differ.
- The idle gains depend on the workload. A library with nothing troublesome in it idled cheaply before as well. The
  2,000×+ figures are the loop the Studio was caught in.
- Warm B-roll opening still decodes every record. It's faster on the clock (4 cores) but costs a little more CPU than
  the single snapshot decode. Making transcripts and shot indexes lazy is the next step for warm opens and for memory.
- In the burst, one of the 30 dropped pictures had the same bytes as another, and was left alone as a duplicate.
  Before, the record was moved back and forth between the two copies.

## Results, lazy details and the incremental catalog (2026-12-01, second round)

The same Mac and fixture as above. Before is c09a2b77 (the first round), after is this round. `app-open` is what
`ReviewModel.reload` does in a new process: records from the index, the search catalog, the filter hints, then the
first search.

| Scenario | Before | After | |
|---|---|---|---|
| B-roll (20,000) app open, warm: wall / CPU | 1.50 s / 3.24 s | 0.97–1.02 s / 2.35–2.48 s | 1.5× / 1.35× |
| … memory footprint after | 765 MB | 541 MB | −29% |
| … transcripts and shot indexes decoded | 20,000 | 0 | |
| B-roll records only, warm: wall / CPU / footprint | 0.81 s / 2.52 s / 596 MB | 0.56 s / 1.52 s / 435 MB | 1.45× / 1.65× / −27% |
| Overlay (3,060) app open, warm: wall / CPU / footprint | 378 ms / 615 ms / 150 MB | 300 ms / 508 ms / 94 MB | |
| … details decoded | 3,060 | 500 (CutGood's uncatalogued finds, read from their sidecars) | |
| Search catalog after one changed clip (with filter hints) | 589 ms | 7.0 ms | 84× |
| … after 200 changed clips at once (compared, not hinted) | 582 ms | 258 ms | 2.3× |
| Spoken search, first / next | 713 ms / 790 ms | 471 ms / 171 ms | 1.5× / 4.6× |
| Search with counts, 18 queries: p50 / p95 | 35 ms / 237 ms | 16 ms / 219 ms | 2.2× / 1.1× |
| Catalog made at open | 580 ms | 406 ms | |
| One clip changed by another program, then read | 21 ms | 17 ms | |
| Burst of 30 drops and 60 record changes: CPU / last take-in | 1.73 s / 10.9 s | 1.32 s / 9.7 s | |
| Idle 120 s, nothing to do: CPU / file events | 6.5 ms / 5 | 10.5 ms / 4 | both ~0.01% of a core |

Caveats:
- Only the warm path is lazy. A cold open (no index yet) still decodes every record from its file, which is what
  builds the index.
- The spoken search still keeps every transcript's lines in memory once it's used: roughly 40–50 MB for 10,000 clips with
  24 lines each (an estimate, not measured on its own). The bench's spoken queries match nearly every line (50,000 hits), so its footprint after that
  scenario (about 1.1 GB both before and after) is the hits, not the index.
- The 200-clip burst compares every clip with the one filed (no hint). Most of its time is the 200 clips' postings
  being taken out of long lists for common words.
- Smoke test of the built app (debug build, `--typing-benchmark "qantas a380"` on the synthetic libraries): 20,000
  records, 6,670 hits, longest main-thread stall 171 ms, 99th percentile 80 ms. That's a debug build, so it isn't a
  release number. Snapshots of the Search window (B-roll and Overlay) showed the results, filter counts, hints and the
  selected clip's shots read on demand.

