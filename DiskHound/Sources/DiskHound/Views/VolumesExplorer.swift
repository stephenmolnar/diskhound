import SwiftUI
import Charts
import AppKit

// MARK: - Volumes

struct VolumesPage: View {
    let m = Monitor.shared
    @State private var known: [Database.KnownVolume] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("> volumes").font(Theme.titleFont).foregroundStyle(Theme.neon)
            ForEach(m.volumes) { v in VolumeCard(v: v) }
            let offline = known.filter { k in !m.volumes.contains { $0.id == k.id } }
            if !offline.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle(icon: "externaldrive.badge.xmark", text: "Known volumes · not connected", color: Theme.dim)
                    ForEach(offline, id: \.id) { k in
                        HStack {
                            Image(systemName: "externaldrive").foregroundStyle(Theme.faint)
                            Text(k.name).font(Theme.mono(12, .bold))
                            Text(k.fs).font(Theme.mono(10)).foregroundStyle(Theme.faint)
                            Spacer()
                            Text("\(Fmt.bytes(k.total)) · last seen \(Fmt.ago(k.lastSeen))").font(Theme.mono(10)).foregroundStyle(Theme.dim)
                        }
                    }
                }.hud(Theme.dim)
            }
        }
        .task { known = await Task.detached { Database.shared.knownVolumes() }.value }
    }
}

struct VolumeCard: View {
    let v: VolumeInfo
    let m = Monitor.shared
    @State private var range = 7.0
    @State private var series: [VolumePoint] = []
    @State private var days: [DayStat] = []
    @State private var cats: [CategoryStat] = []
    @State private var last: (end: Double, files: Int, bytes: Int64, duration: Double)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 18) {
                RingGauge(fraction: v.usedFraction, label: "used", value: Fmt.pct(v.usedFraction), sub: "\(Fmt.bytes(v.free)) free", size: 140)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: v.isInternal ? "internaldrive.fill" : "externaldrive.fill").foregroundStyle(Theme.neon)
                        Text(v.name).font(Theme.mono(20, .black))
                        Pill(text: v.fs.isEmpty ? "?" : v.fs, color: Theme.cyan)
                        if v.isInternal { Pill(text: "INTERNAL", color: Theme.violet) }
                        if v.scanning { Pill(text: "SCANNING \(Int(m.scan.fraction * 100))%", color: Theme.neon) }
                    }
                    Text(v.mount).font(Theme.mono(10)).foregroundStyle(Theme.faint)
                    CapacityBar(fraction: v.usedFraction, height: 12, segments: 60).padding(.vertical, 4)
                    Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 3) {
                        GridRow { stat("Capacity", Fmt.bytes(v.total)); stat("Used", Fmt.bytes(v.used)); stat("Free", Fmt.bytes(v.free)); stat("Free (no purgeable)", Fmt.bytes(v.rawFree)) }
                        GridRow { stat("Δ 24h", Fmt.signed(v.change24h)); stat("Δ 7d", Fmt.signed(v.change7d)); stat("Burn", Fmt.rate(v.burnPerHour)); stat("Full in", Fmt.eta(v.etaFullHours)) }
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    NeonButton(title: v.scanning ? "Scanning" : "Scan now", icon: "dot.radiowaves.left.and.right", busy: v.scanning) { m.enqueueScan(v.id) }
                    NeonButton(title: "Explore", icon: "square.grid.3x3.square", color: Theme.cyan) {
                        Nav.shared.explorerVolume = v.id; Nav.shared.explorerPath = ""; Nav.shared.page = .explorer
                    }
                    NeonButton(title: "Finder", icon: "folder", color: Theme.dim) { NSWorkspace.shared.open(URL(fileURLWithPath: v.mount)) }
                    if let last {
                        Text("scanned \(Fmt.ago(last.end))\n\(Fmt.count(last.files)) files in \(Fmt.duration(last.duration))")
                            .font(Theme.mono(9)).foregroundStyle(Theme.faint).multilineTextAlignment(.trailing)
                    } else {
                        Text("never scanned").font(Theme.mono(9)).foregroundStyle(Theme.faint)
                    }
                }
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SectionTitle(icon: "chart.xyaxis.line", text: "Used space")
                        Picker("", selection: $range) {
                            Text("24h").tag(1.0); Text("7d").tag(7.0); Text("30d").tag(30.0); Text("1y").tag(365.0)
                        }.pickerStyle(.segmented).frame(width: 200)
                    }
                    Chart(series) { p in
                        AreaMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), yStart: .value("lo", lowBound), yEnd: .value("used", Double(p.used) / 1e9))
                            .foregroundStyle(LinearGradient(colors: [Theme.cyan.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), y: .value("used", Double(p.used) / 1e9))
                            .foregroundStyle(Theme.cyan).interpolationMethod(.monotone)
                    }
                    .chartYScale(domain: lowBound...highBound)
                    .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(Theme.neon.opacity(0.07)); AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
                    .chartXAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(Theme.neon.opacity(0.04)); AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
                    .frame(height: 170)
                }
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle(icon: "chart.bar", text: "Daily change · 30d")
                    Chart(days) { d in
                        BarMark(x: .value("day", Fmt.dayFmt.date(from: d.day) ?? Date(), unit: .day), y: .value("Δ GB", Double(d.delta) / 1e9))
                            .foregroundStyle(d.delta > 0 ? Theme.amber : Theme.neon).cornerRadius(2)
                    }
                    .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(Theme.neon.opacity(0.07)); AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
                    .chartXAxis { AxisMarks { _ in AxisValueLabel(format: .dateTime.day()).foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
                    .frame(height: 170)
                }
                .frame(width: 330)
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle(icon: "chart.pie", text: "Categories")
                    CategoryDonut(cats: cats).scaleEffect(0.9, anchor: .topLeading)
                }
                .frame(width: 400)
            }
        }
        .hud(Theme.fillColor(v.usedFraction), padding: 18)
        .task(id: range) { await load() }
        .task(id: v.lastScan) { await load() }
    }

    private var lowBound: Double { max((Double(series.map(\.used).min() ?? 0) / 1e9) * 0.98, 0) }
    private var highBound: Double { max((Double(series.map(\.used).max() ?? 1) / 1e9) * 1.01, lowBound + 1) }

    private func stat(_ k: String, _ val: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(k.uppercased()).font(Theme.mono(8, .heavy)).foregroundStyle(Theme.faint)
            Text(val).font(Theme.mono(12, .bold))
        }
    }

    private func load() async {
        let id = v.id, now = Date().timeIntervalSince1970, r = range
        let res = await Task.detached {
            (Database.shared.volumeSeries(vol: id, from: now - r * 86400, to: now, buckets: 240),
             Database.shared.days(vol: id, count: 30), Database.shared.categories(vol: id), Database.shared.lastScan(vol: id))
        }.value
        series = res.0; days = res.1; cats = res.2; last = res.3
    }
}

// MARK: - Explorer (treemap)

struct ExplorerPage: View {
    @Bindable var nav = Nav.shared
    let m = Monitor.shared
    @State private var root: DirEntry?
    @State private var current: DirEntry?
    @State private var children: [DirEntry] = []
    @State private var hovered: String?
    @State private var topHere: [FileEntry] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("> explorer").font(Theme.titleFont).foregroundStyle(Theme.neon)
                Spacer()
                Picker("Volume", selection: $nav.explorerVolume) {
                    ForEach(m.volumes) { v in Text(v.name).tag(v.id) }
                }.frame(width: 240)
            }
            breadcrumb
            if root == nil {
                VStack(spacing: 10) {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 40)).foregroundStyle(Theme.neon)
                    if m.scan.running && m.scan.volume == nav.explorerVolume {
                        Text("First scan in progress — the map appears when it finishes.").font(Theme.mono(13))
                        ProgressView(value: m.scan.fraction).tint(Theme.neon).frame(width: 360)
                        Text("\(Fmt.count(m.scan.files)) files · \(Fmt.bytes(m.scan.bytes)) of ~\(Fmt.bytes(m.volumes.first { $0.id == nav.explorerVolume }?.used ?? 0)) · started \(Fmt.ago(m.scan.startedAt))")
                            .font(Theme.mono(11)).foregroundStyle(Theme.dim)
                        Text(Fmt.shortPath(m.scan.current)).font(Theme.mono(10)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle).frame(maxWidth: 700)
                    } else if m.scan.queued.contains(nav.explorerVolume) {
                        Text("Queued — scans automatically after \(m.scan.volumeName) finishes.").font(Theme.mono(13))
                    } else {
                        Text("No scan for this volume yet.").font(Theme.mono(13))
                        NeonButton(title: "Scan now", icon: "play.fill") { m.enqueueScan(nav.explorerVolume) }
                    }
                }.frame(maxWidth: .infinity).padding(40).hud()
            } else {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(icon: "square.grid.3x3.square", text: current.map { Fmt.shortPath($0.path) } ?? "",
                                     trailing: "\(Fmt.bytes(current?.size ?? 0)) · \(Fmt.count(current?.files ?? 0)) files")
                        Treemap(items: treemapItems, hovered: $hovered) { id in
                            if let d = children.first(where: { $0.path == id }) { drill(d) }
                        }
                        .frame(height: 520)
                        Text("Click a block to drill in · right-click for actions · folders under 20 MB below depth 2 are summarised as files")
                            .font(Theme.mono(9)).foregroundStyle(Theme.faint)
                    }.hud()
                    VStack(alignment: .leading, spacing: 6) {
                        SectionTitle(icon: "list.bullet", text: "Contents", trailing: "7d growth")
                        ScrollView {
                            VStack(spacing: 2) {
                                ForEach(children) { d in dirRow(d) }
                                if remainder > 0 {
                                    HStack {
                                        Image(systemName: "doc.on.doc").foregroundStyle(Theme.faint).frame(width: 18)
                                        Text("files & small folders").font(Theme.mono(11)).foregroundStyle(Theme.dim)
                                        Spacer()
                                        Text(Fmt.bytes(remainder)).font(Theme.mono(11, .bold))
                                    }.padding(.vertical, 4).padding(.horizontal, 6)
                                }
                            }
                        }.frame(height: 300)
                        if !topHere.isEmpty {
                            SectionTitle(icon: "doc.badge.ellipsis", text: "Largest files in here")
                            ForEach(topHere.prefix(6)) { f in FileRow(f: f) }
                        }
                    }.hud(Theme.cyan).frame(width: 420)
                }
            }
        }
        .task(id: "\(nav.explorerVolume)|\(m.volumes.first { $0.id == nav.explorerVolume }?.lastScan ?? 0)") { await loadRoot() }
    }

    private var remainder: Int64 { max((current?.size ?? 0) - children.reduce(0) { $0 + $1.size }, 0) }

    private var treemapItems: [TreemapItem] {
        var items = children.filter { $0.size > 0 }.map {
            TreemapItem(id: $0.path, label: $0.name, value: Double($0.size), sub: Fmt.bytes($0.size),
                        color: $0.growth > 100_000_000 ? Theme.amber : Theme.palette[abs($0.name.hashValue) % 6])
        }
        if remainder > 0 { items.append(TreemapItem(id: "__files", label: "files", value: Double(remainder), sub: Fmt.bytes(remainder), color: Theme.faint)) }
        return items
    }

    private var breadcrumb: some View {
        let parts = crumbs
        return HStack(spacing: 4) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                Button(p.label) { Task { await open(p.path) } }
                    .buttonStyle(.plain).font(Theme.mono(11, i == parts.count - 1 ? .bold : .regular))
                    .foregroundStyle(i == parts.count - 1 ? Theme.neon : Theme.cyan)
                if i < parts.count - 1 { Text("/").font(Theme.mono(11)).foregroundStyle(Theme.faint) }
            }
            Spacer()
            if let c = current {
                NeonButton(title: "Up", icon: "arrow.up", color: Theme.cyan) {
                    let parent = (c.path as NSString).deletingLastPathComponent
                    Task { await open(c.path == root?.path ? c.path : parent) }
                }
                NeonButton(title: "Reveal", icon: "folder", color: Theme.dim) { reveal(c.path) }
            }
        }
    }

    private var crumbs: [(label: String, path: String)] {
        guard let r = root, let c = current else { return [] }
        var out = [(label: m.volumes.first { $0.id == nav.explorerVolume }?.name ?? r.name, path: r.path)]
        guard c.path != r.path else { return out }
        let rel = c.path.hasPrefix(r.path) ? String(c.path.dropFirst(r.path.count)) : c.path
        var acc = r.path == "/" ? "" : r.path
        for comp in rel.split(separator: "/") {
            acc += "/" + comp
            out.append((label: String(comp), path: acc))
        }
        return out
    }

    private func dirRow(_ d: DirEntry) -> some View {
        let frac = Double(d.size) / Double(max(current?.size ?? 1, 1))
        return HStack(spacing: 8) {
            Image(systemName: "folder.fill").foregroundStyle(hovered == d.path ? Theme.neon : Theme.cyan).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).font(Theme.mono(11, .semibold)).lineLimit(1)
                GeometryReader { g in RoundedRectangle(cornerRadius: 1).fill(Theme.cyan.opacity(0.5)).frame(width: g.size.width * frac, height: 2) }.frame(height: 2)
            }
            Spacer()
            if d.growth != 0 { Text(Fmt.signed(d.growth)).font(Theme.mono(9)).foregroundStyle(d.growth > 0 ? Theme.amber : Theme.neon) }
            Text(Fmt.bytes(d.size)).font(Theme.mono(11, .bold)).frame(width: 74, alignment: .trailing)
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 4).fill(hovered == d.path ? Theme.neon.opacity(0.08) : .clear))
        .contentShape(Rectangle())
        .onHover { h in hovered = h ? d.path : nil }
        .onTapGesture { drill(d) }
        .contextMenu {
            Button("Reveal in Finder") { reveal(d.path) }
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(d.path, forType: .string) }
        }
    }

    private func reveal(_ p: String) {
        let disk = FileManager.default.fileExists(atPath: p) ? p : PathMap.dataRoot + p
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: disk)])
    }

    private func drill(_ d: DirEntry) { Task { await open(d.path) } }

    private func loadRoot() async {
        let vol = nav.explorerVolume
        let r = await Task.detached { Database.shared.dirRoot(vol: vol) }.value
        root = r
        guard let r else { current = nil; children = []; return }
        let target = nav.explorerPath.isEmpty ? r.path : nav.explorerPath
        nav.explorerPath = ""
        await open(target)
    }

    private func open(_ path: String) async {
        let vol = nav.explorerVolume
        // Walk up until we hit a folder recorded in the scan (deep small folders aren't stored).
        var p = path
        var found: DirEntry?
        while found == nil {
            let probe = p
            found = await Task.detached { Database.shared.dirSize(vol: vol, path: probe) }.value
            if found != nil || p == "/" || p.isEmpty || p == root?.path { break }
            p = (p as NSString).deletingLastPathComponent
        }
        guard let d = found ?? root else { return }
        let path = d.path
        let kids = await Task.detached { Database.shared.dirChildren(vol: vol, parent: path) }.value
        let prefix = path == "/" ? "/" : path + "/"
        let files = await Task.detached { Database.shared.topFiles(vol: vol, search: "", limit: 4000).filter { $0.path.hasPrefix(prefix) } }.value
        withAnimation(.spring(duration: 0.45)) {
            current = d; children = kids; topHere = Array(files.prefix(8))
        }
    }
}

// MARK: - Squarified treemap

struct TreemapItem: Identifiable { var id: String; var label: String; var value: Double; var sub: String; var color: Color }

struct Treemap: View {
    let items: [TreemapItem]
    @Binding var hovered: String?
    var onTap: (String) -> Void

    var body: some View {
        GeometryReader { g in
            let rects = Self.layout(items.sorted { $0.value > $1.value }, in: CGRect(origin: .zero, size: g.size))
            ZStack(alignment: .topLeading) {
                ForEach(rects, id: \.0.id) { item, r in
                    let hot = hovered == item.id
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(LinearGradient(colors: [item.color.opacity(hot ? 0.55 : 0.32), item.color.opacity(hot ? 0.25 : 0.10)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        RoundedRectangle(cornerRadius: 3).strokeBorder(item.color.opacity(hot ? 1 : 0.5), lineWidth: hot ? 1.5 : 0.8)
                        if r.width > 60 && r.height > 30 {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.label).font(Theme.mono(min(13, max(9, r.width / 14)), .bold)).lineLimit(1)
                                Text(item.sub).font(Theme.mono(9)).foregroundStyle(Theme.dim)
                            }.padding(5)
                        }
                    }
                    .frame(width: max(r.width - 2, 0), height: max(r.height - 2, 0))
                    .shadow(color: hot ? item.color.opacity(0.6) : .clear, radius: 8)
                    .offset(x: r.minX + 1, y: r.minY + 1)
                    .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovered = h ? item.id : (hovered == item.id ? nil : hovered) } }
                    .onTapGesture { onTap(item.id) }
                    .help("\(item.label) · \(item.sub)")
                }
            }
            .animation(.spring(duration: 0.5), value: items.map(\.id))
        }
    }

    static func layout(_ items: [TreemapItem], in rect: CGRect) -> [(TreemapItem, CGRect)] {
        let total = items.reduce(0) { $0 + $1.value }
        guard total > 0, rect.width > 0, rect.height > 0 else { return [] }
        let scale = Double(rect.width * rect.height) / total
        var out: [(TreemapItem, CGRect)] = []
        var remaining = items[...]
        var r = rect
        while !remaining.isEmpty {
            let short = Double(min(r.width, r.height))
            var row: [TreemapItem] = []
            var best = Double.infinity
            while let next = remaining.first {
                let candidate = row + [next]
                let w = worst(candidate.map { $0.value * scale }, side: short)
                if w <= best || row.isEmpty { row = candidate; best = w; remaining = remaining.dropFirst() } else { break }
            }
            let rowArea = row.reduce(0) { $0 + $1.value * scale }
            let thick = CGFloat(rowArea / short)
            var offset: CGFloat = 0
            for it in row {
                let len = CGFloat(it.value * scale) / max(thick, 0.0001)
                if r.width >= r.height {
                    out.append((it, CGRect(x: r.minX, y: r.minY + offset, width: thick, height: len)))
                } else {
                    out.append((it, CGRect(x: r.minX + offset, y: r.minY, width: len, height: thick)))
                }
                offset += len
            }
            if r.width >= r.height { r = CGRect(x: r.minX + thick, y: r.minY, width: r.width - thick, height: r.height) }
            else { r = CGRect(x: r.minX, y: r.minY + thick, width: r.width, height: r.height - thick) }
        }
        return out
    }

    private static func worst(_ areas: [Double], side: Double) -> Double {
        let s = areas.reduce(0, +)
        guard let mx = areas.max(), let mn = areas.min(), s > 0, mn > 0 else { return .infinity }
        return max(side * side * mx / (s * s), (s * s) / (side * side * mn))
    }
}
