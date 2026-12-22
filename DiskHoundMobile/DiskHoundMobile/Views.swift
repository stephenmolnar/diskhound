import SwiftUI
import Charts

struct RootView: View {
    let c = Client.shared
    @Bindable var router = AppRouter.shared

    var body: some View {
        ZStack {
            MatrixBackground(intensity: 0.7)
            if c.paired {
                TabView(selection: $router.tab) {
                    LiveTab().tag(0).tabItem { Label("Live", systemImage: "scope") }
                    FilesTab().tag(1).tabItem { Label("Files", systemImage: "doc.badge.ellipsis") }
                    HistoryTab().tag(2).tabItem { Label("History", systemImage: "chart.xyaxis.line") }
                    EventsTab().tag(3).tabItem { Label("Events", systemImage: "bell.badge") }
                    SettingsTab().tag(4).tabItem { Label("Settings", systemImage: "gearshape") }
                }
                .tint(Theme.neon)
            } else {
                PairView()
            }
        }
        .foregroundStyle(Theme.text)
    }
}

struct Page<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }.padding(14)
            }
            .scrollContentBackground(.hidden)
            .background(MatrixBackground(intensity: 0.6))
            .navigationTitle(title)
            .toolbarBackground(Theme.void.opacity(0.9), for: .navigationBar)
            .refreshable { await Client.shared.pollStatus(); await Client.shared.refreshAll() }
        }
    }
}

// MARK: - Pairing

struct PairView: View {
    let c = Client.shared
    @State private var code = ""
    @State private var chosen: Int?
    @State private var manualHost = ""
    @State private var manualPort = "47950"
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                RadarSweep(volumes: [], blips: [], size: 200, scanning: true).padding(.top, 40)
                GlitchText(text: "DiskHound", size: 34)
                Text("Pair with DiskHound on your Mac for live storage telemetry, ballooning-file alerts and daily reports.")
                    .multilineTextAlignment(.center).foregroundStyle(Theme.dim).font(Theme.mono(13))
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(icon: "desktopcomputer", text: "Macs on this network")
                    if c.discovered.isEmpty {
                        HStack { ProgressView(); Text("Searching…").foregroundStyle(Theme.dim) }.font(Theme.mono(12))
                    }
                    ForEach(Array(c.discovered.enumerated()), id: \.offset) { i, d in
                        Button { chosen = i } label: {
                            HStack {
                                Image(systemName: chosen == i ? "checkmark.circle.fill" : "circle").foregroundStyle(Theme.neon)
                                VStack(alignment: .leading) {
                                    Text(d.name).font(Theme.mono(13, .bold))
                                    Text(d.host.isEmpty ? "peer-to-peer only" : "\(d.host):\(d.port)").font(Theme.mono(10)).foregroundStyle(Theme.dim)
                                }
                                Spacer()
                            }
                        }.buttonStyle(.plain)
                    }
                    DisclosureGroup("Enter address manually") {
                        TextField("192.168.0.x", text: $manualHost).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                        TextField("port", text: $manualPort).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                    }.tint(Theme.neon).font(Theme.mono(12))
                }.hud()
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(icon: "number", text: "Pairing code (Mac → Settings)")
                    TextField("000000", text: $code).keyboardType(.numberPad)
                        .font(Theme.mono(34, .black)).multilineTextAlignment(.center).foregroundStyle(Theme.neon)
                        .padding(10).background(RoundedRectangle(cornerRadius: 6).fill(Theme.void))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.neon.opacity(0.4)))
                    if let error { Text(error).foregroundStyle(Theme.red).font(Theme.mono(12)) }
                    NeonButton(title: "Pair", icon: "link", busy: busy) { Task { await pair() } }.frame(maxWidth: .infinity)
                }.hud()
            }.padding(20)
        }
        .onAppear { c.startDiscovery(); if c.discovered.count == 1 { chosen = 0 } }
    }

    private func pair() async {
        busy = true; defer { busy = false }
        var host = manualHost, port = Int(manualPort) ?? 47950, name = manualHost
        if let i = chosen ?? (c.discovered.count == 1 ? 0 : nil), i < c.discovered.count, manualHost.isEmpty {
            host = c.discovered[i].host; port = c.discovered[i].port; name = c.discovered[i].name
        }
        guard !host.isEmpty || !name.isEmpty else { error = "Pick a Mac or enter its address."; return }
        error = await c.pair(host: host, port: port, name: name, code: code.trimmingCharacters(in: .whitespaces))
    }
}

// MARK: - Live

struct LiveTab: View {
    let c = Client.shared
    var body: some View {
        Page(title: "Live") {
            if let s = c.snap {
                let v = s.volumes.first { $0.isInternal } ?? s.volumes.first
                VStack(spacing: 10) {
                    HStack(spacing: 14) {
                        RadarSweep(volumes: s.volumes, blips: blips(s), size: 150, scanning: s.scan.running)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(headline(s)).font(Theme.mono(16, .black)).foregroundStyle((v?.usedFraction ?? 0) > 0.95 ? Theme.red : Theme.neon)
                            if let v {
                                Text("\(Fmt.bytes(v.free))").font(Theme.mono(26, .black)).contentTransition(.numericText())
                                Text("free on \(v.name)").font(Theme.mono(10)).foregroundStyle(Theme.dim)
                                Text("24h \(Fmt.signed(v.change24h)) · \(Fmt.rate(v.burnPerHour))").font(Theme.mono(10)).foregroundStyle(Theme.growthColor(v.burnPerHour))
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    if s.scan.running {
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: s.scan.fraction).tint(Theme.neon)
                            Text("scanning \(s.scan.volumeName) · \(Fmt.count(s.scan.files)) files · \(Fmt.bytes(s.scan.bytes))").font(Theme.mono(9)).foregroundStyle(Theme.neon)
                        }
                    }
                }.hud(connectionColor)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    MetricTile(icon: "hourglass", label: "Full in", value: Fmt.eta(v?.etaFullHours), color: (v?.etaFullHours ?? .infinity) < 72 ? Theme.red : Theme.cyan)
                    MetricTile(icon: "plusminus", label: "Used Δ 7d", value: Fmt.signed(v?.change7d ?? 0), color: Theme.amber)
                    MetricTile(icon: "doc.on.doc", label: "Large files", value: Fmt.count(s.trackedFiles), color: Theme.violet)
                    MetricTile(icon: "bell", label: "Events 24h", value: "\(s.events24h)", color: s.events24h > 0 ? Theme.amber : Theme.neon)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(icon: "externaldrive.connected.to.line.below", text: "Volumes")
                    ForEach(s.volumes) { v in VolumeMini(v: v) }
                }.hud()

                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle(icon: "flame", text: "Growing right now", trailing: "\(s.hot.count)", color: Theme.magenta)
                    if s.hot.isEmpty { Text("Nothing is ballooning.").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
                    ForEach(s.hot.prefix(6)) { f in MobileFileRow(f: f, mode: .growth) }
                }.hud(Theme.magenta)

                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle(icon: "sparkles", text: "New large files", color: Theme.amber)
                    if s.newLarge.isEmpty { Text("Nothing new.").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
                    ForEach(s.newLarge.prefix(5)) { f in MobileFileRow(f: f, mode: .born) }
                }.hud(Theme.amber)

                if !s.categories.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(icon: "chart.pie", text: "What's eating the disk")
                        Chart(s.categories) { cat in
                            SectorMark(angle: .value("b", cat.bytes), innerRadius: .ratio(0.6), angularInset: 1.5)
                                .foregroundStyle(Theme.categoryColor(cat.name)).cornerRadius(3)
                        }.frame(height: 170)
                        ForEach(s.categories.prefix(6)) { cat in
                            HStack {
                                RoundedRectangle(cornerRadius: 2).fill(Theme.categoryColor(cat.name)).frame(width: 8, height: 8)
                                Text(cat.name).font(Theme.mono(11)); Spacer(); Text(Fmt.bytes(cat.bytes)).font(Theme.mono(11, .bold))
                            }
                        }
                    }.hud()
                }

                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle(icon: "bell.badge", text: "Recent events")
                    ForEach(s.recentEvents.filter { $0.kind != "scan" }.prefix(5)) { e in MobileEventRow(e: e) }
                }.hud()
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(c.lastError.isEmpty ? "Connecting to \(c.macName)…" : c.lastError).font(Theme.mono(12)).foregroundStyle(Theme.dim)
                }.frame(maxWidth: .infinity).padding(40).hud()
            }
        }
    }

    private var connectionColor: Color { c.connected ? Theme.neon : Theme.red }
    private func headline(_ s: LiveSnapshot) -> String {
        if (s.volumes.first { $0.isInternal }?.usedFraction ?? 0) > 0.95 { return "STORAGE CRITICAL" }
        return s.hot.isEmpty ? "ALL QUIET" : "\(s.hot.count) GROWING"
    }
    private func blips(_ s: LiveSnapshot) -> [RadarBlip] {
        s.hot.prefix(10).map { f in
            let h = abs(f.path.hashValue)
            return RadarBlip(id: f.path, angle: Double(h % 360), radius: 0.35 + Double(h % 50) / 100, color: Theme.growthColor(f.rate), size: 5)
        }
    }
}

struct VolumeMini: View {
    let v: VolumeInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: v.isInternal ? "internaldrive" : "externaldrive").foregroundStyle(Theme.neon)
                Text(v.name).font(Theme.mono(12, .bold))
                if v.scanning { Pill(text: "SCAN") }
                Spacer()
                Text("\(Fmt.bytes(v.free)) free").font(Theme.mono(11, .bold)).foregroundStyle(Theme.fillColor(v.usedFraction))
            }
            CapacityBar(fraction: v.usedFraction, height: 8, segments: 30)
            HStack {
                Text("\(Fmt.pct(v.usedFraction)) of \(Fmt.bytes(v.total))")
                Spacer()
                Text("24h \(Fmt.signed(v.change24h))")
            }.font(Theme.mono(9)).foregroundStyle(Theme.dim)
        }
    }
}

struct MobileFileRow: View {
    enum Mode { case size, growth, born }
    let f: FileEntry
    var mode: Mode = .size
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: Category.icon(f.category)).font(.system(size: 11)).foregroundStyle(Theme.categoryColor(f.category))
                .frame(width: 24, height: 24).background(RoundedRectangle(cornerRadius: 5).fill(Theme.categoryColor(f.category).opacity(0.12)))
            VStack(alignment: .leading, spacing: 1) {
                Text(f.name).font(Theme.mono(11, .semibold)).lineLimit(1).truncationMode(.middle)
                Text(Fmt.shortPath(f.folder)).font(Theme.mono(8)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 4)
            if let s = f.spark, s.count > 2, mode == .growth { Sparkline(values: s, color: Theme.growthColor(f.rate)).frame(width: 44, height: 16) }
            VStack(alignment: .trailing, spacing: 1) {
                Text(Fmt.bytes(f.size)).font(Theme.mono(11, .black))
                switch mode {
                case .growth: Text(Fmt.signed(f.growth)).font(Theme.mono(9, .bold)).foregroundStyle(Theme.growthColor(f.rate))
                case .born: Text(Fmt.ago(f.firstSeen)).font(Theme.mono(9)).foregroundStyle(Theme.dim)
                case .size: EmptyView()
                }
            }
        }
        .padding(.vertical, 2)
        .contextMenu { Button("Copy path") { UIPasteboard.general.string = f.path } }
    }
}

struct MobileEventRow: View {
    let e: StorageEvent
    @State private var expanded = false
    var body: some View {
        let c = Theme.severity(e.severity)
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(c).frame(width: 8, height: 8).shadow(color: c, radius: 3).padding(.top, 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.title).font(Theme.mono(12, .bold))
                    Text(expanded ? e.detail : (e.detail.components(separatedBy: "\n").first ?? "")).font(Theme.mono(10)).foregroundStyle(Theme.dim)
                        .lineLimit(expanded ? nil : 2)
                }
                Spacer()
                Text(Fmt.dt(e.ts)).font(Theme.mono(9)).foregroundStyle(Theme.faint)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
    }
}

// MARK: - Files

struct FilesTab: View {
    @Bindable var c = Client.shared
    @State private var mode = 0
    @State private var selected: FileEntry?
    @State private var history: [VolumePoint] = []
    var body: some View {
        Page(title: "Files") {
            Picker("", selection: $mode) { Text("Largest").tag(0); Text("Growing").tag(1); Text("New").tag(2); Text("Folders").tag(3) }.pickerStyle(.segmented)
            if mode == 1 {
                Picker("", selection: $c.growHours) { Text("1h").tag(1.0); Text("24h").tag(24.0); Text("7d").tag(168.0); Text("30d").tag(720.0) }.pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 4) {
                switch mode {
                case 0: ForEach(c.topFiles) { f in MobileFileRow(f: f).onTapGesture { select(f) } }
                case 1:
                    if c.growing.isEmpty { Text("No growth recorded in this window.").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
                    ForEach(c.growing) { f in MobileFileRow(f: f, mode: .growth).onTapGesture { select(f) } }
                case 2:
                    if c.newFiles.isEmpty { Text("No new large files this week.").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
                    ForEach(c.newFiles) { f in MobileFileRow(f: f, mode: .born).onTapGesture { select(f) } }
                default:
                    if c.folders.isEmpty { Text("Folder growth appears after scans on two different days.").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
                    ForEach(c.folders) { d in
                        HStack {
                            Image(systemName: "folder.fill").foregroundStyle(Theme.cyan)
                            VStack(alignment: .leading) {
                                Text(d.name).font(Theme.mono(11, .bold))
                                Text(Fmt.shortPath(d.path)).font(Theme.mono(8)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.head)
                            }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text(Fmt.signed(d.growth)).font(Theme.mono(11, .bold)).foregroundStyle(d.growth > 0 ? Theme.amber : Theme.neon)
                                Text(Fmt.bytes(d.size)).font(Theme.mono(9)).foregroundStyle(Theme.dim)
                            }
                        }.padding(.vertical, 2)
                    }
                }
            }.hud()
        }
        .sheet(item: $selected) { f in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(f.name).font(Theme.mono(16, .black))
                        Text(f.path).font(Theme.mono(10)).foregroundStyle(Theme.cyan).textSelection(.enabled)
                        HStack {
                            MetricTile(icon: "internaldrive", label: "Size", value: Fmt.bytes(f.size))
                            MetricTile(icon: Category.icon(f.category), label: "Kind", value: f.category, color: Theme.categoryColor(f.category))
                        }
                        Chart(history) { p in
                            LineMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), y: .value("GB", Double(p.used) / 1e9)).foregroundStyle(Theme.amber).interpolationMethod(.stepEnd)
                            PointMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), y: .value("GB", Double(p.used) / 1e9)).foregroundStyle(Theme.amber).symbolSize(14)
                        }
                        .frame(height: 200).hud(Theme.amber)
                        Text("\(history.count) size samples").font(Theme.mono(10)).foregroundStyle(Theme.dim)
                    }.padding()
                }
                .background(Theme.night)
                .navigationTitle("File").navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
            .task { history = await c.fileHistory(f.path) }
        }
    }
    private func select(_ f: FileEntry) { history = []; selected = f }
}

// MARK: - History

struct HistoryTab: View {
    @Bindable var c = Client.shared
    var body: some View {
        Page(title: "History") {
            let vols = c.snap?.volumes ?? []
            Picker("", selection: $c.historyVolume) { ForEach(vols) { v in Text(v.name).tag(v.id) } }.pickerStyle(.menu).tint(Theme.neon)
            Picker("", selection: $c.historyHours) { Text("24h").tag(24.0); Text("7d").tag(168.0); Text("30d").tag(720.0); Text("1y").tag(8760.0) }.pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(icon: "chart.xyaxis.line", text: "Free space")
                Chart(c.series) { p in
                    AreaMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), y: .value("GB", Double(p.free) / 1e9))
                        .foregroundStyle(LinearGradient(colors: [Theme.neon.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)).interpolationMethod(.monotone)
                    LineMark(x: .value("t", Date(timeIntervalSince1970: p.ts)), y: .value("GB", Double(p.free) / 1e9))
                        .foregroundStyle(Theme.neon).interpolationMethod(.monotone)
                }
                .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(Theme.neon.opacity(0.08)); AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(8)) } }
                .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(8)) } }
                .frame(height: 200)
            }.hud()
            let days = c.daily.filter { $0.volume == c.historyVolume }
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(icon: "chart.bar", text: "Used per day")
                Chart(days) { d in
                    BarMark(x: .value("day", Fmt.dayFmt.date(from: d.day) ?? Date(), unit: .day), y: .value("GB", Double(d.delta) / 1e9))
                        .foregroundStyle(d.delta > 0 ? Theme.amber : Theme.neon).cornerRadius(2)
                }
                .chartYAxis { AxisMarks(position: .leading) { _ in AxisValueLabel().foregroundStyle(Theme.faint).font(Theme.mono(8)) } }
                .chartXAxis { AxisMarks { _ in AxisValueLabel(format: .dateTime.day()).foregroundStyle(Theme.faint).font(Theme.mono(8)) } }
                .frame(height: 160)
            }.hud(Theme.amber)
            VStack(alignment: .leading, spacing: 4) {
                SectionTitle(icon: "tablecells", text: "Day by day")
                ForEach(days) { d in
                    HStack {
                        Text(Fmt.day(d.day)).font(Theme.mono(11, .bold))
                        Spacer()
                        Text("min free \(Fmt.bytes(d.minFree))").font(Theme.mono(9)).foregroundStyle(Theme.dim)
                        Text(Fmt.signed(d.delta)).font(Theme.mono(11, .bold)).foregroundStyle(d.delta > 0 ? Theme.amber : Theme.neon).frame(width: 90, alignment: .trailing)
                    }
                }
            }.hud()
        }
    }
}

// MARK: - Events

struct EventsTab: View {
    let c = Client.shared
    var body: some View {
        Page(title: "Events") {
            VStack(alignment: .leading, spacing: 4) {
                if c.events.isEmpty { Text("No events.").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
                ForEach(c.events) { e in MobileEventRow(e: e) }
            }.hud()
        }
    }
}

// MARK: - Settings

struct SettingsTab: View {
    let c = Client.shared
    @State private var scanSent = false
    var body: some View {
        Page(title: "Settings") {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(icon: "desktopcomputer", text: "Paired Mac")
                Row(k: "Name", v: c.macName)
                Row(k: "Paired", v: c.autoPaired ? "automatically (installed from this Mac)" : "with code")
                Row(k: "Address", v: "\(c.host):\(c.port)")
                Row(k: "Connected via", v: c.route.isEmpty ? "—" : c.route, color: c.route.hasPrefix("Peer") ? Theme.amber : Theme.neon)
                Row(k: "Status", v: c.connected ? "Connected" : "Unreachable", color: c.connected ? Theme.neon : Theme.red)
                Row(k: "Last contact", v: c.lastOK.map { Fmt.ago($0.timeIntervalSince1970) } ?? "never")
                Button("Unpair", role: .destructive) { c.unpair() }.font(Theme.mono(12)).padding(.top, 6)
            }.hud()
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(icon: "bell.badge", text: "Push notifications")
                Row(k: "Device token", v: c.pushToken.isEmpty ? "not registered" : "…" + c.pushToken.suffix(10))
                Row(k: "Registered with Mac", v: c.pushRegistered ? "Yes" : "Pending")
                Text("Pushes cover low space, drives filling fast, ballooning files, size milestones, new large files and a daily report. Configure rules on the Mac.")
                    .font(Theme.mono(10)).foregroundStyle(Theme.dim)
                HStack {
                    NeonButton(title: "Test push", icon: "paperplane.fill") { Task { await c.testPush() } }
                    NeonButton(title: scanSent ? "Queued" : "Scan now", icon: "dot.radiowaves.left.and.right", color: Theme.cyan) {
                        Task { await c.scanAll(); scanSent = true }
                    }
                }
            }.hud(Theme.cyan)
        }
    }
}
