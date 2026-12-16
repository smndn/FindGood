# Releasing FindGood

FindGood ships separately from CutGood: its own version (`VERSION`), feed, tags and schedule. A FindGood release
never waits on CutGood, and merging to `main` ships nothing. Like CutGood for Mac, it is a Developer ID–signed,
notarised download that updates itself with [Sparkle](https://sparkle-project.org).

```sh
scripts/release.sh --notes "What changed" [--install] [--dry-run]
```

Release from a clean checkout of `main`, with `VERSION` bumped and pushed first. Each release tags its commit
`findgood-<build>`. See what's unshipped with
`git log $(git describe --tags --match 'findgood-*' --abbrev=0)..HEAD`.

### Build numbers: commit count + 3500

The build number (`CFBundleVersion`, `sparkle:version`) is `git rev-list --count HEAD` **plus `BUILD_OFFSET=3500`**,
set in both `scripts/make-app.sh` and `scripts/release.sh`. FindGood used to live in the CutGood monorepo, where the
build was the monorepo's commit count; the last release published from there was build `3389` (and monorepo HEAD at
extraction was `3411`). This repo starts
counting from 1, so the offset keeps every new build strictly above 3411 and still only going up, which Sparkle needs to offer
an update. Never lower or remove the offset; if it ever has to change, only raise it. The monorepo's older
`findgood-*` tags stay in the CutGood repo.

| | |
| --- | --- |
| Bundle ID | `org.cutgood.findgood` (every build; builds before 0.1.0 were `com.cutgood.findgood`, and the app carries their settings over once) |
| Version | `VERSION` |
| Architecture | Apple silicon, macOS 26 or later |
| Channel | `https://updates.cutgood.org/findgood/appcast.xml` |
| Stable download | `https://updates.cutgood.org/findgood/latest` |
| Command-line tool | inside the app, `FindGood.app/Contents/Helpers/findgood`, so it updates with the app |

## How a release is built

`scripts/release.sh`:

1. Refuses a dirty tree, and a build number that isn't newer than the live FindGood appcast's.
2. `make-app.sh` with `FINDGOOD_FEED` set: release build, Sparkle embedded, the CLI in `Contents/Helpers`, and
   the feed URL and Sparkle public key in Info.plist. Only builds with a feed check for updates, so
   `swift run` and local `make-app.sh --install` builds never do.
3. Signs inside out with Developer ID, hardened runtime and a secure timestamp: Sparkle's helpers, the
   framework, the CLI, then the app. No App Sandbox and no entitlements: FindGood reads any drive and runs
   ffmpeg and the Claude Code and Codex CLIs.
4. Notarises with the `cutgood-notary` profile, staples, checks Gatekeeper.
5. Zips, EdDSA-signs with the `cutgood` Sparkle key, prepends an item to the appcast, and uploads both to
   `cutgood-releases/findgood/` in R2 (served by the `cutgood-updates` Worker, which lives in the CutGood repo's
   `apps/updates`). Uploads use `wrangler` from `PATH`, or `npx -y wrangler@4` when it isn't installed.

Output: `/Volumes/SimonBotStudioSSD/dist/findgood-release/FindGood-<version>-<build>/` on the build drive (set `FINDGOOD_DIST_DIR` to change it), never in the repo. `--dry-run` does everything but upload.

## What the releasing Mac needs

The same as CutGood for Mac, all shared (see `apps/next/RELEASING.md` in the CutGood repo): the
Developer ID Application identity for team `675L6GS923`, the `cutgood-notary` profile, the Sparkle key
(Keychain account `cutgood`) and `~/.cloudflare/personal.env`.

## First launch after switching bundle ID

macOS keys drive access to the bundle ID, so the first release build asks once again for access to the RAID
and the library drive. Library, source and AI settings come across from the old app automatically.
