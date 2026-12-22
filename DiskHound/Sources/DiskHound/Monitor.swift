import Foundation
import AppKit

enum Prefs {
    static let d = Demo.on ? Demo.defaults : UserDefaults.standard
    static func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }
    static func double(_ k: String, _ def: Double) -> Double { d.object(forKey: k) as? Double ?? def }
    static func int(_ k: String, _ def: Int) -> Int { d.object(forKey: k) as? Int ?? def }
    static func string(_ k: String, _ def: String) -> String { d.string(forKey: k) ?? def }
    static var excludes: [String] {
        string("excludes", "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    static let GB: Double = 1_000_000_000
    static let MB: Double = 1_000_000
}

@MainActor
@Observable
final class Monitor {
    static let shared = Monitor()

    // Live state
    var volumes: [VolumeInfo] = []
    var scan = ScanState()
    var hot: [FileEntry] = []
    var newLarge: [FileEntry] = []
    var topFiles: [FileEntry] = []
    var growing24h: [FileEntry] = []
    var categories: [CategoryStat] = []
    var recentEvents: [StorageEvent] = []
    var events24h = 0
    var trackedFiles = 0
    var watchedEvents = 0
    var liveFeed: [(ts: Double, text: String, color: Int)] = []   // terminal-style ticker
    var fullDiskAccess = true
    var lastSample: Double = 0
    var tick = 0

    // Growth tracker: path -> recent (ts, size) observations
    private var obs: [String: [(ts: Double, size: Int64)]] = [:]
    private var obsVol: [String: String] = [:]
    private var scanJob: ScanJob?
    private var scanQueue: [String] = []
    private var timer: Timer?
    private var started = false
    private let sessionStart = Date().timeIntervalSince1970

    var internalVolume: VolumeInfo? { volumes.first { $0.isInternal } }
    var trackMin: Int64 { Int64(Prefs.double("trackMinMB", 100) * Prefs.MB) }

    func start() {
        guard !started else { return }
        started = true
        fullDiskAccess = Self.checkFullDiskAccess()
        refreshVolumes(record: true)
        Watcher.shared.minSize = Int64(Prefs.double("watchMinMB", 50) * Prefs.MB)
        Watcher.shared.ignore = [Database.supportDir.path] + Prefs.excludes
        Watcher.shared.onBatch = { batch in Task { @MainActor in Monitor.shared.ingest(batch, source: "fsevents") } }
        restartWatcher()
        refreshLists()
        feed("DiskHound online · \(volumes.count) volume\(volumes.count == 1 ? "" : "s") · watching \(Watcher.shared.paths.count) root\(Watcher.shared.paths.count == 1 ? "" : "s")", 1)
        if !fullDiskAccess { feed("Full Disk Access not granted — some folders will be skipped", 2) }

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { n in
            let path = (n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path ?? "?"
            Task { @MainActor in Monitor.shared.volumeMounted(path) }
        }
        nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { n in
            let path = (n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path ?? "?"
            Task { @MainActor in Monitor.shared.volumeUnmounted(path) }
        }

        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            Task { @MainActor in Monitor.shared.onTick() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { Monitor.shared.scheduleInitialScans() }
    }

    private func onTick() {
        tick += 1
        watchedEvents = Watcher.shared.eventCount
        refreshVolumes(record: tick % 6 == 0)
        if tick % 2 == 0 { pollHot() }
        rebuildHot()
        if tick % 6 == 0 {
            refreshLists()
            checkScheduledScans()
            checkDailyReport()
            APIServer.shared.housekeeping()
        }
        if tick % 360 == 0 {
            Database.shared.prune(sampleDays: Prefs.int("sampleRetentionDays", 120))
            fullDiskAccess = Self.checkFullDiskAccess()
        }
    }

    // MARK: - Volumes

    private static let volKeys: [URLResourceKey] = [.volumeNameKey, .volumeUUIDStringKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                                     .volumeAvailableCapacityForImportantUsageKey, .volumeIsInternalKey, .volumeIsLocalKey,
                                                     .volumeIsReadOnlyKey, .volumeIsBrowsableKey, .volumeLocalizedFormatDescriptionKey,
                                                     .volumeIsRootFileSystemKey]

    func refreshVolumes(record: Bool) {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Self.volKeys, options: [.skipHiddenVolumes]) ?? []
        var out: [VolumeInfo] = []
        let now = Date().timeIntervalSince1970
        for u in urls {
            guard let r = try? u.resourceValues(forKeys: Set(Self.volKeys)) else { continue }
            let isRoot = r.volumeIsRootFileSystem ?? (u.path == "/")
            guard isRoot || ((r.volumeIsLocal ?? false) && (r.volumeIsBrowsable ?? true) && !(r.volumeIsReadOnly ?? false)) else { continue }
            let total = Int64(r.volumeTotalCapacity ?? 0)
            guard total >= 1_000_000_000 else { continue }
            let raw = Int64(r.volumeAvailableCapacity ?? 0)
            let important = r.volumeAvailableCapacityForImportantUsage ?? 0
            let free = important > 0 ? important : raw
            let id = isRoot ? "internal" : (r.volumeUUIDString ?? u.path)
            let name = isRoot ? (r.volumeName ?? "Macintosh HD") : u.lastPathComponent
            let prev = volumes.first { $0.id == id }
            var v = VolumeInfo(id: id, name: name, mount: u.path, fs: r.volumeLocalizedFormatDescription ?? "", total: total, free: free, rawFree: raw,
                               used: total - free, isInternal: isRoot, mounted: true, burnPerHour: prev?.burnPerHour ?? 0,
                               change24h: prev?.change24h ?? 0, change7d: prev?.change7d ?? 0, etaFullHours: prev?.etaFullHours,
                               lastScan: prev?.lastScan ?? (Database.shared.lastScan(vol: id)?.end ?? 0), scanning: scan.running && scan.volume == id)
            if record || prev == nil {
                Database.shared.recordVolumeSample(vol: id, ts: now, used: v.used, free: v.free, total: total)
                if prev == nil { Database.shared.upsertVolume(v) }
                computeTrends(&v, now: now)
            }
            out.append(v)
        }
        out.sort { ($0.isInternal ? 0 : 1, $0.name) < ($1.isInternal ? 0 : 1, $1.name) }
        volumes = out
        if record {
            lastSample = now
            for v in out { checkVolumeAlerts(v) }
        }
    }

    private func computeTrends(_ v: inout VolumeInfo, now: Double) {
        let db = Database.shared
        if let h = db.usedAt(vol: v.id, ts: now - 3600), now - h.ts >= 600 {
            v.burnPerHour = Double(v.used - h.used) / ((now - h.ts) / 3600)
        }
        if let d = db.usedAt(vol: v.id, ts: now - 86400) { v.change24h = v.used - d.used }
        if let w = db.usedAt(vol: v.id, ts: now - 7 * 86400) { v.change7d = v.used - w.used }
        // ETA: prefer the 24h trend (smoother) when it shows filling, else the hourly burn.
        let perHour = v.change24h > 0 ? Double(v.change24h) / 24 : v.burnPerHour
        v.etaFullHours = perHour > 1_000_000 ? Double(v.free) / perHour : nil
    }

    private func restartWatcher() {
        let roots = ["/"] + volumes.filter { !$0.isInternal }.map(\.mount)
        Watcher.shared.start(paths: roots)
    }

    private func volumeMounted(_ path: String) {
        refreshVolumes(record: true)
        restartWatcher()
        guard let v = volumes.first(where: { $0.mount == path }) else { return }
        let e = Database.shared.insertEvent(kind: "mount", severity: 0, title: "\(v.name) connected",
                                            detail: "\(Fmt.bytes(v.free)) free of \(Fmt.bytes(v.total)) · \(v.fs)", path: path, vol: v.id)
        recentEvents.insert(e, at: 0)
        feed("mounted \(v.name) · \(Fmt.bytes(v.free)) free", 1)
        if Prefs.bool("notifyMounts", true) { Notifier.shared.post(kind: "mount", title: e.title, body: e.detail, severity: 0, push: Prefs.bool("pushMounts", false)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            let m = Monitor.shared
            let last = Database.shared.lastScan(vol: v.id)?.end ?? 0
            if Prefs.bool("scanExternals", true), Date().timeIntervalSince1970 - last > 20 * 3600 { m.enqueueScan(v.id) }
        }
    }

    private func volumeUnmounted(_ path: String) {
        let gone = volumes.first { $0.mount == path }
        if scan.running, let gone, scan.volume == gone.id { scanJob?.cancel() }
        refreshVolumes(record: false)
        restartWatcher()
        guard let gone else { return }
        let e = Database.shared.insertEvent(kind: "unmount", severity: 0, title: "\(gone.name) ejected",
                                            detail: "Last seen with \(Fmt.bytes(gone.free)) free", path: path, vol: gone.id)
        recentEvents.insert(e, at: 0)
        feed("ejected \(gone.name)", 2)
    }

    // MARK: - Alerts

    private func checkVolumeAlerts(_ v: VolumeInfo) {
        let db = Database.shared
        let base = max(Prefs.double("lowFreeGB", 25) * Prefs.GB, Prefs.double("lowFreePct", 5) / 100 * Double(v.total))
        let tiers = [base, base / 2, base / 5]
        let level = tiers.filter { Double(v.free) < $0 }.count
        let key = "lowlvl.\(v.id)"
        let prev = Int(db.get(key) ?? "0") ?? 0
        if level > prev {
            let pct = v.freeFraction * 100
            let title = level >= 3 ? "\(v.name) is almost full" : level == 2 ? "\(v.name) critically low" : "\(v.name) running low"
            var body = "\(Fmt.bytes(v.free)) free (\(String(format: "%.1f", pct))%)"
            if let eta = v.etaFullHours { body += " · full in ~\(Fmt.eta(eta)) at current rate" }
            if let top = hot.first { body += " · fastest grower: \(top.name) \(Fmt.rate(top.rate))" }
            raise(kind: "lowspace", severity: level >= 2 ? 2 : 1, title: title, detail: body, path: v.mount, vol: v.id)
            db.set(key, "\(level)")
        } else if level == 0 && prev > 0 && Double(v.free) > base * 1.1 {
            raise(kind: "recovered", severity: 0, title: "\(v.name) has room again", detail: "\(Fmt.bytes(v.free)) free", path: v.mount, vol: v.id)
            db.set(key, "0")
        } else if level < prev && level > 0 {
            db.set(key, "\(level)")
        }

        // Burn-rate alarm: used grew by ≥ N GB in the last 15 minutes.
        let now = Date().timeIntervalSince1970
        if let q = db.usedAt(vol: v.id, ts: now - 900), now - q.ts >= 600 {
            let grew = v.used - q.used
            let limit = Int64(Prefs.double("burnAlertGB", 5) * Prefs.GB)
            if grew >= limit, now - (Double(db.get("burnAlert.\(v.id)") ?? "0") ?? 0) > 3600 {
                db.set("burnAlert.\(v.id)", "\(now)")
                var detail = "\(Fmt.signed(grew)) in \(Fmt.duration(now - q.ts)) · \(Fmt.bytes(v.free)) left"
                if let top = hot.first { detail += " · top: \(Fmt.shortPath(top.path)) \(Fmt.rate(top.rate))" }
                raise(kind: "burn", severity: 2, title: "\(v.name) is filling fast", detail: detail, path: hot.first?.path ?? v.mount, vol: v.id)
            }
        }
    }

    func raise(kind: String, severity: Int, title: String, detail: String, path: String, vol: String, push: Bool = true) {
        let e = Database.shared.insertEvent(kind: kind, severity: severity, title: title, detail: detail, path: path, vol: vol)
        recentEvents.insert(e, at: 0)
        if recentEvents.count > 200 { recentEvents.removeLast() }
        events24h += 1
        feed("\(title) — \(detail)", severity >= 2 ? 3 : 2)
        let enabled: Bool
        switch kind {
        case "balloon", "milestone": enabled = Prefs.bool("notifyGrowth", true)
        case "newfile", "hugedir": enabled = Prefs.bool("notifyNewFiles", true)
        case "lowspace", "recovered", "burn": enabled = Prefs.bool("notifyLowSpace", true)
        default: enabled = true
        }
        if enabled { Notifier.shared.post(kind: kind, title: title, body: detail, severity: severity, push: push) }
    }

    func feed(_ s: String, _ color: Int = 0) {
        liveFeed.insert((Date().timeIntervalSince1970, s, color), at: 0)
        if liveFeed.count > 120 { liveFeed.removeLast() }
    }

    // MARK: - Growth tracking

    func volumeFor(_ path: String) -> String {
        for v in volumes where !v.isInternal && (path == v.mount || path.hasPrefix(v.mount + "/")) { return v.id }
        return "internal"
    }

    func ingest(_ batch: [Watcher.Obs], source: String) {
        let now = Date().timeIntervalSince1970
        let db = Database.shared
        let balloonRate = Prefs.double("balloonMBperMin", 100) * Prefs.MB * 60     // bytes/hour
        let newFileMin = Int64(Prefs.double("newFileAlertGB", 2) * Prefs.GB)
        let milestones: [Int64] = [1, 2, 5, 10, 20, 50, 100, 200, 500].map { $0 * 1_000_000_000 }
        for o in batch {
            if o.removed {
                if obs[o.path] != nil || db.file(o.path) != nil {
                    let last = obs[o.path]?.last?.size ?? db.file(o.path)?.size ?? 0
                    if last >= trackMin { feed("removed \(Fmt.shortPath(o.path)) (\(Fmt.bytes(last)))", 1) }
                    obs.removeValue(forKey: o.path)
                    db.markGone(o.path)
                }
                continue
            }
            let vol = obsVol[o.path] ?? volumeFor(o.path)
            obsVol[o.path] = vol
            var series = obs[o.path] ?? []
            let prev = series.last?.size
            if prev == o.size && now - (series.last?.ts ?? 0) < 60 { continue }
            series.append((now, o.size))
            series.removeAll { now - $0.ts > 3 * 3600 }
            if series.count > 400 { series.removeFirst(series.count - 400) }
            obs[o.path] = series

            let isNew = db.observeFile(path: o.path, vol: vol, size: o.size, mtime: o.mtime, born: o.born,
                                       category: Classifier.category(path: o.path), ts: now)
            let baseline = prev ?? (isNew ? 0 : o.size)
            if let prev, o.size > prev { feed("\(Fmt.shortPath(o.path)) \(Fmt.signed(o.size - prev)) → \(Fmt.bytes(o.size))", 0) }
            else if isNew { feed("new \(Fmt.shortPath(o.path)) · \(Fmt.bytes(o.size))", 1) }

            // Milestone crossings
            if prev != nil, let m = milestones.last(where: { baseline < $0 && o.size >= $0 }) {
                raise(kind: "milestone", severity: m >= 10_000_000_000 ? 2 : 1, title: "\((o.path as NSString).lastPathComponent) passed \(Fmt.bytes(m))",
                      detail: "\(Fmt.shortPath(o.path)) is now \(Fmt.bytes(o.size))", path: o.path, vol: vol)
            }
            // New large file
            if o.size >= newFileMin, now - o.born < 86400, db.lastEvent(kind: "newfile", path: o.path) == 0 {
                raise(kind: "newfile", severity: 1, title: "New large file: \((o.path as NSString).lastPathComponent)",
                      detail: "\(Fmt.bytes(o.size)) · \(Fmt.shortPath((o.path as NSString).deletingLastPathComponent))", path: o.path, vol: vol)
            }
            // Ballooning: sustained growth over ≥ 2 minutes
            if let first = series.first(where: { now - $0.ts <= 600 }), now - first.ts >= 120 {
                let rate = Double(o.size - first.size) / ((now - first.ts) / 3600)
                if rate >= balloonRate, o.size - first.size >= 500_000_000, now - db.lastEvent(kind: "balloon", path: o.path) > 3600 {
                    raise(kind: "balloon", severity: 2, title: "\((o.path as NSString).lastPathComponent) is ballooning",
                          detail: "\(Fmt.rate(rate)) · now \(Fmt.bytes(o.size)) · \(Fmt.shortPath(o.path))", path: o.path, vol: vol)
                }
            }
        }
        rebuildHot()
    }

    private func pollHot() {
        let now = Date().timeIntervalSince1970
        let active = obs.filter { now - ($0.value.last?.ts ?? 0) < 2 * 3600 }.map(\.key)
        let top = topFiles.prefix(60).map(\.path)
        let paths = Array(Set(active + top))
        guard !paths.isEmpty else { return }
        Task.detached(priority: .utility) {
            let res = Watcher.restat(paths)
            await MainActor.run {
                let m = Monitor.shared
                let changed = res.filter { o in o.removed ? m.obs[o.path] != nil : (m.obs[o.path]?.last?.size ?? m.topFiles.first { $0.path == o.path }?.size) != o.size }
                if !changed.isEmpty { m.ingest(changed, source: "poll") }
            }
        }
    }

    private func rebuildHot() {
        let now = Date().timeIntervalSince1970
        var out: [FileEntry] = []
        for (p, s) in obs {
            guard let last = s.last, now - last.ts < 1800 else { continue }
            // Baseline: the last observation at least 15 min old, else the oldest we have.
            let base = s.last(where: { now - $0.ts >= 900 }) ?? s[0]
            let growth = last.size - base.size
            guard growth > 0 else { continue }
            let dt = max(last.ts - base.ts, 60)
            out.append(FileEntry(path: p, size: last.size, volume: obsVol[p] ?? "internal", firstSeen: 0, lastSeen: last.ts, mtime: last.ts,
                                 category: Classifier.category(path: p), growth: growth, rate: Double(growth) / (dt / 3600),
                                 spark: s.suffix(40).map { Double($0.size) }))
        }
        hot = Array(out.sorted { $0.rate > $1.rate }.prefix(40))
    }

    // MARK: - Lists from DB

    func refreshLists() {
        Task.detached(priority: .utility) {
            let db = Database.shared
            let now = Date().timeIntervalSince1970
            let top = db.topFiles(limit: 200)
            let newer = db.newFiles(since: now - 7 * 86400, limit: 100, minSize: Int64(Prefs.double("newFileListMB", 500) * Prefs.MB))
            let grow = db.growingFiles(since: now - 86400, limit: 50, minGrowth: 10_000_000)
            let cats = db.categories()
            let evs = db.events(since: now - 30 * 86400, limit: 200)
            let n = db.trackedCount()
            await MainActor.run {
                let m = Monitor.shared
                m.topFiles = top; m.newLarge = newer; m.growing24h = grow; m.categories = cats
                m.recentEvents = evs; m.trackedFiles = n
                m.events24h = evs.filter { now - $0.ts < 86400 }.count
            }
        }
    }

    // MARK: - Scanning

    private func scheduleInitialScans() {
        for v in volumes {
            if !v.isInternal && !Prefs.bool("scanExternals", true) { continue }
            let last = Database.shared.lastScan(vol: v.id)?.end ?? 0
            if Date().timeIntervalSince1970 - last > 20 * 3600 { enqueueScan(v.id) }
        }
    }

    private func checkScheduledScans() {
        let hour = Prefs.int("scanHour", 3)
        let now = Date()
        guard Calendar.current.component(.hour, from: now) >= hour else { return }
        let key = Fmt.dayKey(now)
        guard Database.shared.get("scanDay") != key else { return }
        Database.shared.set("scanDay", key)
        for v in volumes where v.isInternal || Prefs.bool("scanExternals", true) { enqueueScan(v.id) }
    }

    func enqueueScan(_ vol: String) {
        guard !Demo.on, !scanQueue.contains(vol), !(scan.running && scan.volume == vol) else { return }
        scanQueue.append(vol)
        scan.queued = scanQueue
        startNextScan()
    }

    func cancelScan() { scanJob?.cancel(); scanQueue.removeAll(); scan.queued = [] }

    private func startNextScan() {
        guard scanJob == nil, !scanQueue.isEmpty else { return }
        let id = scanQueue.removeFirst()
        scan.queued = scanQueue
        guard let v = volumes.first(where: { $0.id == id }) else { startNextScan(); return }
        let root = v.isInternal ? PathMap.dataRoot : v.mount
        let excludes = Prefs.excludes + [Database.supportDir.path]
        let job = ScanJob(root: root, trackMin: trackMin, excludes: excludes)
        scanJob = job
        scan = ScanState(running: true, volume: v.id, volumeName: v.name, files: 0, bytes: 0, current: root,
                         startedAt: Date().timeIntervalSince1970, fraction: 0, queued: scanQueue)
        if let i = volumes.firstIndex(where: { $0.id == id }) { volumes[i].scanning = true }
        feed("scan started · \(v.name) (\(Fmt.bytes(v.used)) used)", 1)
        let used = max(v.used, 1)
        let lastUI = Box(0.0)
        let thread = Thread {
            let r = job.run { p in
                // Throttle to 1 Hz: every scan field change re-renders whatever page is open.
                let now = Date().timeIntervalSince1970
                guard now - lastUI.value >= 1 else { return }
                lastUI.value = now
                Task { @MainActor in
                    let m = Monitor.shared
                    m.scan.files = p.files; m.scan.bytes = p.bytes; m.scan.current = p.current
                    m.scan.fraction = min(Double(p.bytes) / Double(used), 0.99)
                }
            }
            if !r.cancelled {
                Database.shared.applyScan(vol: v.id, start: r.start, end: r.end, files: r.files, dirs: r.dirs, categories: r.categories,
                                          totalFiles: r.totalFiles, totalBytes: r.totalBytes, errors: r.errors)
            }
            Task { @MainActor in Monitor.shared.scanFinished(v, r) }
        }
        thread.qualityOfService = .utility
        thread.stackSize = 8 << 20
        thread.start()
    }

    private func scanFinished(_ v: VolumeInfo, _ r: ScanJob.Result) {
        scanJob = nil
        scan.running = false
        scan.fraction = r.cancelled ? scan.fraction : 1
        if let i = volumes.firstIndex(where: { $0.id == v.id }) {
            volumes[i].scanning = false
            if !r.cancelled { volumes[i].lastScan = r.end }
        }
        if r.cancelled {
            feed("scan cancelled · \(v.name)", 2)
        } else {
            let dur = r.end - r.start
            Database.shared.insertEvent(kind: "scan", severity: 0, title: "Scanned \(v.name)",
                                        detail: "\(Fmt.count(r.totalFiles)) files · \(Fmt.bytes(r.totalBytes)) · \(r.files.count) large files · \(Fmt.duration(dur))\(r.errors > 0 ? " · \(r.errors) unreadable" : "")",
                                        path: v.mount, vol: v.id)
            feed("scan complete · \(v.name) · \(Fmt.count(r.totalFiles)) files in \(Fmt.duration(dur))", 1)
            for h in r.hugeDirs where Date().timeIntervalSince1970 - Database.shared.lastEvent(kind: "hugedir", path: h.path) > 7 * 86400 {
                raise(kind: "hugedir", severity: 1, title: "Huge folder: \(Fmt.count(h.files)) files",
                      detail: "\(Fmt.shortPath(h.path)) · \(Fmt.bytes(h.bytes)) · took \(Fmt.duration(h.seconds)) to read", path: h.path, vol: v.id)
            }
            refreshLists()
        }
        startNextScan()
    }

    // MARK: - Daily report

    struct Report { var title: String; var lines: [String]; var body: String }

    func buildReport() -> Report {
        let db = Database.shared
        let now = Date().timeIntervalSince1970
        var lines: [String] = []
        var short: [String] = []
        for v in volumes {
            let d = db.usedAt(vol: v.id, ts: now - 86400).map { v.used - $0.used } ?? 0
            let dir = d > 0 ? "used \(Fmt.bytes(d)) more" : d < 0 ? "freed \(Fmt.bytes(-d))" : "no change"
            lines.append("\(v.name): \(Fmt.bytes(v.free)) free of \(Fmt.bytes(v.total)) · \(dir) in 24h")
            short.append("\(v.name) \(Fmt.bytes(v.free)) free (\(Fmt.signed(-d)))")
        }
        let grow = db.growingFiles(since: now - 86400, limit: 3, minGrowth: 50_000_000)
        for g in grow { lines.append("↑ \(Fmt.shortPath(g.path)) \(Fmt.signed(g.growth)) → \(Fmt.bytes(g.size))") }
        let newer = db.newFiles(since: now - 86400, limit: 50, minSize: 500_000_000)
        if !newer.isEmpty { lines.append("\(newer.count) new file\(newer.count == 1 ? "" : "s") ≥ 500 MB, \(Fmt.bytes(newer.reduce(0) { $0 + $1.size })) total") }
        var body = short.joined(separator: " · ")
        if let g = grow.first { body += " · top grower \(g.name) \(Fmt.signed(g.growth))" }
        if !newer.isEmpty { body += " · \(newer.count) new big file\(newer.count == 1 ? "" : "s")" }
        return Report(title: "DiskHound daily report", lines: lines, body: body)
    }

    private func checkDailyReport() {
        guard Prefs.bool("dailyReport", true) else { return }
        let now = Date()
        guard Calendar.current.component(.hour, from: now) >= Prefs.int("dailyReportHour", 9) else { return }
        let key = Fmt.dayKey(now)
        guard Database.shared.get("dailySent") != key else { return }
        Database.shared.set("dailySent", key)
        let r = buildReport()
        let e = Database.shared.insertEvent(kind: "daily", severity: 0, title: r.title, detail: r.lines.joined(separator: "\n"))
        recentEvents.insert(e, at: 0)
        Notifier.shared.post(kind: "daily", title: r.title, body: r.body, severity: 0, push: true)
    }

    func sendReportNow() {
        let r = buildReport()
        let e = Database.shared.insertEvent(kind: "daily", severity: 0, title: r.title, detail: r.lines.joined(separator: "\n"))
        recentEvents.insert(e, at: 0)
        Notifier.shared.post(kind: "daily", title: r.title, body: r.body, severity: 0, push: true)
    }

    // MARK: - Actions

    func trash(_ path: String) async -> Bool {
        guard !Demo.on else { return false }
        let url = URL(fileURLWithPath: path)
        let size = Database.shared.file(path)?.size ?? 0
        do {
            try await NSWorkspace.shared.recycle([url])
            Database.shared.markGone(path)
            obs.removeValue(forKey: path)
            topFiles.removeAll { $0.path == path }
            hot.removeAll { $0.path == path }
            newLarge.removeAll { $0.path == path }
            Database.shared.insertEvent(kind: "trash", severity: 0, title: "Moved to Trash", detail: "\(Fmt.shortPath(path)) · \(Fmt.bytes(size))", path: path)
            feed("trashed \(Fmt.shortPath(path)) · \(Fmt.bytes(size))", 1)
            return true
        } catch {
            feed("trash failed: \(error.localizedDescription)", 3)
            return false
        }
    }

    static func checkFullDiskAccess() -> Bool {
        let probe = NSHomeDirectory() + "/Library/Safari"
        return (try? FileManager.default.contentsOfDirectory(atPath: probe)) != nil
    }

    // MARK: - Snapshot for API / iOS

    func snapshot() -> LiveSnapshot {
        LiveSnapshot(ts: Date().timeIntervalSince1970, hostName: Host.current().localizedName ?? "Mac", volumes: volumes, scan: scan,
                     hot: Array(hot.prefix(15)), newLarge: Array(newLarge.prefix(15)), topFiles: Array(topFiles.prefix(15)),
                     categories: categories, recentEvents: Array(recentEvents.prefix(20)), events24h: events24h,
                     watchedEvents: watchedEvents, trackedFiles: trackedFiles)
    }
}

final class Box<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }
