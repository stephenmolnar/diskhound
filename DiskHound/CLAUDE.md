# DiskHound

> Storage intelligence for this Mac and every attached drive. Charts free
> space over time, tracks large files, catches files that balloon in real time,
> and pushes alerts + a daily report to the DiskHoundMobile iPhone app.

**Bundle:** `BUNDLE_ID` in `local.conf` · **Phone API:** `:47950` (`_diskhound._tcp`) · **Agent API:** `127.0.0.1:47970` (see `API.md`) · **DB:** `~/Library/Application Support/DiskHound/history.sqlite`

## Pieces

| File | Role |
|---|---|
| `Monitor.swift` | Orchestrator: volume sampling (10s, recorded per minute), trends/ETA, alerts, growth tracker, scan queue, daily report |
| `Scanner.swift` | `fts` walk per volume (`FTS_PHYSICAL \| FTS_XDEV`), allocated bytes, hard links counted once, post-order folder totals, categories |
| `Watcher.swift` | File-level FSEvents over `/` + external mounts; lstat's files ≥ watch threshold |
| `Database.swift` | SQLite (WAL): `vsamples`, `daily`, `files`, `fsamples`, `dirs`, `dir_hist`, `categories`, `scans`, `events`, `kv` |
| `Notifier.swift` | Mac banners + APNs (.p8 token auth; `apnsKeyP8`, `apnsKeyId`, `apnsTeamId` from Vault via `Secrets.swift`) |
| `APIServer.swift` | LAN JSON API + Bonjour + 6-digit pairing for the iPhone (only while Settings is open; locks after 5 wrong codes) |
| `AgentAPI.swift` | Localhost agent API, token in `~/.config/diskhound/token`; catalog at `/v1/help`, docs in `API.md`. Keep the two in sync |
| `Models.swift`, `Theme.swift`, `Format.swift` | Copied verbatim into `DiskHoundMobile/` — keep in sync |

## Paths

The internal data volume is scanned at `/System/Volumes/Data` but every path is
stored in its firmlinked form (`/Users/...`) so scan results and FSEvents
observations land on the same row. See `PathMap`.

## Alerts

| Kind | Fires when |
|---|---|
| `lowspace` | free < max(lowFreeGB, lowFreePct × capacity); escalates at ½ and ⅕ of that |
| `burn` | used grew ≥ burnAlertGB in 15 min (1h cooldown per volume) |
| `balloon` | one file grows ≥ balloonMBperMin sustained ≥ 2 min and ≥ 500 MB (1h cooldown per file) |
| `milestone` | a tracked file crosses 1/2/5/10/20/50/100/200/500 GB |
| `newfile` | a file born in the last 24h reaches newFileAlertGB |
| `daily` | once a day at dailyReportHour |

## Deploy

Signing identity, bundle IDs and the APNs topic live in the gitignored `local.conf`
(template: `local.conf.example`). Never put them in source.

```
./deploy.sh                       # Mac app → /Applications/DiskHound.app
../DiskHoundMobile/deploy.sh      # iPhone app over Wi-Fi (queues if the phone is away)
```

Grant **Full Disk Access** (System Settings → Privacy & Security) or protected
folders are skipped. With a stable `SIGN_IDENTITY` the grant survives rebuilds.
