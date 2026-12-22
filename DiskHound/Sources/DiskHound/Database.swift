import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite history store. WAL mode, one serial queue.
final class Database: @unchecked Sendable {
    static let shared = Database()

    private var db: OpaquePointer?
    private let q = DispatchQueue(label: "diskhound.db")
    let url: URL

    static var supportDir: URL {
        let u = Demo.on ? Demo.dir : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DiskHound", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private init() {
        url = Self.supportDir.appendingPathComponent("history.sqlite")
        q.sync {
            if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
                NSLog("[DiskHound] sqlite open failed")
            }
            exec("PRAGMA journal_mode=WAL;")
            exec("PRAGMA synchronous=NORMAL;")
            exec("PRAGMA busy_timeout=5000;")
            exec("""
            CREATE TABLE IF NOT EXISTS volumes(id TEXT PRIMARY KEY, name TEXT, mount TEXT, fs TEXT, total INTEGER, internal INTEGER, last_seen REAL);
            CREATE TABLE IF NOT EXISTS vsamples(vol TEXT, ts REAL, used INTEGER, free INTEGER, PRIMARY KEY(vol, ts)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS daily(day TEXT, vol TEXT, start_used INTEGER, end_used INTEGER, min_free INTEGER, max_free INTEGER, total INTEGER, PRIMARY KEY(day, vol));
            CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, vol TEXT, size INTEGER, born REAL, first_seen REAL, last_seen REAL, mtime REAL, category TEXT, gone INTEGER DEFAULT 0, scan_seen REAL DEFAULT 0);
            CREATE INDEX IF NOT EXISTS files_size ON files(gone, size);
            CREATE INDEX IF NOT EXISTS files_born ON files(born);
            CREATE TABLE IF NOT EXISTS fsamples(path TEXT, ts REAL, size INTEGER);
            CREATE INDEX IF NOT EXISTS fsamples_path ON fsamples(path, ts);
            CREATE TABLE IF NOT EXISTS dirs(vol TEXT, path TEXT, parent TEXT, size INTEGER, files INTEGER, depth INTEGER, PRIMARY KEY(vol, path));
            CREATE INDEX IF NOT EXISTS dirs_parent ON dirs(vol, parent);
            CREATE TABLE IF NOT EXISTS dir_hist(day TEXT, vol TEXT, path TEXT, size INTEGER, PRIMARY KEY(day, vol, path));
            CREATE TABLE IF NOT EXISTS categories(vol TEXT, name TEXT, bytes INTEGER, files INTEGER, PRIMARY KEY(vol, name));
            CREATE TABLE IF NOT EXISTS scans(id INTEGER PRIMARY KEY AUTOINCREMENT, vol TEXT, start REAL, end REAL, files INTEGER, bytes INTEGER, errors INTEGER);
            CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, kind TEXT, severity INTEGER, title TEXT, detail TEXT, path TEXT, vol TEXT);
            CREATE INDEX IF NOT EXISTS events_ts ON events(ts);
            CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY, v TEXT);
            """)
        }
    }

    // MARK: low level

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK, let err { NSLog("[DiskHound] sql error: \(String(cString: err))"); sqlite3_free(err) }
        return rc == SQLITE_OK
    }

    private func bind(_ st: OpaquePointer?, _ i: Int32, _ v: Any?) {
        switch v {
        case nil: sqlite3_bind_null(st, i)
        case let d as Double: sqlite3_bind_double(st, i, d)
        case let n as Int: sqlite3_bind_int64(st, i, Int64(n))
        case let n as Int64: sqlite3_bind_int64(st, i, n)
        case let b as Bool: sqlite3_bind_int64(st, i, b ? 1 : 0)
        case let s as String: sqlite3_bind_text(st, i, s, -1, SQLITE_TRANSIENT)
        default: sqlite3_bind_null(st, i)
        }
    }

    private func run(_ sql: String, _ args: [Any?] = []) {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
            NSLog("[DiskHound] prepare failed: \(String(cString: sqlite3_errmsg(db))) — \(sql)"); return
        }
        for (i, a) in args.enumerated() { bind(st, Int32(i + 1), a) }
        sqlite3_step(st)
        sqlite3_finalize(st)
    }

    /// Prepared statement reused across many rows (bulk scan writes).
    private func bulk(_ sql: String, _ rows: [[Any?]]) {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
            NSLog("[DiskHound] prepare failed: \(String(cString: sqlite3_errmsg(db))) — \(sql)"); return
        }
        for r in rows {
            for (i, a) in r.enumerated() { bind(st, Int32(i + 1), a) }
            sqlite3_step(st)
            sqlite3_reset(st)
            sqlite3_clear_bindings(st)
        }
        sqlite3_finalize(st)
    }

    private func query(_ sql: String, _ args: [Any?] = [], _ row: (OpaquePointer) -> Void) {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else {
            NSLog("[DiskHound] prepare failed: \(String(cString: sqlite3_errmsg(db))) — \(sql)"); return
        }
        for (i, a) in args.enumerated() { bind(st, Int32(i + 1), a) }
        while sqlite3_step(st) == SQLITE_ROW { row(st) }
        sqlite3_finalize(st)
    }

    private func dbl(_ st: OpaquePointer, _ i: Int32) -> Double? {
        sqlite3_column_type(st, i) == SQLITE_NULL ? nil : sqlite3_column_double(st, i)
    }
    private func i64(_ st: OpaquePointer, _ i: Int32) -> Int64 { sqlite3_column_int64(st, i) }
    private func str(_ st: OpaquePointer, _ i: Int32) -> String {
        guard let c = sqlite3_column_text(st, i) else { return "" }
        return String(cString: c)
    }

    // MARK: volumes

    func upsertVolume(_ v: VolumeInfo) {
        q.async {
            self.run("INSERT OR REPLACE INTO volumes VALUES(?,?,?,?,?,?,?)",
                     [v.id, v.name, v.mount, v.fs, v.total, v.isInternal, Date().timeIntervalSince1970])
        }
    }

    struct KnownVolume { var id: String; var name: String; var mount: String; var fs: String; var total: Int64; var isInternal: Bool; var lastSeen: Double }

    func knownVolumes() -> [KnownVolume] {
        q.sync {
            var out: [KnownVolume] = []
            query("SELECT id,name,mount,fs,total,internal,last_seen FROM volumes ORDER BY internal DESC, name") { st in
                out.append(KnownVolume(id: str(st, 0), name: str(st, 1), mount: str(st, 2), fs: str(st, 3), total: i64(st, 4),
                                       isInternal: sqlite3_column_int(st, 5) == 1, lastSeen: dbl(st, 6) ?? 0))
            }
            return out
        }
    }

    func recordVolumeSample(vol: String, ts: Double, used: Int64, free: Int64, total: Int64) {
        let day = Fmt.dayKey(Date(timeIntervalSince1970: ts))
        q.async {
            self.run("INSERT OR REPLACE INTO vsamples VALUES(?,?,?,?)", [vol, ts, used, free])
            self.run("""
            INSERT INTO daily VALUES(?,?,?,?,?,?,?)
            ON CONFLICT(day, vol) DO UPDATE SET end_used=excluded.end_used, min_free=MIN(min_free, excluded.min_free),
              max_free=MAX(max_free, excluded.max_free), total=excluded.total
            """, [day, vol, used, used, free, free, total])
        }
    }

    func volumeSeries(vol: String, from: Double, to: Double, buckets: Int = 240) -> [VolumePoint] {
        q.sync {
            var out: [VolumePoint] = []
            // Size buckets to the data we actually have, so a young history still draws a line.
            var first = from
            query("SELECT MIN(ts) FROM vsamples WHERE vol=? AND ts>=?", [vol, from]) { st in first = max(from, dbl(st, 0) ?? from) }
            let bucket = max((to - first) / Double(max(buckets, 1)), 60)
            query("""
            SELECT CAST(ts/? AS INTEGER)*? AS b, AVG(used), AVG(free) FROM vsamples
            WHERE vol=? AND ts BETWEEN ? AND ? GROUP BY b ORDER BY b
            """, [bucket, bucket, vol, from, to]) { st in
                out.append(VolumePoint(ts: sqlite3_column_double(st, 0), volume: vol, used: Int64(sqlite3_column_double(st, 1)),
                                       free: Int64(sqlite3_column_double(st, 2))))
            }
            return out
        }
    }

    /// Used bytes at (or just before) `ts`; falls back to the earliest sample after it.
    func usedAt(vol: String, ts: Double) -> (ts: Double, used: Int64)? {
        q.sync {
            var r: (Double, Int64)?
            query("SELECT ts, used FROM vsamples WHERE vol=? AND ts<=? ORDER BY ts DESC LIMIT 1", [vol, ts]) { st in r = (sqlite3_column_double(st, 0), i64(st, 1)) }
            if r == nil {
                query("SELECT ts, used FROM vsamples WHERE vol=? AND ts>? ORDER BY ts LIMIT 1", [vol, ts]) { st in r = (sqlite3_column_double(st, 0), i64(st, 1)) }
            }
            return r.map { (ts: $0.0, used: $0.1) }
        }
    }

    func days(vol: String? = nil, count: Int = 30) -> [DayStat] {
        q.sync {
            var out: [DayStat] = []
            let since = Fmt.dayKey(Date().addingTimeInterval(-Double(count) * 86400))
            var sql = """
            SELECT d.day, d.vol, COALESCE(v.name, d.vol), d.start_used, d.end_used, d.min_free, d.max_free, d.total
            FROM daily d LEFT JOIN volumes v ON v.id = d.vol WHERE d.day > ?
            """
            var args: [Any?] = [since]
            if let vol { sql += " AND d.vol=?"; args.append(vol) }
            sql += " ORDER BY d.day DESC, v.internal DESC"
            query(sql, args) { st in
                out.append(DayStat(day: str(st, 0), volume: str(st, 1), volumeName: str(st, 2), startUsed: i64(st, 3), endUsed: i64(st, 4),
                                   minFree: i64(st, 5), maxFree: i64(st, 6), total: i64(st, 7)))
            }
            return out
        }
    }

    // MARK: scans

    struct ScannedFile { var path: String; var size: Int64; var mtime: Double; var born: Double; var category: String }
    struct ScannedDir { var path: String; var parent: String; var size: Int64; var files: Int; var depth: Int }

    /// Replace the volume's folder tree + categories with a fresh scan and
    /// merge its large files into the tracked set.
    func applyScan(vol: String, start: Double, end: Double, files: [ScannedFile], dirs: [ScannedDir],
                   categories: [String: (Int64, Int)], totalFiles: Int, totalBytes: Int64, errors: Int) {
        q.sync {
            let day = Fmt.dayKey(Date(timeIntervalSince1970: end))
            exec("BEGIN")
            run("DELETE FROM dirs WHERE vol=?", [vol])
            bulk("INSERT OR REPLACE INTO dirs VALUES(?,?,?,?,?,?)", dirs.map { [vol, $0.path, $0.parent, $0.size, $0.files, $0.depth] })
            bulk("INSERT OR REPLACE INTO dir_hist VALUES(?,?,?,?)", dirs.filter { $0.depth <= 3 }.map { [day, vol, $0.path, $0.size] })
            run("DELETE FROM categories WHERE vol=?", [vol])
            bulk("INSERT INTO categories VALUES(?,?,?,?)", categories.map { [vol, $0.key, $0.value.0, $0.value.1] })

            var prev: [String: Int64] = [:]
            query("SELECT path, size FROM files WHERE vol=? AND gone=0", [vol]) { st in prev[str(st, 0)] = i64(st, 1) }
            bulk("""
            INSERT INTO files(path,vol,size,born,first_seen,last_seen,mtime,category,gone,scan_seen) VALUES(?,?,?,?,?,?,?,?,0,?)
            ON CONFLICT(path) DO UPDATE SET vol=excluded.vol, size=excluded.size, last_seen=excluded.last_seen, mtime=excluded.mtime,
              category=excluded.category, gone=0, scan_seen=excluded.scan_seen, born=excluded.born
            """, files.map { [$0.path, vol, $0.size, $0.born, end, end, $0.mtime, $0.category, end] })
            bulk("INSERT INTO fsamples VALUES(?,?,?)", files.filter { prev[$0.path] != $0.size }.map { [$0.path, end, $0.size] })
            run("UPDATE files SET gone=1 WHERE vol=? AND gone=0 AND scan_seen < ? AND last_seen < ?", [vol, start, start])
            run("INSERT INTO scans(vol,start,end,files,bytes,errors) VALUES(?,?,?,?,?,?)", [vol, start, end, totalFiles, totalBytes, errors])
            exec("COMMIT")
        }
    }

    func lastScan(vol: String) -> (end: Double, files: Int, bytes: Int64, duration: Double)? {
        q.sync {
            var r: (Double, Int, Int64, Double)?
            query("SELECT end, files, bytes, end-start FROM scans WHERE vol=? ORDER BY end DESC LIMIT 1", [vol]) { st in
                r = (sqlite3_column_double(st, 0), Int(sqlite3_column_int64(st, 1)), i64(st, 2), sqlite3_column_double(st, 3))
            }
            return r.map { (end: $0.0, files: $0.1, bytes: $0.2, duration: $0.3) }
        }
    }

    // MARK: files

    /// Record a live observation from the FSEvents watcher. Returns true when the path wasn't tracked before.
    @discardableResult
    func observeFile(path: String, vol: String, size: Int64, mtime: Double, born: Double, category: String, ts: Double) -> Bool {
        q.sync {
            var prevSize: Int64?
            var prevTs: Double = 0
            query("SELECT f.size, (SELECT MAX(ts) FROM fsamples s WHERE s.path=f.path) FROM files f WHERE f.path=?", [path]) { st in
                prevSize = i64(st, 0); prevTs = dbl(st, 1) ?? 0
            }
            run("""
            INSERT INTO files(path,vol,size,born,first_seen,last_seen,mtime,category,gone,scan_seen) VALUES(?,?,?,?,?,?,?,?,0,0)
            ON CONFLICT(path) DO UPDATE SET size=excluded.size, last_seen=excluded.last_seen, mtime=excluded.mtime, gone=0
            """, [path, vol, size, born, ts, ts, mtime, category])
            if prevSize == nil || abs(size - (prevSize ?? 0)) >= 1_000_000 || (prevSize != size && ts - prevTs > 300) {
                run("INSERT INTO fsamples VALUES(?,?,?)", [path, ts, size])
            }
            return prevSize == nil
        }
    }

    func markGone(_ path: String) { q.async { self.run("UPDATE files SET gone=1 WHERE path=?", [path]) } }

    private func fileRow(_ st: OpaquePointer) -> FileEntry {
        FileEntry(path: str(st, 0), size: i64(st, 1), volume: str(st, 2), firstSeen: dbl(st, 3) ?? 0, lastSeen: dbl(st, 4) ?? 0,
                  mtime: dbl(st, 5) ?? 0, category: str(st, 6), growth: 0, rate: 0, spark: nil)
    }
    private let fileCols = "f.path, f.size, f.vol, f.born, f.last_seen, f.mtime, f.category"

    func topFiles(vol: String? = nil, category: String? = nil, search: String = "", minSize: Int64 = 0, limit: Int = 500) -> [FileEntry] {
        q.sync {
            var out: [FileEntry] = []
            var sql = "SELECT \(fileCols) FROM files f WHERE f.gone=0 AND f.size>=?"
            var args: [Any?] = [minSize]
            if let vol { sql += " AND f.vol=?"; args.append(vol) }
            if let category { sql += " AND f.category=?"; args.append(category) }
            if !search.isEmpty { sql += " AND f.path LIKE ?"; args.append("%\(search)%") }
            sql += " ORDER BY f.size DESC LIMIT ?"; args.append(limit)
            query(sql, args) { st in out.append(fileRow(st)) }
            return out
        }
    }

    /// Files whose size grew the most since `since` (baseline = last sample at/before `since`, else first sample).
    func growingFiles(vol: String? = nil, since: Double, limit: Int = 100, minGrowth: Int64 = 1) -> [FileEntry] {
        q.sync {
            var out: [FileEntry] = []
            let now = Date().timeIntervalSince1970
            query("""
            SELECT \(fileCols),
              f.size - COALESCE((SELECT size FROM fsamples s WHERE s.path=f.path AND s.ts<=? ORDER BY ts DESC LIMIT 1),
                                (SELECT size FROM fsamples s WHERE s.path=f.path ORDER BY ts LIMIT 1), f.size) AS g,
              COALESCE((SELECT MAX(ts) FROM fsamples s WHERE s.path=f.path AND s.ts<=?),
                       (SELECT MIN(ts) FROM fsamples s WHERE s.path=f.path)) AS t0
            FROM files f WHERE f.gone=0 AND f.last_seen>=? AND (? IS NULL OR f.vol=?) ORDER BY g DESC LIMIT ?
            """, [since, since, since, vol, vol, limit]) { st in
                var f = fileRow(st)
                f.growth = i64(st, 7)
                let t0 = dbl(st, 8) ?? since
                f.rate = Double(f.growth) / max((now - t0) / 3600, 1.0 / 60)
                if f.growth >= minGrowth { out.append(f) }
            }
            return out
        }
    }

    func newFiles(since: Double, limit: Int = 200, minSize: Int64 = 0) -> [FileEntry] {
        q.sync {
            var out: [FileEntry] = []
            query("SELECT \(fileCols) FROM files f WHERE f.gone=0 AND f.born>=? AND f.size>=? ORDER BY f.born DESC LIMIT ?",
                  [since, minSize, limit]) { st in out.append(fileRow(st)) }
            return out
        }
    }

    func file(_ path: String) -> FileEntry? {
        q.sync {
            var f: FileEntry?
            query("SELECT \(fileCols) FROM files f WHERE f.path=?", [path]) { st in f = fileRow(st) }
            return f
        }
    }

    func fileHistory(_ path: String, since: Double = 0) -> [(ts: Double, size: Int64)] {
        q.sync {
            var out: [(Double, Int64)] = []
            query("SELECT ts, size FROM fsamples WHERE path=? AND ts>=? ORDER BY ts", [path, since]) { st in out.append((sqlite3_column_double(st, 0), i64(st, 1))) }
            return out.map { (ts: $0.0, size: $0.1) }
        }
    }

    func trackedCount() -> Int {
        q.sync { var n = 0; query("SELECT COUNT(*) FROM files WHERE gone=0") { st in n = Int(sqlite3_column_int64(st, 0)) }; return n }
    }

    // MARK: folders

    func dirRoot(vol: String) -> DirEntry? {
        q.sync {
            var d: DirEntry?
            query("SELECT path, size, files FROM dirs WHERE vol=? AND depth=0", [vol]) { st in
                d = DirEntry(path: str(st, 0), size: i64(st, 1), files: Int(sqlite3_column_int64(st, 2)), growth: 0)
            }
            return d
        }
    }

    func dirChildren(vol: String, parent: String, growthDays: Int = 7) -> [DirEntry] {
        q.sync {
            var out: [DirEntry] = []
            let since = Fmt.dayKey(Date().addingTimeInterval(-Double(growthDays) * 86400))
            query("""
            SELECT d.path, d.size, d.files,
              d.size - COALESCE((SELECT h.size FROM dir_hist h WHERE h.vol=d.vol AND h.path=d.path AND h.day>=? ORDER BY h.day LIMIT 1), d.size)
            FROM dirs d WHERE d.vol=? AND d.parent=? ORDER BY d.size DESC
            """, [since, vol, parent]) { st in
                out.append(DirEntry(path: str(st, 0), size: i64(st, 1), files: Int(sqlite3_column_int64(st, 2)), growth: i64(st, 3)))
            }
            return out
        }
    }

    func dirSize(vol: String, path: String) -> DirEntry? {
        q.sync {
            var d: DirEntry?
            query("SELECT path, size, files FROM dirs WHERE vol=? AND path=?", [vol, path]) { st in
                d = DirEntry(path: str(st, 0), size: i64(st, 1), files: Int(sqlite3_column_int64(st, 2)), growth: 0)
            }
            return d
        }
    }

    /// Folders ranked by bytes held directly (not in a recorded subfolder), total size, or file count.
    /// "direct" surfaces folders like a dead-letter queue of millions of tiny files that no file list shows.
    func topFolders(vol: String? = nil, search: String = "", sort: String = "direct", minDepth: Int = 1, limit: Int = 100) -> [FolderStat] {
        q.sync {
            var out: [FolderStat] = []
            var sql = """
            SELECT d.path, d.vol, d.size, d.files, d.depth,
              d.size - COALESCE((SELECT SUM(c.size) FROM dirs c WHERE c.vol=d.vol AND c.parent=d.path), 0) AS direct
            FROM dirs d WHERE d.depth >= ?
            """
            var args: [Any?] = [minDepth]
            if let vol { sql += " AND d.vol=?"; args.append(vol) }
            if !search.isEmpty { sql += " AND d.path LIKE ?"; args.append("%\(search)%") }
            let order = sort == "size" ? "d.size" : sort == "files" ? "d.files" : "direct"
            sql += " ORDER BY \(order) DESC LIMIT ?"; args.append(limit)
            query(sql, args) { st in
                out.append(FolderStat(path: str(st, 0), volume: str(st, 1), size: i64(st, 2), files: Int(sqlite3_column_int64(st, 3)),
                                      depth: Int(sqlite3_column_int(st, 4)), direct: i64(st, 5)))
            }
            return out
        }
    }

    /// Folders (depth ≤ 3) that grew the most across scans in the last `days`.
    func growingDirs(vol: String? = nil, days: Int, limit: Int = 40) -> [DirEntry] {
        q.sync {
            var out: [DirEntry] = []
            let since = Fmt.dayKey(Date().addingTimeInterval(-Double(days) * 86400))
            query("""
            WITH latest AS (SELECT vol, path, size, day FROM dir_hist h1 WHERE day = (SELECT MAX(day) FROM dir_hist h2 WHERE h2.vol=h1.vol AND h2.path=h1.path)),
                 base AS (SELECT vol, path, size FROM dir_hist h1 WHERE day = (SELECT MIN(day) FROM dir_hist h2 WHERE h2.vol=h1.vol AND h2.path=h1.path AND h2.day>=?))
            SELECT l.path, l.size, l.size - b.size AS g FROM latest l JOIN base b ON b.vol=l.vol AND b.path=l.path
            WHERE g <> 0 AND (? IS NULL OR l.vol=?) ORDER BY g DESC LIMIT ?
            """, [since, vol, vol, limit]) { st in
                out.append(DirEntry(path: str(st, 0), size: i64(st, 1), files: 0, growth: i64(st, 2)))
            }
            return out
        }
    }

    func categories(vol: String? = nil) -> [CategoryStat] {
        q.sync {
            var out: [CategoryStat] = []
            var sql = "SELECT name, SUM(bytes), SUM(files) FROM categories"
            var args: [Any?] = []
            if let vol { sql += " WHERE vol=?"; args.append(vol) }
            sql += " GROUP BY name ORDER BY SUM(bytes) DESC"
            query(sql, args) { st in out.append(CategoryStat(name: str(st, 0), bytes: i64(st, 1), files: Int(sqlite3_column_int64(st, 2)))) }
            return out
        }
    }

    // MARK: events

    @discardableResult
    func insertEvent(kind: String, severity: Int, title: String, detail: String, path: String = "", vol: String = "", ts: Double = Date().timeIntervalSince1970) -> StorageEvent {
        q.sync {
            run("INSERT INTO events(ts,kind,severity,title,detail,path,vol) VALUES(?,?,?,?,?,?,?)", [ts, kind, severity, title, detail, path, vol])
            return StorageEvent(id: sqlite3_last_insert_rowid(db), ts: ts, kind: kind, severity: severity, title: title, detail: detail, path: path, volume: vol)
        }
    }

    func events(since: Double, kind: String? = nil, limit: Int = 1000) -> [StorageEvent] {
        q.sync {
            var out: [StorageEvent] = []
            var sql = "SELECT id,ts,kind,severity,title,detail,path,vol FROM events WHERE ts>=?"
            var args: [Any?] = [since]
            if let kind { sql += " AND kind=?"; args.append(kind) }
            sql += " ORDER BY ts DESC LIMIT ?"; args.append(limit)
            query(sql, args) { st in
                out.append(StorageEvent(id: i64(st, 0), ts: sqlite3_column_double(st, 1), kind: str(st, 2), severity: Int(sqlite3_column_int(st, 3)),
                                        title: str(st, 4), detail: str(st, 5), path: str(st, 6), volume: str(st, 7)))
            }
            return out
        }
    }

    func lastEvent(kind: String, path: String) -> Double {
        q.sync {
            var t: Double = 0
            query("SELECT MAX(ts) FROM events WHERE kind=? AND path=?", [kind, path]) { st in t = dbl(st, 0) ?? 0 }
            return t
        }
    }

    // MARK: kv

    func get(_ k: String) -> String? {
        q.sync { var v: String?; query("SELECT v FROM kv WHERE k=?", [k]) { st in v = str(st, 0) }; return v }
    }
    func set(_ k: String, _ v: String) { q.async { self.run("INSERT OR REPLACE INTO kv VALUES(?,?)", [k, v]) } }

    // MARK: maintenance

    func prune(sampleDays: Int) {
        q.async {
            let now = Date().timeIntervalSince1970
            self.run("DELETE FROM vsamples WHERE ts < ?", [now - Double(sampleDays) * 86400])
            self.run("DELETE FROM fsamples WHERE ts < ?", [now - 400 * 86400])
            self.run("DELETE FROM fsamples WHERE path IN (SELECT path FROM files WHERE gone=1 AND last_seen < ?)", [now - 30 * 86400])
            self.run("DELETE FROM files WHERE gone=1 AND last_seen < ?", [now - 30 * 86400])
            self.run("DELETE FROM dir_hist WHERE day < ?", [Fmt.dayKey(Date().addingTimeInterval(-400 * 86400))])
            self.run("DELETE FROM events WHERE ts < ?", [now - 400 * 86400])
        }
    }

    struct Stats { var vsamples = 0; var files = 0; var fsamples = 0; var dirs = 0; var events = 0; var scans = 0; var bytes: Int64 = 0; var oldest: Double = 0 }

    func stats() -> Stats {
        q.sync {
            var s = Stats()
            query("SELECT (SELECT COUNT(*) FROM vsamples),(SELECT COUNT(*) FROM files WHERE gone=0),(SELECT COUNT(*) FROM fsamples),(SELECT COUNT(*) FROM dirs),(SELECT COUNT(*) FROM events),(SELECT COUNT(*) FROM scans),(SELECT MIN(ts) FROM vsamples)") { st in
                s.vsamples = Int(sqlite3_column_int64(st, 0)); s.files = Int(sqlite3_column_int64(st, 1)); s.fsamples = Int(sqlite3_column_int64(st, 2))
                s.dirs = Int(sqlite3_column_int64(st, 3)); s.events = Int(sqlite3_column_int64(st, 4)); s.scans = Int(sqlite3_column_int64(st, 5))
                s.oldest = dbl(st, 6) ?? 0
            }
            for suffix in ["", "-wal", "-shm"] {
                s.bytes += (try? FileManager.default.attributesOfItem(atPath: url.path + suffix)[.size] as? Int64) ?? 0
            }
            return s
        }
    }

    func vacuum() { q.async { self.exec("PRAGMA wal_checkpoint(TRUNCATE);"); self.exec("VACUUM;") } }
}

struct FolderStat: Codable, Identifiable, Hashable, Sendable {
    var id: String { volume + "|" + path }
    var path: String
    var volume: String
    var size: Int64
    var files: Int
    var depth: Int
    var direct: Int64      // bytes in this folder itself + subfolders too small to record
    var name: String { (path as NSString).lastPathComponent }
}
