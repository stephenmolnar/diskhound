# DiskHound Agent API

Localhost-only HTTP API for agents and scripts. Bound to `127.0.0.1:47970`
(never the LAN). Every request except `/v1/health` carries the bearer token
from `~/.config/diskhound/token` (0600, created on first launch).

```
T=$(cat ~/.config/diskhound/token)
curl -s -H "Authorization: Bearer $T" http://127.0.0.1:47970/v1/summary
```

- Add `?pretty=1` to any GET for indented JSON.
- `vol` accepts a volume id, a name (`External 1`) or a mount path; `internal` is the boot disk.
- Sizes are bytes (allocated on disk); timestamps are unix seconds.
- Send `X-Agent: <name>` to show up as "Last agent" in DiskHound → Settings.
- The API never deletes or moves files. Trashing stays a human action in the app.

The live catalog is `GET /v1/help`.

## Read

| Endpoint | Params | Returns |
|---|---|---|
| `GET /v1/health` | — (no auth) | liveness |
| `GET /v1/summary` | — | `text` briefing + volumes, scan, hot/growing/new/top files, categories, 24h alerts |
| `GET /v1/volumes` | — | free/used/total, `burnPerHour`, `change24h`, `change7d`, `etaFullHours`, `lastScan` |
| `GET /v1/volumes/history` | `vol`, `hours=168`, `buckets=200` | `[{ts, used, free}]` |
| `GET /v1/daily` | `vol?`, `days=30` | per-day `startUsed`, `endUsed`, `minFree`, `maxFree` |
| `GET /v1/files/top` | `vol?`, `category?`, `q?`, `min_mb=0`, `limit=50` | largest tracked files |
| `GET /v1/files/growing` | `vol?`, `hours=24`, `min_mb=1`, `limit=50` | files that grew most, with `growth` and `rate` (bytes/hour) |
| `GET /v1/files/new` | `days=7`, `min_mb=100`, `limit=100` | files created in the window |
| `GET /v1/files/hot` | — | files growing in the last 30 min (live FSEvents) |
| `GET /v1/files/info` | `path` | one file + its size history |
| `GET /v1/folders` | `path?`, `vol?`, `growth_days=7` | folder size + children by size, each with growth |
| `GET /v1/folders/top` | `sort=direct\|size\|files`, `q?`, `vol?`, `min_depth=1`, `limit=50` | folders ranked by bytes held directly (finds folders of millions of small files no file list shows), total size, or file count |
| `GET /v1/folders/growing` | `vol?`, `days=7`, `limit=40` | folders that grew most between scans |
| `GET /v1/categories` | `vol?` | bytes + file counts per category |
| `GET /v1/events` | `days=7`, `kind?`, `limit=200` | alerts and history |
| `GET /v1/scan` | — | scan progress and queue |
| `GET /v1/report` | — | the daily report text, not sent |

Folders below depth 2 are recorded when ≥ 20 MB (down to depth 7) or ≥ 1 GB (any depth); `/v1/folders` walks up to
the nearest recorded ancestor and says so in `note`.

## Act

| Endpoint | Body | Effect |
|---|---|---|
| `POST /v1/scan` | — (`?vol=` for one volume) | queue a full rescan |
| `POST /v1/scan/cancel` | — | stop the scan, clear the queue |
| `POST /v1/report` | `{"send": true}` | build the daily report and push it (Mac banner + iPhone) |
| `POST /v1/events` | `{"title", "detail"?, "severity" 0-2?, "path"?, "notify"?}` | log a finding to DiskHound's timeline; `notify: true` also banners + pushes |

## Event kinds

`lowspace`, `recovered`, `burn`, `balloon`, `milestone`, `newfile`, `hugedir`,
`daily`, `scan`, `mount`, `unmount`, `trash`, `agent`.

## Errors

JSON `{"error": "..."}` with `400` (bad params), `401` (token), `404` (no route),
`405` (wrong method).
