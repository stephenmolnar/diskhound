import Foundation
import CoreServices
import Darwin

/// Real-time file-level FSEvents stream over every monitored volume. Each
/// batch is deduplicated and lstat'd off the main thread; only files at or
/// above `minSize` (plus removals) are reported upward.
final class Watcher: @unchecked Sendable {
    struct Obs: Sendable { var path: String; var size: Int64; var mtime: Double; var born: Double; var removed: Bool }

    static let shared = Watcher()

    var onBatch: (@Sendable ([Obs]) -> Void)?
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "diskhound.fsevents", qos: .utility)
    private let lock = NSLock()
    private var _minSize: Int64 = 50_000_000
    private var _ignore: [String] = []
    private var _events = 0
    private(set) var paths: [String] = []

    var minSize: Int64 { get { lock.withLock { _minSize } } set { lock.withLock { _minSize = newValue } } }
    var ignore: [String] { get { lock.withLock { _ignore } } set { lock.withLock { _ignore = newValue } } }
    var eventCount: Int { lock.withLock { _events } }

    func start(paths: [String]) {
        guard paths != self.paths || stream == nil else { return }
        stop()
        self.paths = paths
        guard !paths.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, n, rawPaths, rawFlags, _ in
            guard let info else { return }
            let me = Unmanaged<Watcher>.fromOpaque(info).takeUnretainedValue()
            let arr = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as? [String] ?? []
            var flags: [FSEventStreamEventFlags] = []
            for i in 0..<n { flags.append(rawFlags[i]) }
            me.handle(arr, flags)
        }
        let fl = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                          | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagIgnoreSelf)
        guard let s = FSEventStreamCreate(nil, cb, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0, fl) else {
            NSLog("[DiskHound] FSEventStreamCreate failed"); return
        }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
        NSLog("[DiskHound] watching \(paths)")
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    private func handle(_ paths: [String], _ flags: [FSEventStreamEventFlags]) {
        let minSize = self.minSize, ignore = self.ignore
        lock.withLock { _events += paths.count }
        var seen = Set<String>()
        var out: [Obs] = []
        for (i, raw) in paths.enumerated() where i < flags.count {
            let f = Int(flags[i])
            guard f & kFSEventStreamEventFlagItemIsFile != 0 else { continue }
            let p = PathMap.canonical(raw)
            guard seen.insert(p).inserted else { continue }
            if ignore.contains(where: { p.hasPrefix($0) }) { continue }
            var st = stat()
            if lstat(raw, &st) != 0 {
                if f & (kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed) != 0 {
                    out.append(Obs(path: p, size: 0, mtime: 0, born: 0, removed: true))
                }
                continue
            }
            guard (st.st_mode & S_IFMT) == S_IFREG else { continue }
            let size = Int64(st.st_blocks) * 512
            guard size >= minSize else { continue }
            out.append(Obs(path: p, size: size, mtime: Double(st.st_mtimespec.tv_sec), born: Double(st.st_birthtimespec.tv_sec), removed: false))
        }
        if !out.isEmpty { onBatch?(out) }
    }

    /// Re-stat a set of paths (catches appends to files held open, which FSEvents coalesces).
    static func restat(_ paths: [String]) -> [Obs] {
        paths.compactMap { p in
            var st = stat()
            let disk = FileManager.default.fileExists(atPath: p) ? p : PathMap.dataRoot + p
            if lstat(disk, &st) != 0 { return Obs(path: p, size: 0, mtime: 0, born: 0, removed: true) }
            return Obs(path: p, size: Int64(st.st_blocks) * 512, mtime: Double(st.st_mtimespec.tv_sec), born: Double(st.st_birthtimespec.tv_sec), removed: false)
        }
    }
}
