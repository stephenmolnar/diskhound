# DiskHoundMobile

> iPhone companion for DiskHound. Finds the Mac over Bonjour (`_diskhound._tcp`),
> pairs automatically, polls live status every 2s, and receives APNs pushes.

## Pairing

`deploy.sh` reads the Mac's API token (`~/Library/Application Support/DiskHound/api-token.txt`)
and passes it to `xcodebuild` as `DH_PAIR_TOKEN` / `DH_MAC_NAME`. They land only in the
built app's Info.plist (`DHPairToken`, `DHMacName`) — never in source. On first launch
`Client` adopts them, so a phone installed from this Mac is paired with no code entry.

The token is stored in the iPhone's Keychain. The 6-digit code from the Mac's Settings page
(accepted only while that page is open, locked after five wrong tries) still works for any other phone, after
an Unpair (which disables auto-pairing until the next code pair), or if the Mac's token
is reset (the phone gets a 401 and drops back to the pairing screen).

**Bundle:** `BUNDLE_ID` in the gitignored `local.conf` (template: `local.conf.example`) · **Peer-to-peer relay:** `127.0.0.1:47961` (AWDL fallback when the router isolates Wi-Fi clients)

`Models.swift`, `Theme.swift` and `Format.swift` are copies of the Mac app's files — edit there, copy here.

```
./deploy.sh    # device build (ASC API key signing) → Wi-Fi install, or queued for the autoinstall agent
```
