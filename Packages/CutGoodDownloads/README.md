# Shared downloads

FindGood and Next share `Route`, `HostGate`, yt-dlp argument construction and the YouTube process semaphore. Next's `LinkFetcher` routes every fetch and source metadata inspection through `RoutedDownloads`. The app, agents and `cutgood-next` load FindGood's preferences domain (`org.cutgood.findgood`): `downloadRoutes`, the older `routes` string array, `cookiesFrom`, and `defaultDownloadRoute`. The Downloads tab saves to this same domain. The built-in order is this Mac, saved proxies (warehouse by default), then iPhone USB. A selected default goes first.

Cooldowns remain in `~/Library/Application Support/org.cutgood.findgood/rests.json`, with a sibling advisory lock for atomic read/merge/write across processes. A bot check or HTTP 429 rests only that site on that route for 30 minutes initially (YouTube). Each selection refreshes the file.

Two kernel `flock` slots in `/Volumes/MacMINI-Ext/cutgood-next-tools/download-locks` cap YouTube work across FindGood, Next and their CLI processes. Descriptors close on exec and process exit; no stale PID cleanup is needed. A locked `starts.json` records the next allowed start on each route (3–8 seconds). The semaphore is acquired after the in-process gate so that its spacing applies immediately before the request. Metadata participates too. Test environments can set `CUTGOOD_DOWNLOAD_LOCKS` to an isolated folder. Raw independently invoked yt-dlp processes must use this package's gate to participate.

`attempts.log` and stderr contain route names and outcomes, never full command arguments, proxy credentials, cookies, or yt-dlp stderr. `cutgood-next routes` checks public IPs through api.ipify.org and reports known YouTube cooldowns without making another YouTube request. “Ready (not probed)” does not claim that YouTube accepted a live download.

USB detection requires an iPhone USB hardware port and an active 172.20.10.x client address. yt-dlp gets `--source-address` and IPv4, with inherited proxy configuration cleared. For app HTTP requests, a dedicated URLSession protocol uses Network.framework with both `NWParameters.requiredInterface` and `requiredLocalEndpoint`; URLSession itself has no public per-interface option. The transport handles HTTP/1.1 GET, TLS, redirects, chunked responses and cancellation, caps image responses at 64 MiB, and fails closed on unplugging. No proxy app or warehouse installation is involved.

References: [Apple NWParameters](https://developer.apple.com/documentation/network/nwparameters), [yt-dlp options](https://github.com/yt-dlp/yt-dlp#usage-and-options).

The shared package tests use fake interfaces and subprocesses, with no YouTube traffic. A real tethered phone is needed to prove its public IP differs from the Mac's; the CLI reports that comparison when attached.
