<img src="docs/icon.png" width="96" alt="">

# DiskHound

Storage intelligence for macOS: charts free space over time, tracks large files,
catches files that balloon in real time, and sends alerts plus a daily report.
An optional iPhone companion lives in `DiskHoundMobile/`.

All data stays on your Mac in `~/Library/Application Support/DiskHound/`.

![Command Center: free space, burn rate and live file activity](docs/screenshots/overview.png)

| | |
|---|---|
| ![Explorer](docs/screenshots/explorer.png) | ![Growth Radar](docs/screenshots/growth.png) |
| **Explorer**: a treemap you can drill into. Amber folders grew this week. | **Growth Radar**: files growing right now and over time, filtered or sorted by disk. |
| ![Volumes](docs/screenshots/volumes.png) | ![Largest Files](docs/screenshots/largest.png) |
| **Volumes**: history, daily change and categories for each drive. | **Largest Files**: search and filter every large file. |
| ![Events](docs/screenshots/events.png) | |
| **Events**: low space, fast growth, new large files and daily reports. | |

<sub>Screenshots use demo mode (`DiskHound.app/Contents/MacOS/DiskHound --demo`): invented files and drives.</sub>

## Mac app

Requires macOS 14+ and Xcode.

```
cd DiskHound
cp local.conf.example local.conf   # optional: signing identity, bundle ID, pushes
./deploy.sh                        # builds and installs /Applications/DiskHound.app
```

Grant **Full Disk Access** in System Settings → Privacy & Security, or protected
folders are skipped. Without `SIGN_IDENTITY` the app is ad-hoc signed and macOS
asks for that grant again after each rebuild.

## iPhone app

Requires iOS 17+ and an Apple Developer team.

```
cd DiskHoundMobile
cp local.conf.example local.conf   # set DEVELOPMENT_TEAM and BUNDLE_ID
./deploy.sh
```

The app pairs itself when you install it from your Mac. To pair another phone, open
**Settings** in DiskHound on the Mac and enter the 6-digit code. Codes work only while
that page is open, and five wrong ones lock pairing.

### Pushes

Optional. They need a paid Apple Developer account, an APNs key (`.p8`), and
[Vault](https://github.com/stephenmolnar/vault), which holds the key. Everything
else in DiskHound works without Vault.

1. Install Vault with your team ID and bundle prefix. Its inventory already grants
   `<prefix>.diskhound` the three `apns*` keys.
2. In `local.conf`, set `SIGN_IDENTITY` (same team as Vault), `BUNDLE_ID`,
   `VAULT_BUNDLE_ID` and `APNS_TOPIC`, then run `./deploy.sh`.
3. Submit the key, then approve the three entries in Vault.app:

```
/Applications/DiskHound.app/Contents/MacOS/DiskHound --add-apns-key ~/Downloads/AuthKey_XXXXXXXXXX.p8
```

The built iPhone app contains your Mac's pairing token. Don't share that build.

## Local API

Scripts can query DiskHound on `127.0.0.1:47970`. See [API.md](DiskHound/API.md).

## License

MIT. See [LICENSE](LICENSE).
