import Foundation
import Network

/// Localhost-only HTTP API for agents (Claude Code sessions, scripts, other apps).
/// Bound to 127.0.0.1:47970; every request carries the bearer token from
/// ~/.config/diskhound/token (0600). Read-mostly: agents can query everything the
/// app tracks, start/cancel scans, build the report and log their own events.
/// Nothing here deletes or moves files — trashing stays a human action in the UI.
@MainActor
@Observable
final class AgentAPI {
    static let shared = AgentAPI()
    static let port: UInt16 = 47970

    private var listener: NWListener?
    private(set) var token = ""
    private(set) var requests = 0
    private(set) var lastAgent = "—"
    private(set) var lastAt: Double = 0
    private(set) var running = false

    static var tokenURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/diskhound", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent("token")
    }

    func start() {
        guard listener == nil else { return }
        token = (try? String(contentsOf: Self.tokenURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if token.count < 32 {
            token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
            try? token.write(to: Self.tokenURL, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.tokenURL.path)
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in self?.handle(c) }
            l.stateUpdateHandler = { s in
                Task { @MainActor in
                    switch s {
                    case .ready: AgentAPI.shared.running = true
                    case .failed(let e): AgentAPI.shared.running = false; NSLog("[DiskHound] agent API failed \(e)")
                    default: break
                    }
                }
            }
            listener = l
            l.start(queue: .global(qos: .utility))
            NSLog("[DiskHound] agent API on 127.0.0.1:\(Self.port)")
        } catch {
            NSLog("[DiskHound] agent API could not bind: \(error)")
        }
    }

    // MARK: - HTTP plumbing

    nonisolated private func handle(_ c: NWConnection) {
        c.start(queue: .global(qos: .utility))
        receive(c, Data())
    }

    nonisolated private func receive(_ c: NWConnection, _ acc: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, err in
            var buf = acc
            if let data { buf.append(data) }
            if err != nil { c.cancel(); return }
            guard let sep = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if done || buf.count > 1_000_000 { c.cancel() } else { self.receive(c, buf) }
                return
            }
            let head = String(data: buf[..<sep.lowerBound], encoding: .utf8) ?? ""
            let lines = head.components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for l in lines.dropFirst() {
                if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) }
            }
            let len = Int(headers["content-length"] ?? "0") ?? 0
            let body = buf[sep.upperBound...]
            if body.count < len && !done { self.receive(c, buf); return }
            let rl = lines.first?.split(separator: " ") ?? []
            let method = rl.first.map(String.init) ?? "GET"
            let target = rl.count > 1 ? String(rl[1]) : "/"
            let bodyData = Data(body.prefix(len))
            Task { @MainActor in
                let (status, payload) = await self.route(method: method, target: target, headers: headers, body: bodyData)
                let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "Error"
                let resp = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                var out = Data(resp.utf8); out.append(payload)
                c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
            }
        }
    }

    private var pretty = false
    private func json(_ v: some Encodable) -> (Int, Data) {
        let enc = JSONEncoder()
        enc.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.withoutEscapingSlashes]
        return (200, (try? enc.encode(v)) ?? Data("{}".utf8))
    }
    private func err(_ code: Int, _ msg: String) -> (Int, Data) {
        (code, (try? JSONEncoder().encode(["error": msg])) ?? Data())
    }
    private func bg<T: Encodable & Sendable>(_ work: @escaping @Sendable () -> T) async -> (Int, Data) {
        json(await Task.detached(priority: .userInitiated) { work() }.value)
    }

    // MARK: - Routes

    private func route(method: String, target: String, headers: [String: String], body: Data) async -> (Int, Data) {
        let comps = URLComponents(string: "http://x" + target)
        let path = comps?.path ?? "/"
        let q = Dictionary((comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        pretty = q["pretty"] == "1" || q["pretty"] == "true"

        if path == "/v1/health" {
            return json(["ok": "diskhound", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"])
        }
        let auth = headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "") ?? q["token"] ?? ""
        guard auth == token else { return err(401, "missing or wrong bearer token — read ~/.config/diskhound/token") }
        requests += 1
        lastAgent = headers["x-agent"] ?? headers["user-agent"] ?? "agent"
        lastAt = Date().timeIntervalSince1970

        let m = Monitor.shared
        let now = Date().timeIntervalSince1970
        let bodyJSON = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let vol = q["vol"].flatMap { $0.isEmpty ? nil : resolveVolume($0) }
        func int(_ k: String, _ d: Int) -> Int { Int(q[k] ?? "") ?? d }
        func dbl(_ k: String, _ d: Double) -> Double { Double(q[k] ?? "") ?? d }

        switch (method, path) {
        case ("GET", "/v1/help"):
            return json(Self.catalog)

        case ("GET", "/v1/summary"):
            return json(summary())

        case ("GET", "/v1/volumes"):
            return json(m.volumes)

        case ("GET", "/v1/volumes/history"):
            guard let v = vol ?? m.internalVolume?.id else { return err(400, "vol required") }
            let hours = dbl("hours", 168), buckets = int("buckets", 200)
            return await bg { Database.shared.volumeSeries(vol: v, from: now - hours * 3600, to: now, buckets: buckets) }

        case ("GET", "/v1/daily"):
            let days = int("days", 30)
            return await bg { Database.shared.days(vol: vol, count: days) }

        case ("GET", "/v1/files/top"):
            let cat = q["category"].flatMap { $0.isEmpty ? nil : $0 }
            let search = q["q"] ?? "", minSize = Int64(dbl("min_mb", 0) * 1e6), limit = min(int("limit", 50), 1000)
            return await bg { Database.shared.topFiles(vol: vol, category: cat, search: search, minSize: minSize, limit: limit) }

        case ("GET", "/v1/files/growing"):
            let hours = dbl("hours", 24), limit = min(int("limit", 50), 500), minGrowth = Int64(dbl("min_mb", 1) * 1e6)
            return await bg { Database.shared.growingFiles(vol: vol, since: now - hours * 3600, limit: limit, minGrowth: minGrowth) }

        case ("GET", "/v1/files/new"):
            let days = dbl("days", 7), minSize = Int64(dbl("min_mb", 100) * 1e6), limit = min(int("limit", 100), 1000)
            return await bg { Database.shared.newFiles(since: now - days * 86400, limit: limit, minSize: minSize) }

        case ("GET", "/v1/files/hot"):
            return json(m.hot)

        case ("GET", "/v1/files/info"):
            guard let p = q["path"], !p.isEmpty else { return err(400, "path required") }
            let canon = PathMap.canonical(p)
            return await bg {
                FileInfo(file: Database.shared.file(canon),
                         history: Database.shared.fileHistory(canon).map { SizePoint(ts: $0.ts, size: $0.size) })
            }

        case ("GET", "/v1/folders"):
            let p = q["path"].map { PathMap.canonical($0) } ?? ""
            let v = vol ?? volumeFor(path: p)
            let days = int("growth_days", 7)
            return await bg { Self.folderListing(vol: v, path: p, growthDays: days) }

        case ("GET", "/v1/folders/top"):
            let sort = q["sort"] ?? "direct", search = q["q"] ?? "", limit = min(int("limit", 50), 1000), minDepth = int("min_depth", 1)
            return await bg { Database.shared.topFolders(vol: vol, search: search, sort: sort, minDepth: minDepth, limit: limit) }

        case ("GET", "/v1/folders/growing"):
            let days = int("days", 7), limit = min(int("limit", 40), 500)
            return await bg { Database.shared.growingDirs(vol: vol, days: days, limit: limit) }

        case ("GET", "/v1/categories"):
            return await bg { Database.shared.categories(vol: vol) }

        case ("GET", "/v1/events"):
            let days = dbl("days", 7), kind = q["kind"].flatMap { $0.isEmpty ? nil : $0 }, limit = min(int("limit", 200), 2000)
            return await bg { Database.shared.events(since: now - days * 86400, kind: kind, limit: limit) }

        case ("POST", "/v1/events"):
            guard let title = bodyJSON["title"] as? String, !title.isEmpty else { return err(400, "title required") }
            let detail = bodyJSON["detail"] as? String ?? ""
            let severity = min(max(bodyJSON["severity"] as? Int ?? 0, 0), 2)
            let notify = bodyJSON["notify"] as? Bool ?? false
            let e = Database.shared.insertEvent(kind: "agent", severity: severity, title: title, detail: detail,
                                                path: bodyJSON["path"] as? String ?? "", vol: vol ?? "")
            m.recentEvents.insert(e, at: 0)
            m.feed("agent \(lastAgent): \(title)", severity >= 2 ? 3 : 1)
            if notify { Notifier.shared.post(kind: "agent", title: title, body: detail, severity: severity, push: true) }
            return json(e)

        case ("GET", "/v1/scan"):
            return json(m.scan)

        case ("POST", "/v1/scan"):
            let ids = vol.map { [$0] } ?? m.volumes.map(\.id)
            for id in ids { m.enqueueScan(id) }
            return json(ScanAck(queued: ids, scan: m.scan))

        case ("POST", "/v1/scan/cancel"):
            m.cancelScan()
            return json(m.scan)

        case ("GET", "/v1/report"):
            let r = m.buildReport()
            return json(ReportOut(title: r.title, body: r.body, lines: r.lines, sent: false))

        case ("POST", "/v1/report"):
            let r = m.buildReport()
            let send = bodyJSON["send"] as? Bool ?? true
            if send { m.sendReportNow() }
            return json(ReportOut(title: r.title, body: r.body, lines: r.lines, sent: send))

        default:
            if Self.catalog.contains(where: { $0.path == path }) { return err(405, "\(method) not allowed on \(path) — see /v1/help") }
            return err(404, "no route \(method) \(path) — see /v1/help")
        }
    }

    /// Accepts a volume id, name ("External 1"), or mount path.
    private func resolveVolume(_ s: String) -> String {
        let m = Monitor.shared
        if let v = m.volumes.first(where: { $0.id == s || $0.name.caseInsensitiveCompare(s) == .orderedSame || $0.mount == s }) { return v.id }
        if s.lowercased() == "internal" || s == "/" { return "internal" }
        return s
    }

    private func volumeFor(path: String) -> String {
        for v in Monitor.shared.volumes where !v.isInternal && (path == v.mount || path.hasPrefix(v.mount + "/")) { return v.id }
        return "internal"
    }

    nonisolated private static func folderListing(vol: String, path: String, growthDays: Int) -> FolderListing {
        let db = Database.shared
        guard let root = db.dirRoot(vol: vol) else {
            return FolderListing(volume: vol, requested: path, folder: nil, children: [], filesAndSmallFolders: 0, note: "volume has not been scanned yet")
        }
        // Deep folders under 20 MB aren't stored: walk up to the nearest recorded ancestor.
        var p = path.isEmpty ? root.path : path
        var found = db.dirSize(vol: vol, path: p)
        while found == nil && p != "/" && !p.isEmpty && p != root.path {
            p = (p as NSString).deletingLastPathComponent
            found = db.dirSize(vol: vol, path: p)
        }
        let folder = found ?? root
        let kids = db.dirChildren(vol: vol, parent: folder.path, growthDays: growthDays)
        let rest = max(folder.size - kids.reduce(0) { $0 + $1.size }, 0)
        let note = folder.path == (path.isEmpty ? root.path : path) ? "" : "requested folder is below the recorded detail; showing nearest recorded ancestor"
        return FolderListing(volume: vol, requested: path, folder: folder, children: kids, filesAndSmallFolders: rest, note: note)
    }

    private func summary() -> AgentSummary {
        let m = Monitor.shared
        var lines: [String] = []
        for v in m.volumes {
            var l = "\(v.name) (\(v.fs)): \(Fmt.bytes(v.free)) free of \(Fmt.bytes(v.total)) (\(String(format: "%.1f", v.usedFraction * 100))% used); 24h \(Fmt.signed(v.change24h)), 7d \(Fmt.signed(v.change7d)), now \(Fmt.rate(v.burnPerHour))"
            if let eta = v.etaFullHours, eta < 24 * 365 * 3 { l += ", full in ~\(Fmt.eta(eta)) at current trend" }
            else if v.burnPerHour <= 0 && v.change24h <= 0 { l += ", not filling" }
            lines.append(l)
        }
        if m.scan.running {
            lines.append("Scan running on \(m.scan.volumeName): \(Fmt.count(m.scan.files)) files, \(Fmt.bytes(m.scan.bytes)) so far, at \(Fmt.shortPath(m.scan.current))")
        }
        for f in m.hot.prefix(5) { lines.append("Growing now: \(Fmt.shortPath(f.path)) \(Fmt.bytes(f.size)) (\(Fmt.signed(f.growth)), \(Fmt.rate(f.rate)))") }
        for f in m.growing24h.prefix(5) { lines.append("Grew in 24h: \(Fmt.shortPath(f.path)) \(Fmt.signed(f.growth)) → \(Fmt.bytes(f.size))") }
        for f in m.newLarge.prefix(5) { lines.append("New large file: \(Fmt.shortPath(f.path)) \(Fmt.bytes(f.size)), created \(Fmt.ago(f.firstSeen))") }
        for f in m.topFiles.prefix(5) { lines.append("Largest: \(Fmt.shortPath(f.path)) \(Fmt.bytes(f.size))") }
        let alerts = m.recentEvents.filter { $0.severity >= 1 && Date().timeIntervalSince1970 - $0.ts < 86400 }
        for e in alerts.prefix(5) { lines.append("Alert (\(Fmt.ago(e.ts))): \(e.title) — \(e.detail.components(separatedBy: "\n").first ?? "")") }
        if !m.fullDiskAccess { lines.append("Note: Full Disk Access not granted, so protected folders are skipped and totals run low.") }
        return AgentSummary(generatedAt: ISO8601DateFormatter().string(from: Date()), text: lines.joined(separator: "\n"),
                            volumes: m.volumes, scan: m.scan, hot: Array(m.hot.prefix(10)), growing24h: Array(m.growing24h.prefix(10)),
                            newLarge: Array(m.newLarge.prefix(10)), topFiles: Array(m.topFiles.prefix(10)), categories: m.categories,
                            alerts24h: alerts, trackedFiles: m.trackedFiles, fullDiskAccess: m.fullDiskAccess)
    }

    // MARK: - Catalog (served at /v1/help, mirrored in API.md)

    struct Endpoint: Codable { var method: String; var path: String; var params: String; var returns: String }
    static let catalog: [Endpoint] = [
        .init(method: "GET", path: "/v1/health", params: "none (no auth)", returns: "liveness"),
        .init(method: "GET", path: "/v1/help", params: "", returns: "this catalog"),
        .init(method: "GET", path: "/v1/summary", params: "", returns: "plain-language `text` briefing + volumes, scan, hot/growing/new/top files, categories, alerts in last 24h"),
        .init(method: "GET", path: "/v1/volumes", params: "", returns: "[VolumeInfo] with free/used/total bytes, burnPerHour, change24h/7d, etaFullHours, lastScan"),
        .init(method: "GET", path: "/v1/volumes/history", params: "vol (id|name|mount, default internal), hours=168, buckets=200", returns: "[VolumePoint{ts,used,free}]"),
        .init(method: "GET", path: "/v1/daily", params: "vol?, days=30", returns: "[DayStat{day,startUsed,endUsed,minFree,maxFree,total}] — per-day storage use"),
        .init(method: "GET", path: "/v1/files/top", params: "vol?, category?, q (path substring)?, min_mb=0, limit=50", returns: "largest tracked files [FileEntry]"),
        .init(method: "GET", path: "/v1/files/growing", params: "vol?, hours=24, min_mb=1, limit=50", returns: "files that grew most in the window, with growth bytes + rate bytes/hour"),
        .init(method: "GET", path: "/v1/files/new", params: "days=7, min_mb=100, limit=100", returns: "files created in the window (firstSeen = birth time)"),
        .init(method: "GET", path: "/v1/files/hot", params: "", returns: "files growing in the last 30 min (live FSEvents), with size sparkline"),
        .init(method: "GET", path: "/v1/files/info", params: "path (required)", returns: "{file, history:[{ts,size}]} for one tracked file"),
        .init(method: "GET", path: "/v1/folders", params: "path? (default volume root), vol?, growth_days=7", returns: "folder size + children sorted by size, each with growth over growth_days"),
        .init(method: "GET", path: "/v1/folders/top", params: "sort=direct|size|files, q (path substring)?, vol?, min_depth=1, limit=50", returns: "folders ranked by bytes held directly (finds folders of millions of small files), total size, or file count"),
        .init(method: "GET", path: "/v1/folders/growing", params: "vol?, days=7, limit=40", returns: "folders (depth ≤ 3) that grew most between scans"),
        .init(method: "GET", path: "/v1/categories", params: "vol?", returns: "[CategoryStat{name,bytes,files}] from the latest scans"),
        .init(method: "GET", path: "/v1/events", params: "days=7, kind?, limit=200", returns: "alerts + history (kinds: lowspace, burn, balloon, milestone, newfile, hugedir, daily, scan, mount, unmount, trash, agent)"),
        .init(method: "POST", path: "/v1/events", params: "JSON {title, detail?, severity 0-2?, path?, notify?: bool} (+ ?vol=)", returns: "log an agent finding into DiskHound's timeline; notify=true also banners the Mac + pushes the iPhone"),
        .init(method: "GET", path: "/v1/scan", params: "", returns: "ScanState (running, volume, files, bytes, current path, queued)"),
        .init(method: "POST", path: "/v1/scan", params: "?vol= (omit for all volumes)", returns: "queues a full rescan"),
        .init(method: "POST", path: "/v1/scan/cancel", params: "", returns: "stops the running scan and clears the queue"),
        .init(method: "GET", path: "/v1/report", params: "", returns: "the daily report text (not sent)"),
        .init(method: "POST", path: "/v1/report", params: "JSON {send?: bool = true}", returns: "builds the daily report and sends it as Mac banner + iPhone push"),
    ]
}

struct SizePoint: Codable, Sendable { var ts: Double; var size: Int64 }
struct FileInfo: Codable, Sendable { var file: FileEntry?; var history: [SizePoint] }
struct FolderListing: Codable, Sendable { var volume: String; var requested: String; var folder: DirEntry?; var children: [DirEntry]; var filesAndSmallFolders: Int64; var note: String }
struct ScanAck: Codable { var queued: [String]; var scan: ScanState }
struct ReportOut: Codable { var title: String; var body: String; var lines: [String]; var sent: Bool }
struct AgentSummary: Codable {
    var generatedAt: String; var text: String
    var volumes: [VolumeInfo]; var scan: ScanState
    var hot: [FileEntry]; var growing24h: [FileEntry]; var newLarge: [FileEntry]; var topFiles: [FileEntry]
    var categories: [CategoryStat]; var alerts24h: [StorageEvent]
    var trackedFiles: Int; var fullDiskAccess: Bool
}
