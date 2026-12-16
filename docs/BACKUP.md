# Google Drive backup

FindGood mirrors your master footage folders to Google Drive as a **plain, unencrypted copy** with the same folder layout (`RawFootage/MAY-26/BOM-KUL-ADL/…`). That makes Drive both an off-site backup you can read without FindGood and a place to download any clip while travelling.

## Setting it up once

FindGood never signs into Google Drive for you and never runs `rclone config`. You set up your rclone remote once on the Mac that holds the master drive.

1. **Install rclone**

   ```bash
   brew install rclone
   ```

   FindGood looks for `rclone` in your configured path setting, then `/opt/homebrew/bin/rclone`, `/usr/local/bin/rclone`, `/usr/bin/rclone`, and your login shell's `PATH`. You can also pass `--rclone /path/to/rclone` on the CLI.

2. **Configure a Google Drive remote**

   ```bash
   rclone config
   ```

   - Choose `n` (New remote), name it something short such as `gdrive`.
   - Choose `drive` (Google Drive).
   - For faster, steadier transfers on a multi-terabyte archive, creating your own Google Cloud OAuth client ID (as described in rclone's Google Drive docs) is strongly recommended.
   - Sign in through the browser when rclone asks.

3. **Choose the folder on Drive**

   Create or pick a top-level folder on Drive for the mirror, for example `gdrive:FlightFormula`. When you back up `--folders RawFootage` from `/Volumes/LocalRAID/FlightFormula`, files land at:

   ```text
   gdrive:FlightFormula/RawFootage/MAY-26/BOM-KUL-ADL/X4/VID_20260512_001.insv
   ```

   Check that rclone can reach your remote:

   ```bash
   rclone lsd gdrive:FlightFormula
   ```

## What it does — and what it never does

**What it does:**

- Walks only the folders you pick under the master root (default: `RawFootage`).
- Lists the remote with `rclone lsjson -R --hash --hash-type sha256 --files-only` and compares every file by relative path, byte size, and SHA-256.
- Uploads **newest trips first** (dated trip folders like `MAY-26` or `2026-05`, newest month first), then the rest oldest-first.
- Copies files in small batches using `rclone copy` with:
  `--drive-stop-on-upload-limit --transfers 2 --drive-chunk-size 256M --tpslimit 8` (plus optional `--bwlimit`).
- Checks every uploaded file back against **Drive's own SHA-256** (`rclone lsjson --hash --hash-type sha256`) before marking it backed up. Local SHA-256 hashes are cached once by path, size, and modified time in the ledger so big files are not re-read unnecessarily.
- Records verified `ClipLocation` entries for FindGood clips (with `role: original`, `sha256`, `bytes`, `verified`, and Drive's `remoteId`) and ledger entries for everything else too (sidecars, `.lrv` previews, `.srt` telemetry, `.aae` edits, photos).

**What it never does:**

- **Never deletes anything** on Google Drive or on the master drive. FindGood only ever invokes `rclone lsjson` and `rclone copy` — never `sync`, `move`, `delete`, `purge`, `deletefile`, `rmdir`, or `rmdirs`.
- **Never backs up Final Cut libraries or scratch folders.** `*.fcpbundle`, `FCPX-Files`, hidden files and folders (`.*`), `.incoming`, and `.findgood*` are always skipped.
- **Never silently overwrites a different file on Drive.** If a file already exists at the same path on Drive with a different SHA-256 or size, FindGood reports it plainly and leaves it untouched. It is only re-sent if the planner flags it and you explicitly pass `--allow-overwrite`.
- **Never counts an upload without a matching SHA-256.** Name and size find candidates; only a full SHA-256 match marks a file verified.

## Limits and scheduling

- **Google's 750 GB daily cap:** Google Drive stops accepting uploads after 750 GB per 24 hours. FindGood defaults to a **700 GB rolling 24-hour budget** (`--budget-gb`) tracked in the backup's ledger (below) and passes `--drive-stop-on-upload-limit`. If Google still returns an upload-limit or rate-limit error, FindGood stops cleanly with *"Google's daily limit reached, carrying on tomorrow"* and resumes automatically once the cooldown passes. With the budget spent, the home base's loop sleeps until enough of the last 24 hours' uploads age out for the next file (`BackupLedger.budgetRoom`), without listing Drive or walking the master meanwhile; an arrival doesn't wake it, Start the Backup or Resume does.
- **Home uplink speed:** On a 35–50 Mbit/s uplink, an initial 13 TB archive takes several weeks running quietly in the background. New trips (100–300 GB) catch up within a day because newest trips upload first. Pass `--bwlimit` (for example `--bwlimit 4M`) to leave headroom for the rest of the household.
- **Overnight schedule:** By default, uploads run between **23:00 and 08:00** local time (`--hours 23-8`). Pass `--any-time` to run around the clock, or `--hours HH-HH` for a custom window.
- **Pause and resume:** `findgood backup pause` stops cleanly after cancelling any in-flight rclone process group and keeps every file already verified. `findgood backup resume` clears the pause so the next run picks up where it left off.

## Running and checking backup

```bash
# 1. Plan what needs to be uploaded (reads master + remote, uploads nothing)
findgood backup plan \
  --master /Volumes/LocalRAID/FlightFormula \
  --remote gdrive:FlightFormula \
  --folders RawFootage

# 2. Preview a run without uploading anything
findgood backup run \
  --master /Volumes/LocalRAID/FlightFormula \
  --remote gdrive:FlightFormula \
  --folders RawFootage \
  --dry-run

# 3. Run uploads (overnight window by default, or pass --any-time)
findgood backup run \
  --master /Volumes/LocalRAID/FlightFormula \
  --remote gdrive:FlightFormula \
  --folders RawFootage \
  --bwlimit 4M

# 4. Check progress, 24-hour usage, measured speed, ETA, and any problem
findgood backup status --master /Volumes/LocalRAID/FlightFormula

# 5. Pause or resume
findgood backup pause  --master /Volumes/LocalRAID/FlightFormula
findgood backup resume --master /Volumes/LocalRAID/FlightFormula
```

### Where state is kept

FindGood keeps all backup state in the home base's own folder, never on the master (the RAID is only ever added to):
`~/Library/Application Support/FindGood/HomeBase/backup/<location id>/`, one folder per Drive mirror (its
`VaultLocation` id, `loc_…`), or under the "Base state folder" chosen in Settings › Home base. The command line uses
that same folder (so `findgood backup pause` pauses the app's backup, and the two share one run lock); pass
`--state <folder>` to use another, `--location-id` to name the backup.

| File | What it holds |
|---|---|
| `ledger.json` | Cached local SHA-256 hashes, every verified or mismatched file, rolling 24 h transfer log, measured speed, pause flag, the master and remote it is for |
| `plan.json` | The latest backup plan in upload order |
| `status.json` | Current `BackupStatus` snapshot (totals, backed up, bytes today, paused, last problem, speed, ETA) |

A ledger an older FindGood kept on the master (`<master>/.findgood/backup/`) is copied into the state folder the first
time and left where it was; FindGood never writes there again.

With `--library <folder>` (and always in the app's home base mode), the library's catalogue hears what each run
verified: the Drive mirror is registered in `.findgood/locations.json` (kind `googleDrive`, role `backup`) and each clip
whose file is verified on Drive gets a `ClipLocation` there. Catalogue only: the sidecars beside media are untouched. A
360 recording counts only once every one of its files is verified.

### Checking or downloading a clip by hand

Because the mirror is plain and unencrypted, you can inspect or pull any clip directly with `rclone`:

```bash
# Check Drive's SHA-256 for one file
rclone lsjson --hash --hash-type sha256 \
  "gdrive:FlightFormula/RawFootage/MAY-26/BOM-KUL-ADL/iPhone17P/IMG_7513.MOV"

# Download one clip while travelling
rclone copy \
  "gdrive:FlightFormula/RawFootage/MAY-26/BOM-KUL-ADL/iPhone17P/IMG_7513.MOV" \
  ~/Downloads/
```
