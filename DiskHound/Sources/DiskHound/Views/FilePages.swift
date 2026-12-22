import SwiftUI
import AppKit
import Charts

// MARK: - Largest files

struct LargestPage: View {
    let m = Monitor.shared
    @State private var search = ""
    @State private var vol = ""
    @State private var cat = ""
    @State private var minGB = 0.0
    @State private var files: [FileEntry] = []
    @State private var mode = 0
    @State private var folderSort = "direct"
    @State private var folders: [FolderStat] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(mode == 0 ? "> largest files" : "> largest folders").font(Theme.titleFont).foregroundStyle(Theme.neon)
                Spacer()
                Picker("", selection: $mode) { Text("Files").tag(0); Text("Folders").tag(1) }.pickerStyle(.segmented).frame(width: 180)
                Text(mode == 0 ? "\(files.count) files · \(Fmt.bytes(files.reduce(0) { $0 + $1.size }))" : "\(folders.count) folders")
                    .font(Theme.mono(11)).foregroundStyle(Theme.dim)
            }
            if mode == 1 { folderBody } else { fileBody }
        }
        .task(id: "\(search)|\(vol)|\(cat)|\(minGB)|\(m.trackedFiles)") {
            try? await Task.sleep(nanoseconds: 200_000_000)
            let s = search, v = vol.isEmpty ? nil : vol, c = cat.isEmpty ? nil : cat, mn = Int64(minGB * 1e9)
            files = await Task.detached { Database.shared.topFiles(vol: v, category: c, search: s, minSize: mn, limit: 500) }.value
        }
        .task(id: "\(search)|\(vol)|\(folderSort)|\(mode)|\(m.volumes.map(\.lastScan).max() ?? 0)") {
            guard mode == 1 else { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
            let s = search, v = vol.isEmpty ? nil : vol, sort = folderSort
            folders = await Task.detached { Database.shared.topFolders(vol: v, search: s, sort: sort, minDepth: 2, limit: 300) }.value
        }
    }

    private var folderBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                searchField
                Picker("Volume", selection: $vol) {
                    Text("All volumes").tag("")
                    ForEach(m.volumes) { v in Text(v.name).tag(v.id) }
                }.frame(width: 200)
                Picker("Rank by", selection: $folderSort) {
                    Text("Held directly").tag("direct"); Text("Total size").tag("size"); Text("File count").tag("files")
                }.frame(width: 220)
            }
            Text(folderSort == "direct" ? "Bytes in the folder itself (plus subfolders too small to record), so parents don't drown out the folder actually holding the data."
                 : folderSort == "files" ? "Folders with the most files, including everything beneath them." : "Total size including subfolders.")
                .font(Theme.mono(10)).foregroundStyle(Theme.faint)
            LazyVStack(spacing: 1) {
                let mx = folders.map { folderSort == "files" ? Int64($0.files) : folderSort == "size" ? $0.size : $0.direct }.max() ?? 1
                ForEach(folders) { f in FolderStatRow(f: f, metric: folderSort, maxValue: mx) }
                if folders.isEmpty { Text("No folders recorded yet — they appear after a volume's first scan.").font(Theme.mono(11)).foregroundStyle(Theme.dim).padding() }
            }.hud(Theme.cyan)
        }
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.neon)
            TextField("grep path…", text: $search).textFieldStyle(.plain).font(Theme.mono(12))
        }
        .padding(8).background(RoundedRectangle(cornerRadius: 4).fill(Theme.void.opacity(0.8)))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.neon.opacity(0.3)))
    }

    private var fileBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                searchField
                Picker("Volume", selection: $vol) {
                    Text("All volumes").tag("")
                    ForEach(m.volumes) { v in Text(v.name).tag(v.id) }
                }.frame(width: 200)
                Picker("Category", selection: $cat) {
                    Text("All categories").tag("")
                    ForEach(Category.all, id: \.self) { c in Label(c, systemImage: Category.icon(c)).tag(c) }
                }.frame(width: 220)
                Picker("Min", selection: $minGB) {
                    Text("any").tag(0.0); Text("≥ 1 GB").tag(1.0); Text("≥ 5 GB").tag(5.0); Text("≥ 10 GB").tag(10.0); Text("≥ 50 GB").tag(50.0)
                }.frame(width: 140)
            }
            if !files.isEmpty {
                let byCat = Dictionary(grouping: files, by: \.category).map { (k: $0.key, v: $0.value.reduce(0) { $0 + $1.size }) }.sorted { $0.v > $1.v }
                Chart(byCat, id: \.k) { c in
                    BarMark(x: .value("bytes", Double(c.v) / 1e9), stacking: .normalized)
                        .foregroundStyle(Theme.categoryColor(c.k))
                        .annotation(position: .overlay) { if Double(c.v) / Double(max(files.reduce(0) { $0 + $1.size }, 1)) > 0.08 { Text(c.k).font(Theme.mono(9, .bold)).foregroundStyle(Theme.void) } }
                }
                .chartXAxis(.hidden).frame(height: 26).clipShape(RoundedRectangle(cornerRadius: 4))
            }
            LazyVStack(spacing: 1) {
                let mx = files.first?.size ?? 1
                ForEach(files) { f in FileRow(f: f, maxSize: mx) }
                if files.isEmpty && !search.isEmpty {
                    Text("No single file ≥ \(Int(Prefs.double("trackMinMB", 100))) MB matches — try Folders: a folder of many small files can be huge.")
                        .font(Theme.mono(11)).foregroundStyle(Theme.dim).padding()
                }
            }.hud()
        }
    }
}

struct FolderStatRow: View {
    let f: FolderStat
    let metric: String
    let maxValue: Int64
    @State private var hover = false
    var body: some View {
        let v = metric == "files" ? Int64(f.files) : metric == "size" ? f.size : f.direct
        HStack(spacing: 10) {
            Image(systemName: f.files > 250_000 ? "folder.badge.questionmark" : "folder.fill").font(.system(size: 12))
                .foregroundStyle(f.files > 250_000 ? Theme.amber : Theme.cyan)
                .frame(width: 26, height: 26).background(RoundedRectangle(cornerRadius: 5).fill(Theme.cyan.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name).font(Theme.mono(12, .semibold)).lineLimit(1)
                Text(Fmt.shortPath(f.path)).font(Theme.mono(9)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.head)
                GeometryReader { g in
                    RoundedRectangle(cornerRadius: 1).fill(Theme.cyan.opacity(0.6)).frame(width: g.size.width * CGFloat(Double(v) / Double(max(maxValue, 1))), height: 2)
                }.frame(height: 2)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text("\(Fmt.count(f.files)) files").font(Theme.mono(10, f.files > 250_000 ? .bold : .regular)).foregroundStyle(f.files > 250_000 ? Theme.amber : Theme.dim)
                Text("direct \(Fmt.bytes(f.direct))").font(Theme.mono(9)).foregroundStyle(Theme.faint)
            }.frame(width: 130, alignment: .trailing)
            Text(Fmt.bytes(f.size)).font(Theme.mono(12, .black)).frame(width: 84, alignment: .trailing)
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 4).fill(hover ? Theme.cyan.opacity(0.06) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            Nav.shared.explorerVolume = f.volume; Nav.shared.explorerPath = f.path; Nav.shared.page = .explorer
        }
        .contextMenu {
            Button("Open in Explorer") { Nav.shared.explorerVolume = f.volume; Nav.shared.explorerPath = f.path; Nav.shared.page = .explorer }
            Button("Reveal in Finder") {
                let p = FileManager.default.fileExists(atPath: f.path) ? f.path : PathMap.dataRoot + f.path
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
            }
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(f.path, forType: .string) }
        }
    }
}

// MARK: - Growth radar

struct GrowthPage: View {
    enum Sort: String, CaseIterable { case growth = "Growth", rate = "Speed", size = "Size", disk = "Disk" }
    let m = Monitor.shared
    @State private var vol = ""
    @State private var sort = Sort.growth
    @State private var known: [Database.KnownVolume] = []
    @State private var hours = 24.0
    @State private var growing: [FileEntry] = []
    @State private var folderDays = 7
    @State private var folders: [DirEntry] = []
    @State private var selected: FileEntry?
    @State private var history: [(ts: Double, size: Int64)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Text("> growth radar").font(Theme.titleFont).foregroundStyle(Theme.neon)
                Spacer()
                Picker("Disk", selection: $vol) {
                    Text("All disks").tag("")
                    ForEach(disks, id: \.id) { d in Text(d.connected ? d.name : "\(d.name) (not connected)").tag(d.id) }
                }.frame(width: 260)
                Picker("Sort", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.frame(width: 150)
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(icon: "flame.fill", text: "Live · growing in the last 30 min", trailing: "FSEvents + 20s re-stat", color: Theme.magenta)
                let hot = sorted(m.hot.filter { vol.isEmpty || $0.volume == vol })
                if hot.isEmpty { Text("Nothing is ballooning right now.").font(Theme.mono(11)).foregroundStyle(Theme.dim).padding(.vertical, 6) }
                ForEach(hot) { f in FileRow(f: f, showGrowth: true, disk: diskName(f.volume)).onTapGesture { select(f) } }
            }.hud(Theme.magenta)

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        SectionTitle(icon: "chart.line.uptrend.xyaxis", text: "Fastest growing files", color: Theme.amber)
                        Picker("", selection: $hours) {
                            Text("1h").tag(1.0); Text("24h").tag(24.0); Text("7d").tag(168.0); Text("30d").tag(720.0)
                        }.pickerStyle(.segmented).frame(width: 200)
                    }
                    if growing.isEmpty { Text("No growth recorded in this window yet.").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
                    ForEach(sorted(growing)) { f in
                        FileRow(f: f, showGrowth: true, disk: diskName(f.volume))
                            .background(RoundedRectangle(cornerRadius: 4).strokeBorder(selected?.path == f.path ? Theme.amber : .clear))
                            .onTapGesture { select(f) }
                    }
                }.hud(Theme.amber)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        SectionTitle(icon: "folder.badge.plus", text: "Folders that grew", color: Theme.cyan)
                        Picker("", selection: $folderDays) { Text("7d").tag(7); Text("30d").tag(30); Text("90d").tag(90) }.pickerStyle(.segmented).frame(width: 140)
                    }
                    let mx = folders.map { abs($0.growth) }.max() ?? 1
                    ForEach(sortedFolders) { d in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(Fmt.shortPath(d.path)).font(Theme.mono(11)).lineLimit(1).truncationMode(.head)
                                Spacer()
                                Text(Fmt.signed(d.growth)).font(Theme.mono(11, .bold)).foregroundStyle(d.growth > 0 ? Theme.amber : Theme.neon)
                            }
                            GeometryReader { g in
                                RoundedRectangle(cornerRadius: 1).fill(d.growth > 0 ? Theme.amber : Theme.neon)
                                    .frame(width: g.size.width * CGFloat(Double(abs(d.growth)) / Double(max(mx, 1))), height: 3)
                            }.frame(height: 3)
                        }
                        .padding(.vertical, 2)
                        .contextMenu { Button("Open in Explorer") { Nav.shared.explorerVolume = m.volumeFor(d.path); Nav.shared.explorerPath = d.path; Nav.shared.page = .explorer } }
                    }
                    if folders.isEmpty { Text("Needs two scans on different days to compare.").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
                }.hud(Theme.cyan).frame(width: 460)
            }

            if let s = selected {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(icon: "waveform.path.ecg", text: "Size history · \(s.name)", trailing: "\(history.count) samples")
                    Chart(history, id: \.ts) { p in
                        AreaMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), y: .value("GB", Double(p.size) / 1e9))
                            .foregroundStyle(LinearGradient(colors: [Theme.amber.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), y: .value("GB", Double(p.size) / 1e9))
                            .foregroundStyle(Theme.amber).interpolationMethod(.stepEnd)
                        PointMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), y: .value("GB", Double(p.size) / 1e9)).foregroundStyle(Theme.amber).symbolSize(12)
                    }
                    .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(Theme.neon.opacity(0.07)); AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
                    .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
                    .frame(height: 200)
                    Text(Fmt.shortPath(s.path)).font(Theme.mono(10)).foregroundStyle(Theme.cyan).textSelection(.enabled)
                }.hud(Theme.amber)
            }
        }
        .task(id: "\(hours)|\(vol)|\(sort == .disk)|\(disks.count)") {
            let since = Date().timeIntervalSince1970 - hours * 3600, vols = queried
            growing = await Task.detached {
                vols.flatMap { Database.shared.growingFiles(vol: $0, since: since, limit: 60 / vols.count, minGrowth: 1_000_000) }
            }.value
        }
        .task(id: "\(folderDays)|\(vol)|\(sort == .disk)|\(disks.count)") {
            let d = folderDays, vols = queried
            folders = await Task.detached { vols.flatMap { Database.shared.growingDirs(vol: $0, days: d, limit: 30 / vols.count) } }.value
        }
        .task { known = await Task.detached { Database.shared.knownVolumes() }.value }
    }

    private var disks: [(id: String, name: String, connected: Bool)] {
        let on = m.volumes.map { (id: $0.id, name: $0.name, connected: true) }
        return on + known.filter { k in !on.contains { $0.id == k.id } }.map { (id: $0.id, name: $0.name, connected: false) }
    }

    /// Volumes to query. Sorting by disk asks for each one, so a busy disk can't fill the whole list.
    private var queried: [String?] {
        if !vol.isEmpty { return [vol] }
        return sort == .disk && !disks.isEmpty ? disks.prefix(30).map(\.id) : [nil]
    }

    private func diskName(_ id: String) -> String? { vol.isEmpty && disks.count > 1 ? disks.first { $0.id == id }?.name : nil }
    private func rank(_ id: String) -> Int { disks.firstIndex { $0.id == id } ?? .max }

    private func sorted(_ files: [FileEntry]) -> [FileEntry] {
        switch sort {
        case .growth: return files.sorted { $0.growth > $1.growth }
        case .rate: return files.sorted { $0.rate > $1.rate }
        case .size: return files.sorted { $0.size > $1.size }
        case .disk: return files.sorted { (rank($0.volume), -$0.growth) < (rank($1.volume), -$1.growth) }
        }
    }

    private var sortedFolders: [DirEntry] {
        switch sort {
        case .growth, .rate: return folders.sorted { $0.growth > $1.growth }
        case .size: return folders.sorted { $0.size > $1.size }
        case .disk: return folders.sorted { (rank(m.volumeFor($0.path)), -$0.growth) < (rank(m.volumeFor($1.path)), -$1.growth) }
        }
    }

    private func select(_ f: FileEntry) {
        selected = f
        let p = f.path
        Task { history = await Task.detached { Database.shared.fileHistory(p) }.value }
    }
}

// MARK: - New files

struct NewFilesPage: View {
    @State private var days = 7.0
    @State private var minMB = 500.0
    @State private var files: [FileEntry] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("> new large files").font(Theme.titleFont).foregroundStyle(Theme.neon)
                Spacer()
                Picker("", selection: $days) { Text("24h").tag(1.0); Text("7d").tag(7.0); Text("30d").tag(30.0); Text("90d").tag(90.0) }.pickerStyle(.segmented).frame(width: 220)
                Picker("", selection: $minMB) { Text("≥ 100 MB").tag(100.0); Text("≥ 500 MB").tag(500.0); Text("≥ 1 GB").tag(1000.0); Text("≥ 5 GB").tag(5000.0) }.frame(width: 130)
            }
            HStack(spacing: 12) {
                MetricTile(icon: "sparkles", label: "New files", value: "\(files.count)", color: Theme.amber)
                MetricTile(icon: "sum", label: "Total size", value: Fmt.bytes(files.reduce(0) { $0 + $1.size }), color: Theme.magenta)
                MetricTile(icon: "crown", label: "Biggest", value: Fmt.bytes(files.map(\.size).max() ?? 0), sub: files.max { $0.size < $1.size }?.name ?? "", color: Theme.cyan)
            }
            if !files.isEmpty {
                let byDay = Dictionary(grouping: files) { Fmt.dayKey(Date(timeIntervalSince1970: $0.firstSeen)) }
                    .map { (day: $0.key, bytes: $0.value.reduce(0) { $0 + $1.size }) }.sorted { $0.day < $1.day }
                Chart(byDay, id: \.day) { d in
                    BarMark(x: .value("day", Fmt.dayFmt.date(from: d.day) ?? Date(), unit: .day), y: .value("GB", Double(d.bytes) / 1e9))
                        .foregroundStyle(LinearGradient(colors: [Theme.amber, Theme.magenta], startPoint: .bottom, endPoint: .top)).cornerRadius(2)
                }
                .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(Theme.neon.opacity(0.07)); AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
                .chartXAxis { AxisMarks { _ in AxisValueLabel(format: .dateTime.month().day()).foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
                .frame(height: 140).hud(Theme.amber)
            }
            LazyVStack(spacing: 1) {
                ForEach(files) { f in FileRow(f: f, showBorn: true) }
                if files.isEmpty { Text("No new files in this window.").font(Theme.mono(11)).foregroundStyle(Theme.dim).padding() }
            }.hud()
        }
        .task(id: "\(days)|\(minMB)") {
            let since = Date().timeIntervalSince1970 - days * 86400, mn = Int64(minMB * 1e6)
            files = await Task.detached { Database.shared.newFiles(since: since, limit: 500, minSize: mn) }.value
        }
    }
}

// MARK: - History

struct HistoryPage: View {
    let m = Monitor.shared
    @State private var days: [DayStat] = []
    @State private var span = 30
    @State private var vol = "internal"
    @State private var series: [VolumePoint] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("> history").font(Theme.titleFont).foregroundStyle(Theme.neon)
                Spacer()
                Picker("", selection: $vol) { ForEach(m.volumes) { v in Text(v.name).tag(v.id) } }.frame(width: 200)
                Picker("", selection: $span) { Text("14d").tag(14); Text("30d").tag(30); Text("90d").tag(90); Text("1y").tag(365) }.pickerStyle(.segmented).frame(width: 220)
            }
            let mine = days.filter { $0.volume == vol }
            let grew = mine.filter { $0.delta > 0 }.reduce(0) { $0 + $1.delta }
            let freed = mine.filter { $0.delta < 0 }.reduce(0) { $0 + $1.delta }
            HStack(spacing: 12) {
                MetricTile(icon: "arrow.up.right", label: "Added", value: Fmt.bytes(grew), sub: "over \(span)d", color: Theme.amber)
                MetricTile(icon: "arrow.down.right", label: "Freed", value: Fmt.bytes(-freed), sub: "over \(span)d", color: Theme.neon)
                MetricTile(icon: "plusminus", label: "Net", value: Fmt.signed(grew + freed), color: grew + freed > 0 ? Theme.amber : Theme.neon)
                MetricTile(icon: "chart.bar", label: "Avg / day", value: Fmt.signed(mine.isEmpty ? 0 : (grew + freed) / Int64(mine.count)), color: Theme.cyan)
                MetricTile(icon: "arrow.down.to.line", label: "Lowest free", value: Fmt.bytes(mine.map(\.minFree).min() ?? 0), color: Theme.red)
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(icon: "chart.xyaxis.line", text: "Free space")
                FreeSpaceChart(points: series).frame(height: 200)
            }.hud()
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(icon: "chart.bar.xaxis", text: "Storage used per day")
                    Chart(mine) { d in
                        BarMark(x: .value("day", Fmt.dayFmt.date(from: d.day) ?? Date(), unit: .day), y: .value("Δ GB", Double(d.delta) / 1e9))
                            .foregroundStyle(d.delta > 0 ? Theme.amber : Theme.neon).cornerRadius(2)
                    }
                    .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(Theme.neon.opacity(0.07)); AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
                    .chartXAxis { AxisMarks { _ in AxisValueLabel(format: .dateTime.month().day()).foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
                    .frame(height: 220)
                }.hud(Theme.amber)
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(icon: "square.grid.3x3.fill", text: "Daily growth heatmap")
                    Heatmap(days: mine, weeks: max(span / 7, 2))
                }.hud(Theme.magenta).frame(width: 400)
            }
            VStack(alignment: .leading, spacing: 4) {
                SectionTitle(icon: "tablecells", text: "Day by day")
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                    GridRow {
                        ForEach(["Day", "Used start", "Used end", "Change", "Lowest free", "Highest free"], id: \.self) {
                            Text($0.uppercased()).font(Theme.mono(9, .heavy)).foregroundStyle(Theme.faint)
                        }
                    }
                    ForEach(mine) { d in
                        GridRow {
                            Text(Fmt.day(d.day)).font(Theme.mono(11, .bold))
                            Text(Fmt.bytes(d.startUsed)).font(Theme.mono(11))
                            Text(Fmt.bytes(d.endUsed)).font(Theme.mono(11))
                            Text(Fmt.signed(d.delta)).font(Theme.mono(11, .bold)).foregroundStyle(d.delta > 0 ? Theme.amber : Theme.neon)
                            Text(Fmt.bytes(d.minFree)).font(Theme.mono(11))
                            Text(Fmt.bytes(d.maxFree)).font(Theme.mono(11)).foregroundStyle(Theme.dim)
                        }
                    }
                }
            }.hud()
        }
        .task(id: "\(span)|\(vol)") {
            let s = span, v = vol, now = Date().timeIntervalSince1970
            let r = await Task.detached { (Database.shared.days(count: s), Database.shared.volumeSeries(vol: v, from: now - Double(s) * 86400, to: now, buckets: 300)) }.value
            days = r.0; series = r.1
        }
    }
}

struct Heatmap: View {
    let days: [DayStat]
    let weeks: Int
    var body: some View {
        let map = Dictionary(days.map { ($0.day, $0.delta) }, uniquingKeysWith: { a, _ in a })
        let mx = Double(max(days.map { abs($0.delta) }.max() ?? 1, 1))
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let start = cal.date(byAdding: .day, value: -(weeks * 7 - 1), to: today)!
        let cols = min(weeks, 53)
        let cell: CGFloat = min(16, 360 / CGFloat(cols) - 2)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 2) {
                ForEach(0..<cols, id: \.self) { w in
                    VStack(spacing: 2) {
                        ForEach(0..<7, id: \.self) { d in
                            let date = cal.date(byAdding: .day, value: w * 7 + d, to: start)!
                            let key = Fmt.dayKey(date)
                            let v = map[key]
                            RoundedRectangle(cornerRadius: 2)
                                .fill(v == nil ? Color.white.opacity(0.04) : (v! > 0 ? Theme.amber : Theme.neon).opacity(0.2 + 0.8 * min(Double(abs(v!)) / mx, 1)))
                                .frame(width: cell, height: cell)
                                .help("\(Fmt.day(key)): \(v.map { Fmt.signed($0) } ?? "no data")")
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(Theme.amber).frame(width: 10, height: 10); Text("filled").font(Theme.mono(9)) }
                HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(Theme.neon).frame(width: 10, height: 10); Text("freed").font(Theme.mono(9)) }
            }.foregroundStyle(Theme.dim)
        }
    }
}

// MARK: - Events

struct EventsPage: View {
    @State private var kind = ""
    @State private var events: [StorageEvent] = []
    let kinds = [("", "All"), ("lowspace", "Low space"), ("burn", "Burn"), ("balloon", "Ballooning"), ("milestone", "Milestones"),
                 ("newfile", "New files"), ("hugedir", "Huge folders"), ("daily", "Daily reports"), ("scan", "Scans"), ("mount", "Mounts"), ("trash", "Trash")]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("> events").font(Theme.titleFont).foregroundStyle(Theme.neon)
                Spacer()
                Picker("", selection: $kind) { ForEach(kinds, id: \.0) { Text($0.1).tag($0.0) } }.frame(width: 200)
            }
            LazyVStack(spacing: 2) {
                ForEach(events) { e in EventRow(e: e) }
                if events.isEmpty { Text("No events.").font(Theme.mono(11)).foregroundStyle(Theme.dim).padding() }
            }.hud()
        }
        .task(id: "\(kind)|\(Monitor.shared.recentEvents.first?.id ?? 0)") {
            let k = kind.isEmpty ? nil : kind
            events = await Task.detached { Database.shared.events(since: 0, kind: k, limit: 1000) }.value
        }
    }
}
