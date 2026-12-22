import Foundation

// Shared wire models — this file is copied verbatim into DiskHoundMobile.

struct VolumeInfo: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var mount: String
    var fs: String
    var total: Int64
    var free: Int64          // available for important usage (matches Finder)
    var rawFree: Int64       // excluding purgeable space
    var used: Int64
    var isInternal: Bool
    var mounted: Bool
    var burnPerHour: Double  // bytes/hour change in used (positive = filling up)
    var change24h: Int64
    var change7d: Int64
    var etaFullHours: Double?
    var lastScan: Double
    var scanning: Bool

    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    var freeFraction: Double { total > 0 ? Double(free) / Double(total) : 0 }
}

struct FileEntry: Codable, Identifiable, Hashable {
    var id: String { path }
    var path: String
    var size: Int64
    var volume: String
    var firstSeen: Double
    var lastSeen: Double
    var mtime: Double
    var category: String
    var growth: Int64        // bytes gained over the queried window
    var rate: Double         // bytes/hour, recent
    var spark: [Double]?

    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

struct DirEntry: Codable, Identifiable, Hashable {
    var id: String { path }
    var path: String
    var size: Int64
    var files: Int
    var growth: Int64
    var name: String { path == "/" ? "/" : (path as NSString).lastPathComponent }
}

struct StorageEvent: Codable, Identifiable, Hashable {
    var id: Int64
    var ts: Double
    var kind: String
    var severity: Int
    var title: String
    var detail: String
    var path: String
    var volume: String
}

struct DayStat: Codable, Identifiable, Hashable {
    var id: String { day + volume }
    var day: String
    var volume: String
    var volumeName: String
    var startUsed: Int64
    var endUsed: Int64
    var minFree: Int64
    var maxFree: Int64
    var total: Int64
    var delta: Int64 { endUsed - startUsed }
}

struct VolumePoint: Codable, Identifiable, Hashable {
    var id: String { "\(volume)-\(ts)" }
    var ts: Double
    var volume: String
    var used: Int64
    var free: Int64
}

struct CategoryStat: Codable, Identifiable, Hashable {
    var id: String { name }
    var name: String
    var bytes: Int64
    var files: Int
}

struct ScanState: Codable, Hashable {
    var running = false
    var volume = ""
    var volumeName = ""
    var files = 0
    var bytes: Int64 = 0
    var current = ""
    var startedAt: Double = 0
    var fraction: Double = 0
    var queued: [String] = []
}

struct LiveSnapshot: Codable {
    var ts: Double
    var hostName: String
    var volumes: [VolumeInfo]
    var scan: ScanState
    var hot: [FileEntry]
    var newLarge: [FileEntry]
    var topFiles: [FileEntry]
    var categories: [CategoryStat]
    var recentEvents: [StorageEvent]
    var events24h: Int
    var watchedEvents: Int
    var trackedFiles: Int
}

enum Category {
    static let all = ["Video", "Images", "Audio", "Archives", "Disk Images", "Developer", "Apps", "Databases", "Logs", "Documents", "Mail & Messages", "Caches", "VMs & Containers", "Small Files", "Other"]
    static func icon(_ c: String) -> String {
        switch c {
        case "Video": return "film"
        case "Images": return "photo"
        case "Audio": return "waveform"
        case "Archives": return "archivebox"
        case "Disk Images": return "opticaldiscdrive"
        case "Developer": return "hammer"
        case "Apps": return "app.badge"
        case "Databases": return "cylinder.split.1x2"
        case "Logs": return "doc.text.magnifyingglass"
        case "Documents": return "doc.richtext"
        case "Mail & Messages": return "envelope"
        case "Caches": return "tray.2"
        case "VMs & Containers": return "shippingbox"
        case "Small Files": return "square.grid.4x3.fill"
        default: return "questionmark.folder"
        }
    }
}
