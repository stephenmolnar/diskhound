import Foundation

/// `DiskHound --demo [page]` runs on invented data in a throwaway folder. Nothing
/// real is read: no scans, file watching, servers, Vault or saved settings.
/// `page` is a `Page` case name, e.g. `growth`.
enum Demo {
    static let on = CommandLine.arguments.contains("--demo")
    static let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DiskHoundDemo-\(getpid())", isDirectory: true)
    static let defaults = UserDefaults(suiteName: "diskhound.demo")!

    private static let GB = 1e9
    private static let now = Date().timeIntervalSince1970
    private static let day = 86400.0

    private struct Drive { let id, name, mount, fs: String; let total: Double; let used: (Double) -> Double }
    // `used` takes days since the start of a 30-day window and returns GB.
    private static let drives = [
        Drive(id: "internal", name: "Macintosh HD", mount: "/", fs: "APFS", total: 994.7,
              used: { 806 + 3.6 * $0 - ($0 > 12 ? 41 : 0) + 3 * sin($0 * 1.7) }),
        Drive(id: "media", name: "Media", mount: "/Volumes/Media", fs: "APFS", total: 4000,
              used: { 2890 + 5.5 * $0 + ($0 > 20 ? 60 : 0) }),
        Drive(id: "backup", name: "Backup", mount: "/Volumes/Backup", fs: "Mac OS Extended", total: 2000,
              used: { 1310 + 2 * $0 }),
    ]

    // path, GB, file count, GB gained over the last week
    private static let folders: [String: [(String, Double, Int, Double)]] = [
        "internal": [
            ("/Users/alex/Movies/Final Cut Projects", 148, 3_120, 22), ("/Users/alex/Movies/Exports", 61, 84, 7),
            ("/Users/alex/Pictures/Photos Library.photoslibrary", 132, 61_400, 0), ("/Users/alex/Music", 28, 4_210, 0),
            ("/Users/alex/Library/Caches", 38, 212_000, 9), ("/Users/alex/Library/Developer/Xcode/DerivedData", 54, 388_000, 14),
            ("/Users/alex/Library/Developer/CoreSimulator", 41, 140_200, 0), ("/Users/alex/Library/Application Support", 36, 96_300, 2),
            ("/Users/alex/Library/Containers/com.docker.docker", 64, 310, 11), ("/Users/alex/Library/Mail", 12, 84_100, 0.4),
            ("/Users/alex/Projects/ml-experiments", 47, 18_700, 8), ("/Users/alex/Projects/web-app", 9, 121_000, 0.6),
            ("/Users/alex/Projects/ios-client", 14, 42_800, 1), ("/Users/alex/Downloads", 33, 910, 12),
            ("/Users/alex/Documents", 17, 12_300, 0), ("/Users/alex/Desktop", 4, 140, -2),
            ("/Applications", 72, 402_000, 1), ("/Library", 21, 88_000, 0), ("/private/var", 18, 9_400, 3), ("/opt/homebrew", 13, 164_000, 0.5),
        ],
        "media": [
            ("/Volumes/Media/Footage/2026", 1240, 5_900, 46), ("/Volumes/Media/Footage/2025", 690, 4_100, 0),
            ("/Volumes/Media/Archive", 612, 21_000, 0), ("/Volumes/Media/Masters", 420, 1_900, 12), ("/Volumes/Media/Stock", 148, 8_800, 0),
        ],
        "backup": [("/Volumes/Backup/Time Capsule", 980, 410_000, 14), ("/Volumes/Backup/Clones", 384, 190_000, 0)],
    ]

    // path, GB, GB gained over the last day, age in days
    private static let files: [(String, Double, Double, Double)] = [
        ("/Volumes/Media/Footage/2026/Coastline_A001_C014.mov", 212.4, 0, 21), ("/Volumes/Media/Footage/2026/Coastline_A001_C009.mov", 188.1, 0, 21),
        ("/Volumes/Media/Masters/Harbor_Master_ProRes.mov", 146.9, 7.8, 44), ("/Volumes/Media/Archive/2024-projects.tar.zst", 98.2, 0, 300),
        ("/Volumes/Backup/Clones/macbook-2025.dmg", 91.7, 2.2, 190),
        ("/Users/alex/Library/Containers/com.docker.docker/Data/vms/0/Docker.raw", 58.6, 4.1, 260),
        ("/Users/alex/Movies/Final Cut Projects/Harbor.fcpbundle/render/r_0418.mov", 36.8, 9.7, 5),
        ("/Users/alex/Movies/Exports/Harbor_v7_4K.mov", 28.4, 0, 2.2), ("/Users/alex/Movies/Exports/Harbor_v6_4K.mov", 27.9, 0, 9),
        ("/Users/alex/Projects/ml-experiments/data/train.parquet", 19.2, 0, 40), ("/Users/alex/Projects/ml-experiments/runs/checkpoint-9000.safetensors", 14.6, 0, 0.6),
        ("/Users/alex/Projects/ml-experiments/runs/checkpoint-8000.safetensors", 14.6, 0, 1.4), ("/Users/alex/Downloads/Xcode_27.xip", 11.9, 0, 3.1),
        ("/Users/alex/Library/Application Support/Notes/index.sqlite", 9.8, 0.3, 400), ("/private/var/vm/sleepimage", 8.6, 0, 120),
        ("/Users/alex/Downloads/city-tiles.zip", 7.4, 0, 0.3), ("/Users/alex/Projects/web-app/logs/server.log", 6.3, 5.2, 12),
        ("/Users/alex/Library/Caches/Player/stream.cache", 4.8, 1.6, 33), ("/Users/alex/Music/Sessions/Live_Room_24bit.wav", 3.9, 0, 75),
        ("/Users/alex/Projects/web-app/db/dev.sqlite", 3.1, 0.8, 90), ("/Users/alex/Downloads/ubuntu-26.04-arm64.iso", 2.9, 0, 6),
        ("/Users/alex/Pictures/Panoramas/ridge-stitch.psd", 2.6, 0, 16),
    ]

    // path, GB now, GB gained in the last 30 minutes
    private static let growing: [(String, Double, Double)] = [
        ("/Users/alex/Projects/web-app/logs/server.log", 6.3, 1.9),
        ("/Users/alex/Movies/Final Cut Projects/Harbor.fcpbundle/render/r_0418.mov", 36.8, 1.2),
        ("/Users/alex/Library/Containers/com.docker.docker/Data/vms/0/Docker.raw", 58.6, 0.42),
        ("/Volumes/Media/Masters/Harbor_Master_ProRes.mov", 146.9, 0.9), ("/Users/alex/Library/Caches/Player/stream.cache", 4.8, 0.09),
    ]

    @MainActor static func start() {
        defaults.removePersistentDomain(forName: "diskhound.demo")
        seedHistory()
        let m = Monitor.shared
        m.volumes = drives.map { d in
            let used = d.used(30), free = d.total - used, d24 = used - d.used(29)
            let perHour = d24 / 24
            return VolumeInfo(id: d.id, name: d.name, mount: d.mount, fs: d.fs, total: Int64(d.total * GB), free: Int64(free * GB),
                              rawFree: Int64(free * 0.88 * GB), used: Int64(used * GB), isInternal: d.id == "internal", mounted: true,
                              burnPerHour: d.id == "internal" ? 3.4 * GB : perHour * GB, change24h: Int64(d24 * GB), change7d: Int64((used - d.used(23)) * GB),
                              etaFullHours: perHour > 0 ? free / perHour : nil, lastScan: now - 5 * 3600, scanning: false)
        }
        m.hot = growing.map { p, size, gain in
            FileEntry(path: p, size: Int64(size * GB), volume: volume(p), firstSeen: 0, lastSeen: now, mtime: now, category: Classifier.category(path: p),
                      growth: Int64(gain * GB), rate: gain * 2 * GB,
                      spark: (0..<24).map { i in (size - gain * pow(1 - Double(i) / 23, 1.6)) * GB })
        }
        m.watchedEvents = 184_233
        m.liveFeed = [
            ("~/Projects/web-app/logs/server.log +212 MB → 6.3 GB", 0), ("~/Movies/…/Harbor.fcpbundle/render/r_0418.mov +148 MB → 36.8 GB", 0),
            ("server.log is ballooning — 3.8 GB/h · now 6.1 GB", 3), ("~/Library/…/Docker.raw +31 MB → 58.6 GB", 0),
            ("new ~/Downloads/city-tiles.zip · 7.4 GB", 1), ("New large file: city-tiles.zip — 7.4 GB · ~/Downloads", 2),
            ("~/Projects/web-app/logs/server.log +190 MB → 5.9 GB", 0), ("removed ~/Desktop/old-export.mov (2.1 GB)", 1),
            ("scan complete · Macintosh HD · 1.8M files in 3m 12s", 1), ("scan started · Macintosh HD (873 GB used)", 1),
            ("mounted Media · 885 GB free", 1), ("DiskHound online · 3 volumes · watching 3 roots", 1),
        ].enumerated().map { i, l in (ts: now - Double(i * i) * 9 - 4, text: l.0, color: l.1) }
        m.refreshLists()

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--demo"), i + 1 < args.count, let p = Page.allCases.first(where: { "\($0)" == args[i + 1] }) {
            Nav.shared.explorerPath = "/Users/alex"
            Nav.shared.page = p
        }
    }

    private static func seedHistory() {
        let db = Database.shared
        for d in drives {
            for i in 0...360 {
                let t = Double(i) / 12, used = d.used(t)
                db.recordVolumeSample(vol: d.id, ts: now - (30 - t) * day, used: Int64(used * GB), free: Int64((d.total - used) * GB), total: Int64(d.total * GB))
            }
            db.upsertVolume(VolumeInfo(id: d.id, name: d.name, mount: d.mount, fs: d.fs, total: Int64(d.total * GB), free: 0, rawFree: 0, used: 0,
                                       isInternal: d.id == "internal", mounted: true, burnPerHour: 0, change24h: 0, change7d: 0, lastScan: 0, scanning: false))
        }
        for (p, size, gain, _) in files where gain > 0 {
            for i in 0..<30 {
                let s = size - gain * (1 - Double(i) / 30)
                _ = db.observeFile(path: p, vol: volume(p), size: Int64(s * GB), mtime: now, born: now, category: Classifier.category(path: p), ts: now - day * (1 - Double(i) / 30))
            }
        }
        for ago in [6.0, 3.0, 0.2] {
            for d in drives {
                let dirs = tree(d, gainLeft: ago / 7)
                let mine = ago < 1 ? files.filter { volume($0.0) == d.id } : []
                let end = now - ago * day
                var cats: [String: (Int64, Int)] = [:]
                for (n, share, count) in [("Video", 0.31, 3_300), ("Images", 0.17, 61_900), ("Developer", 0.16, 702_000), ("VMs & Containers", 0.08, 310), ("Apps", 0.08, 402_000),
                                          ("Caches", 0.05, 212_000), ("Databases", 0.04, 1_900), ("Audio", 0.04, 4_300), ("Archives", 0.03, 820), ("Small Files", 0.04, 610_000)] {
                    cats[n] = (Int64(d.used(30) * share * GB * (d.id == "internal" ? 1 : 0.4)), count)
                }
                db.applyScan(vol: d.id, start: end - 192, end: end,
                             files: mine.map { .init(path: $0.0, size: Int64($0.1 * GB), mtime: now - min($0.3, 0.1) * day, born: now - $0.3 * day, category: Classifier.category(path: $0.0)) },
                             dirs: dirs, categories: cats, totalFiles: dirs.first { $0.depth == 0 }?.files ?? 0, totalBytes: Int64(d.used(30) * GB), errors: 0)
            }
        }
        let log = "/Users/alex/Projects/web-app/logs/server.log"
        for (hours, kind, sev, title, detail, path, vol) in [
            (0.3, "balloon", 2, "server.log is ballooning", "3.8 GB/h · now 6.1 GB · ~/Projects/web-app/logs/server.log", log, "internal"),
            (1.1, "milestone", 1, "server.log passed 5 GB", "~/Projects/web-app/logs/server.log is now 5.0 GB", log, "internal"),
            (7.2, "newfile", 1, "New large file: city-tiles.zip", "7.4 GB · ~/Downloads", "/Users/alex/Downloads/city-tiles.zip", "internal"),
            (9.0, "daily", 0, "DiskHound daily report", "Macintosh HD: 120 GB free of 995 GB · used 8.1 GB more in 24h", "", ""),
            (14.4, "newfile", 1, "New large file: checkpoint-9000.safetensors", "14.6 GB · ~/Projects/ml-experiments/runs", "", "internal"),
            (26.0, "mount", 0, "Media connected", "885 GB free of 4.00 TB · APFS", "/Volumes/Media", "media"),
            (51.0, "burn", 2, "Macintosh HD is filling fast", "+6.2 GB in 15m · 124 GB left · top: ~/Movies/Exports/Harbor_v7_4K.mov", "", "internal"),
            (98.0, "hugedir", 1, "Huge folder: 388K files", "~/Library/Developer/Xcode/DerivedData · 54 GB · took 41s to read", "", "internal"),
            (430.0, "recovered", 0, "Macintosh HD has room again", "146 GB free", "/", "internal"),
            (433.0, "lowspace", 1, "Macintosh HD running low", "47 GB free (4.7%) · full in ~9 days at current rate", "/", "internal"),
        ] { db.insertEvent(kind: kind, severity: sev, title: title, detail: detail, path: path, vol: vol, ts: now - hours * 3600) }
    }

    private static func volume(_ p: String) -> String { drives.first { $0.id != "internal" && p.hasPrefix($0.mount) }?.id ?? "internal" }

    private static func tree(_ d: Drive, gainLeft: Double) -> [Database.ScannedDir] {
        var size: [String: Double] = [d.mount: 0], count: [String: Int] = [d.mount: 0]
        for (path, gb, n, gain) in folders[d.id] ?? [] {
            var p = path
            while true {
                size[p, default: 0] += gb - gain * gainLeft
                count[p, default: 0] += n
                if p == d.mount { break }
                p = (p as NSString).deletingLastPathComponent
            }
        }
        let base = (d.mount as NSString).pathComponents.count
        return size.map { p, gb in
            .init(path: p, parent: p == d.mount ? "" : (p as NSString).deletingLastPathComponent, size: Int64(gb * GB), files: count[p] ?? 0,
                  depth: (p as NSString).pathComponents.count - base)
        }
    }
}
