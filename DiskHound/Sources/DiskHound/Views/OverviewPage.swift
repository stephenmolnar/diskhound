import SwiftUI
import Charts

struct OverviewPage: View {
    let m = Monitor.shared
    @State private var series: [VolumePoint] = []
    @State private var days: [DayStat] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            hero
            kpis
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(icon: "chart.xyaxis.line", text: "\(m.internalVolume?.name ?? "Internal") · free space 30 days", trailing: "min \(Fmt.bytes(series.map(\.free).min() ?? 0))")
                    FreeSpaceChart(points: series).frame(height: 190)
                }.hud()
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(icon: "terminal", text: "Live feed", color: Theme.cyan)
                    TerminalFeed(lines: 13)
                }.hud(Theme.cyan).frame(width: 430)
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(icon: "flame", text: "Hot files · growing right now", trailing: "\(m.hot.count) active", color: Theme.magenta)
                    if m.hot.isEmpty {
                        Text("No file over \(Int(Prefs.double("watchMinMB", 50))) MB has grown in the last 30 minutes.").font(Theme.mono(11)).foregroundStyle(Theme.dim).padding(.vertical, 8)
                    }
                    ForEach(m.hot.prefix(8)) { f in FileRow(f: f, showGrowth: true) }
                }.hud(Theme.magenta)
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(icon: "sparkles", text: "New large files · 7 days", trailing: "\(m.newLarge.count)", color: Theme.amber)
                    if m.newLarge.isEmpty { Text("Nothing new over 500 MB.").font(Theme.mono(11)).foregroundStyle(Theme.dim).padding(.vertical, 8) }
                    ForEach(m.newLarge.prefix(8)) { f in FileRow(f: f, showBorn: true) }
                }.hud(Theme.amber)
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(icon: "chart.pie", text: "What's eating the disk")
                    CategoryDonut(cats: m.categories)
                }.hud().frame(width: 420)
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(icon: "doc.badge.ellipsis", text: "Largest files", trailing: "\(Fmt.count(m.trackedFiles)) tracked")
                    let mx = m.topFiles.first?.size ?? 1
                    ForEach(m.topFiles.prefix(9)) { f in FileRow(f: f, maxSize: mx) }
                    if m.topFiles.isEmpty { Text("Waiting for the first scan…").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
                }.hud()
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(icon: "bell.badge", text: "Recent events", trailing: "\(m.events24h) in 24h")
                ForEach(m.recentEvents.filter { $0.kind != "scan" }.prefix(6)) { e in EventRow(e: e) }
                if m.recentEvents.isEmpty { Text("Quiet. No events yet.").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
            }.hud()
        }
        .task {
            guard let v = m.internalVolume else { return }
            let now = Date().timeIntervalSince1970
            let id = v.id
            let r = await Task.detached { (Database.shared.volumeSeries(vol: id, from: now - 30 * 86400, to: now, buckets: 240), Database.shared.days(vol: id, count: 30)) }.value
            series = r.0; days = r.1
        }
    }

    private var hero: some View {
        let v = m.internalVolume
        let crit = (v?.usedFraction ?? 0) > 0.95
        return HStack(alignment: .center, spacing: 26) {
            RadarSweep(volumes: m.volumes, blips: blips, size: 270, scanning: m.scan.running)
            VStack(alignment: .leading, spacing: 10) {
                GlitchText(text: crit ? "STORAGE CRITICAL" : m.hot.isEmpty ? "ALL QUIET" : "\(m.hot.count) FILE\(m.hot.count == 1 ? "" : "S") GROWING", size: 30, color: crit ? Theme.red : Theme.neon)
                if let v {
                    Text("\(v.name) · \(Fmt.bytes(v.free)) free of \(Fmt.bytes(v.total)) · \(Fmt.pct(v.usedFraction)) used")
                        .font(Theme.mono(13)).foregroundStyle(Theme.dim)
                }
                HStack(spacing: 18) {
                    ForEach(m.volumes.prefix(4)) { v in
                        RingGauge(fraction: v.usedFraction, label: v.name, value: Fmt.bytes(v.free), sub: "free", size: 118)
                    }
                }
                scanStatus
            }
            Spacer(minLength: 0)
        }
        .hud(crit ? Theme.red : Theme.neon, padding: 20)
    }

    private var scanStatus: some View {
        HStack(spacing: 10) {
            if m.scan.running {
                ProgressView(value: m.scan.fraction).tint(Theme.neon).frame(width: 180)
                Text("SCANNING \(m.scan.volumeName.uppercased()) · \(Fmt.count(m.scan.files)) files · \(Fmt.bytes(m.scan.bytes))")
                    .font(Theme.mono(10, .bold)).foregroundStyle(Theme.neon)
                Text(Fmt.shortPath(m.scan.current)).font(Theme.mono(9)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle)
                NeonButton(title: "Stop", icon: "stop.fill", color: Theme.red) { m.cancelScan() }
            } else {
                let last = m.volumes.map(\.lastScan).max() ?? 0
                Text("Last full scan \(Fmt.ago(last))").font(Theme.mono(10)).foregroundStyle(Theme.dim)
                NeonButton(title: "Scan all", icon: "dot.radiowaves.left.and.right") { for v in m.volumes { m.enqueueScan(v.id) } }
                NeonButton(title: "Report now", icon: "paperplane", color: Theme.cyan) { m.sendReportNow() }
            }
        }
    }

    private var blips: [RadarBlip] {
        var out: [RadarBlip] = []
        for f in m.hot.prefix(12) {
            let h = abs(f.path.hashValue)
            out.append(RadarBlip(id: "h" + f.path, angle: Double(h % 360), radius: 0.35 + Double(h % 50) / 100,
                                 color: Theme.growthColor(f.rate), size: CGFloat(5 + min(log10(max(f.rate, 10)) - 5, 6))))
        }
        for f in m.topFiles.prefix(10) {
            let h = abs(f.path.hashValue)
            out.append(RadarBlip(id: "t" + f.path, angle: Double(h % 360), radius: 0.2 + Double(h % 70) / 100, color: Theme.cyan.opacity(0.7), size: 3))
        }
        return out
    }

    private var kpis: some View {
        let v = m.internalVolume
        let burn = v?.burnPerHour ?? 0
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 6), spacing: 12) {
            MetricTile(icon: "internaldrive", label: "Free now", value: v.map { Fmt.bytes($0.free) } ?? "—",
                       sub: v.map { "\(Fmt.bytes($0.rawFree)) w/o purgeable" } ?? "", color: Theme.fillColor(v?.usedFraction ?? 0))
            MetricTile(icon: "plusminus", label: "Used Δ 24h", value: Fmt.signed(v?.change24h ?? 0),
                       sub: "7d \(Fmt.signed(v?.change7d ?? 0))", color: (v?.change24h ?? 0) > 1_000_000_000 ? Theme.amber : Theme.neon)
            MetricTile(icon: "flame", label: "Burn rate", value: Fmt.rate(burn), sub: "last hour", color: Theme.growthColor(burn))
            MetricTile(icon: "hourglass", label: "Full in", value: Fmt.eta(v?.etaFullHours), sub: "at current trend",
                       color: (v?.etaFullHours ?? .infinity) < 72 ? Theme.red : Theme.cyan)
            MetricTile(icon: "doc.on.doc", label: "Large files", value: Fmt.count(m.trackedFiles), sub: "≥ \(Int(Prefs.double("trackMinMB", 100))) MB tracked", color: Theme.violet)
            MetricTile(icon: "bell", label: "Events 24h", value: "\(m.events24h)", sub: "\(Fmt.count(m.watchedEvents)) fs events seen", color: m.events24h > 0 ? Theme.amber : Theme.neon)
        }
    }
}

struct FreeSpaceChart: View {
    let points: [VolumePoint]
    var body: some View {
        Chart(points) { p in
            AreaMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), y: .value("free", Double(p.free) / 1e9))
                .foregroundStyle(LinearGradient(colors: [Theme.neon.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), y: .value("free", Double(p.free) / 1e9))
                .foregroundStyle(Theme.neon).lineStyle(StrokeStyle(lineWidth: 2)).interpolationMethod(.monotone)
        }
        .chartYAxisLabel("GB free", alignment: .topLeading)
        .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(Theme.neon.opacity(0.07)); AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
        .chartXAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(Theme.neon.opacity(0.04)); AxisValueLabel(format: .dateTime.month().day()).foregroundStyle(Theme.faint).font(Theme.mono(9)) } }
        .overlay { if points.count < 2 { Text("Collecting samples — history builds up every minute.").font(Theme.mono(11)).foregroundStyle(Theme.dim) } }
    }
}

struct CategoryDonut: View {
    let cats: [CategoryStat]
    @State private var selected: String?
    var body: some View {
        let total = max(cats.reduce(0) { $0 + $1.bytes }, 1)
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Chart(cats) { c in
                    SectorMark(angle: .value("bytes", c.bytes), innerRadius: .ratio(0.62), angularInset: 1.5)
                        .foregroundStyle(Theme.categoryColor(c.name))
                        .opacity(selected == nil || selected == c.name ? 1 : 0.3)
                        .cornerRadius(3)
                }
                .frame(width: 170, height: 170)
                VStack(spacing: 1) {
                    let sel = cats.first { $0.name == selected }
                    Text(Fmt.bytes(sel?.bytes ?? total)).font(Theme.mono(15, .black))
                    Text((sel?.name ?? "scanned").uppercased()).font(Theme.mono(8, .bold)).foregroundStyle(Theme.dim)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(cats.prefix(11)) { c in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Theme.categoryColor(c.name)).frame(width: 8, height: 8)
                        Text(c.name).font(Theme.mono(10)).lineLimit(1)
                        Spacer()
                        Text(Fmt.bytes(c.bytes)).font(Theme.mono(10, .bold))
                        Text(String(format: "%2.0f%%", Double(c.bytes) / Double(total) * 100)).font(Theme.mono(9)).foregroundStyle(Theme.faint).frame(width: 30, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                    .onHover { h in withAnimation(.snappy) { selected = h ? c.name : nil } }
                }
            }
        }
        .overlay { if cats.isEmpty { Text("Runs after the first scan").font(Theme.mono(11)).foregroundStyle(Theme.dim) } }
    }
}
