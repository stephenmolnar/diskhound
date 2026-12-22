import Foundation
import Darwin

enum Classifier {
    static let video: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "wmv", "flv", "webm", "mpg", "mpeg", "mts", "m2ts", "prores", "braw", "r3d"]
    static let images: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "raw", "cr2", "cr3", "nef", "arw", "dng", "psd", "webp", "bmp", "exr"]
    static let audio: Set<String> = ["mp3", "wav", "aif", "aiff", "flac", "m4a", "aac", "ogg", "alac", "caf", "logicx"]
    static let archives: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst", "lz4", "xip", "pkg"]
    static let diskImages: Set<String> = ["dmg", "iso", "img", "sparseimage", "toast", "ipsw"]
    static let vms: Set<String> = ["vmdk", "qcow2", "vdi", "vhd", "vhdx", "utm", "hdd", "ova", "ovf"]
    static let dbs: Set<String> = ["db", "sqlite", "sqlite3", "sqlite-wal", "db-wal", "wal", "ldb", "mdb", "realm", "bson", "parquet", "mrk2", "cmrk2", "avro"]
    static let docs: Set<String> = ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "txt", "md", "csv", "json", "rtf", "epub"]

    static func category(path: String) -> String {
        let p = path.lowercased()
        let ext = (p as NSString).pathExtension
        if p.contains("/library/caches/") || p.contains("/.cache/") || p.contains("/private/var/folders/") { return "Caches" }
        if p.contains("com.docker") || p.contains("/.orbstack/") || p.contains("/.colima/") || p.contains("/parallels/") || p.contains("/virtual machines") || vms.contains(ext) || p.hasSuffix("docker.raw") { return "VMs & Containers" }
        if p.contains("/library/mail/") || p.contains("/library/messages/") { return "Mail & Messages" }
        if p.contains("/deriveddata/") || p.contains("/node_modules/") || p.contains("/.build/") || p.contains("/library/developer/")
            || p.contains("/.cargo/") || p.contains("/.rustup/") || p.contains("/go/pkg/") || p.contains("/.gradle/") || p.contains("/.npm/")
            || p.contains("/target/debug/") || p.contains("/target/release/") || p.contains("/.git/") || p.contains("/.venv/") || p.contains("/site-packages/") { return "Developer" }
        if ext == "log" || p.contains("/logs/") || p.hasSuffix(".log.gz") || p.contains("stderr") || p.contains("stdout") { return "Logs" }
        if dbs.contains(ext) || p.contains("/clickhouse") || p.contains("/mongodb") || p.contains("/postgres") { return "Databases" }
        if p.contains(".app/") { return "Apps" }
        if video.contains(ext) { return "Video" }
        if images.contains(ext) { return "Images" }
        if audio.contains(ext) { return "Audio" }
        if diskImages.contains(ext) || p.contains(".sparsebundle/") { return "Disk Images" }
        if archives.contains(ext) { return "Archives" }
        if docs.contains(ext) { return "Documents" }
        return "Other"
    }
}

/// Canonical path mapping: the internal data volume is scanned at
/// /System/Volumes/Data but presented (and watched) as its firmlinked "/" paths.
enum PathMap {
    static let dataRoot = "/System/Volumes/Data"
    static func canonical(_ p: String) -> String {
        guard p.hasPrefix(dataRoot) else { return p }
        let s = String(p.dropFirst(dataRoot.count))
        return s.isEmpty ? "/" : s
    }
    static func onDisk(_ p: String, isInternal: Bool) -> String {
        guard isInternal else { return p }
        if FileManager.default.fileExists(atPath: p) { return p }
        return dataRoot + (p == "/" ? "" : p)
    }
}

final class ScanJob: @unchecked Sendable {
    struct Progress { var files: Int; var bytes: Int64; var current: String }
    struct Result {
        var files: [Database.ScannedFile] = []
        var dirs: [Database.ScannedDir] = []
        var categories: [String: (Int64, Int)] = [:]
        var totalFiles = 0
        var totalBytes: Int64 = 0
        var errors = 0
        var start: Double = 0
        var end: Double = 0
        var cancelled = false
        var hugeDirs: [(path: String, files: Int, bytes: Int64, seconds: Double)] = []
    }

    /// Directories whose own entry is larger than this (~250k names) are measured
    /// with getattrlistbulk instead of fts, which would lstat and retain every entry.
    static let hugeDirEntryBytes: Int64 = 8_000_000

    let root: String
    let trackMin: Int64
    let excludes: [String]
    let maxDepth: Int
    private let lock = NSLock()
    private var _cancel = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancel }
    func cancel() { lock.lock(); _cancel = true; lock.unlock() }

    init(root: String, trackMin: Int64, excludes: [String], maxDepth: Int = 7) {
        self.root = root; self.trackMin = trackMin; self.excludes = excludes; self.maxDepth = maxDepth
    }

    private struct Frame { var path: String; var level: Int; var size: Int64; var files: Int }

    func run(progress: (Progress) -> Void) -> Result {
        var r = Result()
        r.start = Date().timeIntervalSince1970
        let cpath = strdup(root)
        defer { free(cpath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cpath, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { r.errors = 1; return r }
        defer { fts_close(fts) }

        var stack: [Frame] = []
        var seenInodes = Set<UInt64>()
        var lastReport = Date()
        let excl = Set(excludes)

        func finish(_ f: Frame) {
            // Shallow folders always; deeper ones when ≥ 20 MB; anything ≥ 1 GB at any depth
            // (its ancestors are ≥ 1 GB too, so the chain down to it stays intact).
            if f.level <= 2 || (f.level <= maxDepth && f.size >= 20_000_000) || f.size >= 1_000_000_000 {
                let canon = PathMap.canonical(f.path)
                let parent = f.level == 0 ? "" : PathMap.canonical((f.path as NSString).deletingLastPathComponent)
                r.dirs.append(Database.ScannedDir(path: canon, parent: parent, size: f.size, files: f.files, depth: f.level))
            }
            if var top = stack.popLast() {
                top.size += f.size; top.files += f.files
                stack.append(top)
            }
        }

        while let ent = fts_read(fts) {
            if cancelled { r.cancelled = true; break }
            let e = ent.pointee
            let info = Int32(e.fts_info)
            let level = Int(e.fts_level)
            switch info {
            case FTS_D:
                let path = String(cString: e.fts_path)
                if excl.contains(path) || excl.contains(PathMap.canonical(path)) {
                    fts_set(fts, ent, FTS_SKIP)
                    continue
                }
                if level > 0, let sp = e.fts_statp, Int64(sp.pointee.st_size) > Self.hugeDirEntryBytes {
                    fts_set(fts, ent, FTS_SKIP)   // fts hands it back as FTS_DP at this level; no frame is pushed
                    progress(Progress(files: r.totalFiles, bytes: r.totalBytes, current: PathMap.canonical(path) + "  (huge folder, bulk read)"))
                    let t0 = Date()
                    let baseFiles = r.totalFiles, baseBytes = r.totalBytes
                    let m = Self.bulkMeasure(path, trackMin: trackMin, into: &r.files, cancelled: { self.cancelled }) { n, b in
                        progress(Progress(files: baseFiles + n, bytes: baseBytes + b, current: PathMap.canonical(path) + "  (huge folder, \(n) entries)"))
                    }
                    r.totalFiles += m.files; r.totalBytes += m.bytes; r.errors += m.errors
                    var c = r.categories[Classifier.category(path: path + "/x")] ?? (0, 0)
                    c.0 += m.bytes; c.1 += m.files
                    r.categories[Classifier.category(path: path + "/x")] = c
                    r.hugeDirs.append((path: PathMap.canonical(path), files: m.files, bytes: m.bytes, seconds: Date().timeIntervalSince(t0)))
                    finish(Frame(path: path, level: level, size: m.bytes, files: m.files))
                    lastReport = Date()
                    continue
                }
                stack.append(Frame(path: path, level: level, size: 0, files: 0))
                // Report on entry: fts lists a whole directory before returning any of it,
                // so a folder with millions of entries would otherwise look like a stall.
                if Date().timeIntervalSince(lastReport) > 0.25 {
                    lastReport = Date()
                    progress(Progress(files: r.totalFiles, bytes: r.totalBytes, current: PathMap.canonical(path)))
                }
            case FTS_DP, FTS_DNR:
                if info == FTS_DNR { r.errors += 1 }
                if let top = stack.last, top.level == level { stack.removeLast(); finish(top) }
            case FTS_F, FTS_SL, FTS_DEFAULT:
                guard let sp = e.fts_statp else { continue }
                let st = sp.pointee
                if st.st_nlink > 1 && info == FTS_F {
                    if !seenInodes.insert(UInt64(st.st_ino)).inserted { continue }
                }
                let size = Int64(st.st_blocks) * 512
                r.totalFiles += 1
                r.totalBytes += size
                if var top = stack.popLast() { top.size += size; top.files += 1; stack.append(top) }
                do {
                    // Categorise by path only for files large enough to matter; the long tail is bucketed.
                    let path = size >= 4_000_000 ? String(cString: e.fts_path) : ""
                    let cat = size >= 4_000_000 ? Classifier.category(path: path) : "Small Files"
                    var c = r.categories[cat] ?? (0, 0)
                    c.0 += size; c.1 += 1
                    r.categories[cat] = c
                    if size >= trackMin {
                        let born = Double(st.st_birthtimespec.tv_sec)
                        let mtime = Double(st.st_mtimespec.tv_sec)
                        r.files.append(Database.ScannedFile(path: PathMap.canonical(path), size: size, mtime: mtime, born: born, category: cat))
                    }
                }
                if r.totalFiles % 512 == 0, Date().timeIntervalSince(lastReport) > 0.25 {
                    lastReport = Date()
                    progress(Progress(files: r.totalFiles, bytes: r.totalBytes, current: PathMap.canonical(String(cString: e.fts_path))))
                }
            case FTS_ERR, FTS_NS:
                r.errors += 1
                if let top = stack.last, top.level == level, top.path == String(cString: e.fts_path) { stack.removeLast(); finish(top) }
            default:
                break
            }
        }
        while let top = stack.popLast() { finish(top) }
        r.end = Date().timeIntervalSince1970
        return r
    }

    /// Streams a directory tree with getattrlistbulk, keeping nothing per entry
    /// except files large enough to track. Symlinks are not followed.
    static func bulkMeasure(_ path: String, trackMin: Int64, into tracked: inout [Database.ScannedFile],
                            cancelled: () -> Bool, progress: (Int, Int64) -> Void) -> (files: Int, bytes: Int64, errors: Int) {
        var files = 0, errors = 0
        var bytes: Int64 = 0
        var pending = [path]
        var lastReport = Date()
        let bufSize = 512 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
        defer { buf.deallocate() }
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
        al.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE)
        while let dir = pending.popLast() {
            if cancelled() { break }
            let fd = open(dir, O_RDONLY | O_DIRECTORY)
            guard fd >= 0 else { errors += 1; continue }
            while true {
                let n = getattrlistbulk(fd, &al, buf, bufSize, UInt64(FSOPT_PACK_INVAL_ATTRS))
                if n < 0 { errors += 1 }
                if n <= 0 { break }
                var entry = buf
                for _ in 0..<n {
                    let len = Int(entry.loadUnaligned(as: UInt32.self))
                    var f = entry + 4
                    let returned = f.loadUnaligned(as: attribute_set_t.self)
                    f += MemoryLayout<attribute_set_t>.size
                    let nameRef = f.loadUnaligned(as: attrreference_t.self)
                    let namePtr = f + Int(nameRef.attr_dataoffset)
                    f += MemoryLayout<attrreference_t>.size
                    let objType = f.loadUnaligned(as: UInt32.self)
                    f += 4
                    if objType == 1 {   // VREG
                        let alloc = returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 ? Int64(f.loadUnaligned(as: off_t.self)) : 0
                        files += 1
                        bytes += alloc
                        if alloc >= trackMin {
                            let full = dir + "/" + String(cString: namePtr.assumingMemoryBound(to: CChar.self))
                            tracked.append(Database.ScannedFile(path: PathMap.canonical(full), size: alloc, mtime: 0, born: 0, category: Classifier.category(path: full)))
                        }
                    } else if objType == 2 {   // VDIR
                        pending.append(dir + "/" + String(cString: namePtr.assumingMemoryBound(to: CChar.self)))
                    } else {
                        files += 1
                    }
                    entry += len
                }
                if Date().timeIntervalSince(lastReport) > 0.5 { lastReport = Date(); progress(files, bytes) }
                if cancelled() { break }
            }
            close(fd)
        }
        return (files, bytes, errors)
    }
}
