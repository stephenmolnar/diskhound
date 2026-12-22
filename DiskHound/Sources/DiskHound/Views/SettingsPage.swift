import SwiftUI
import AppKit

struct SettingsPage: View {
    let m = Monitor.shared
    let api = APIServer.shared
    @AppStorage("notifyLocal") var notifyLocal = true
    @AppStorage("notifyPush") var notifyPush = true
    @AppStorage("notifyLowSpace") var notifyLow = true
    @AppStorage("notifyGrowth") var notifyGrowth = true
    @AppStorage("notifyNewFiles") var notifyNew = true
    @AppStorage("notifyMounts") var notifyMounts = true
    @AppStorage("pushMounts") var pushMounts = false
    @AppStorage("dailyReport") var daily = true
    @AppStorage("dailyReportHour") var dailyHour = 9
    @AppStorage("lowFreeGB") var lowGB = 25.0
    @AppStorage("lowFreePct") var lowPct = 5.0
    @AppStorage("burnAlertGB") var burnGB = 5.0
    @AppStorage("balloonMBperMin") var balloon = 100.0
    @AppStorage("newFileAlertGB") var newGB = 2.0
    @AppStorage("trackMinMB") var trackMB = 100.0
    @AppStorage("watchMinMB") var watchMB = 50.0
    @AppStorage("scanHour") var scanHour = 3
    @AppStorage("scanExternals") var scanExternals = true
    @AppStorage("sampleRetentionDays") var retention = 120
    @AppStorage("excludes") var excludes = ""
    @AppStorage("apns.production") var apnsProd = false
    @State private var stats = Database.Stats()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("> settings").font(Theme.titleFont).foregroundStyle(Theme.neon)
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(icon: "iphone.radiowaves.left.and.right", text: "Pair iPhone")
                    Text("Open DiskHound on your iPhone and enter:").font(Theme.mono(11)).foregroundStyle(Theme.dim)
                    HStack(spacing: 6) {
                        ForEach(Array(api.pairCode.enumerated()), id: \.offset) { _, ch in
                            Text(String(ch)).font(Theme.mono(28, .black)).foregroundStyle(Theme.neon).frame(width: 38, height: 50)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.void))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.neon.opacity(0.5)))
                                .shadow(color: Theme.neon.opacity(0.4), radius: 6)
                        }
                        Button { api.rotatePairCode() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).padding(.leading, 6)
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { t in
                        let left = api.pairLockedUntil.timeIntervalSince(t.date)
                        Text(left > 0 ? "Locked after 5 wrong codes. Try again in \(Fmt.duration(left))." : "Works only while this page is open.")
                            .font(Theme.mono(9)).foregroundStyle(left > 0 ? Theme.red : Theme.faint)
                    }
                    Row(k: "API", v: "http://\(NetFacts.lanIP):\(api.port)")
                    Row(k: "Bonjour", v: APIServer.serviceType)
                    Row(k: "Requests served", v: "\(api.requests)")
                    Row(k: "Last client", v: "\(api.lastClient) · \(Fmt.ago(api.lastClientAt))")
                }.hud()
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(icon: "bell.badge", text: "Push notifications")
                    Row(k: "Paired phones", v: "\(Notifier.shared.tokens.count)")
                    ForEach(Notifier.shared.tokens.sorted(by: { $0.key < $1.key }), id: \.key) { t, n in Row(k: n, v: "…" + t.suffix(8)) }
                    Row(k: "APNs key", v: Notifier.shared.keyStatus, color: Notifier.shared.keyAvailable ? Theme.neon : Theme.red)
                    Row(k: "Gateway", v: Notifier.shared.host)
                    Toggle("Production APNs (TestFlight builds)", isOn: $apnsProd)
                    HStack {
                        NeonButton(title: "Send test push", icon: "paperplane.fill") { Notifier.shared.sendTest() }
                        NeonButton(title: "Send daily report now", icon: "doc.text", color: Theme.cyan) { m.sendReportNow() }
                    }
                    ForEach(Array(Notifier.shared.log.prefix(5).enumerated()), id: \.offset) { _, l in
                        Text("\(Fmt.t(l.0.timeIntervalSince1970))  \(l.1)").font(Theme.mono(9)).foregroundStyle(Theme.faint)
                    }
                }.hud(Theme.cyan)
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(icon: "bell", text: "Alerts")
                    Toggle("Mac banners", isOn: $notifyLocal)
                    Toggle("iPhone pushes", isOn: $notifyPush)
                    Toggle("Low space & fast-filling volumes", isOn: $notifyLow)
                    Toggle("Ballooning files & size milestones", isOn: $notifyGrowth)
                    Toggle("New large files", isOn: $notifyNew)
                    Toggle("Drive connected / ejected (Mac)", isOn: $notifyMounts)
                    Toggle("…and push mounts to iPhone", isOn: $pushMounts).disabled(!notifyMounts)
                    Toggle("Daily report", isOn: $daily)
                    Stepper("Daily report at \(dailyHour):00", value: $dailyHour, in: 0...23)
                }.hud()
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(icon: "dial.medium", text: "Thresholds", color: Theme.amber)
                    Stepper("Low space below \(Int(lowGB)) GB", value: $lowGB, in: 5...500, step: 5)
                    Stepper("…or below \(Int(lowPct))% of capacity", value: $lowPct, in: 1...30)
                    Stepper("Fast-fill alert: ≥ \(Int(burnGB)) GB in 15 min", value: $burnGB, in: 1...100)
                    Stepper("Ballooning: ≥ \(Int(balloon)) MB/min", value: $balloon, in: 10...2000, step: 10)
                    Stepper("New-file alert: ≥ \(newGB, specifier: "%.0f") GB", value: $newGB, in: 1...100)
                    Text("Low-space alerts escalate at the threshold, half of it and a fifth of it.").font(Theme.mono(9)).foregroundStyle(Theme.faint)
                }.hud(Theme.amber)
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(icon: "dot.radiowaves.left.and.right", text: "Scanning & watching", color: Theme.violet)
                    Stepper("Track files ≥ \(Int(trackMB)) MB", value: $trackMB, in: 10...5000, step: 10)
                    Stepper("Watch live writes ≥ \(Int(watchMB)) MB", value: $watchMB, in: 5...2000, step: 5)
                        .onChange(of: watchMB) { _, v in Watcher.shared.minSize = Int64(v * 1e6) }
                    Stepper("Nightly scan at \(scanHour):00", value: $scanHour, in: 0...23)
                    Toggle("Scan external drives", isOn: $scanExternals)
                    Stepper("Keep per-minute samples \(retention) days", value: $retention, in: 14...730, step: 7)
                    Text("Excluded paths (one per line)").font(Theme.mono(10)).foregroundStyle(Theme.dim)
                    TextEditor(text: $excludes).font(Theme.mono(10)).frame(height: 60).scrollContentBackground(.hidden)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.void))
                        .onChange(of: excludes) { _, _ in Watcher.shared.ignore = [Database.supportDir.path] + Prefs.excludes }
                }.hud(Theme.violet)
            }
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(icon: "terminal", text: "Agent API", trailing: "localhost only", color: Theme.magenta)
                Row(k: "Endpoint", v: "http://127.0.0.1:\(AgentAPI.port)/v1/summary", color: AgentAPI.shared.running ? Theme.neon : Theme.red)
                Row(k: "Token file", v: AgentAPI.tokenURL.path)
                Row(k: "Catalog", v: "GET /v1/help")
                Row(k: "Requests served", v: "\(AgentAPI.shared.requests)")
                Row(k: "Last agent", v: "\(AgentAPI.shared.lastAgent) · \(Fmt.ago(AgentAPI.shared.lastAt))")
                Text("Agents read the token file and send `Authorization: Bearer <token>`. In Claude Code, run /diskhound for the full brief. The API can't delete or move files.")
                    .font(Theme.mono(9)).foregroundStyle(Theme.faint)
            }.hud(Theme.magenta)
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(icon: "cylinder.split.1x2", text: "History database")
                Row(k: "Path", v: Database.shared.url.path)
                Row(k: "Size", v: Fmt.bytes(stats.bytes))
                Row(k: "Volume samples", v: Fmt.count(stats.vsamples))
                Row(k: "Tracked files", v: Fmt.count(stats.files))
                Row(k: "File size samples", v: Fmt.count(stats.fsamples))
                Row(k: "Folders indexed", v: Fmt.count(stats.dirs))
                Row(k: "Scans · events", v: "\(stats.scans) · \(stats.events)")
                Row(k: "History since", v: stats.oldest > 0 ? Fmt.dt(stats.oldest) : "—")
                Row(k: "Full Disk Access", v: m.fullDiskAccess ? "granted" : "not granted", color: m.fullDiskAccess ? Theme.neon : Theme.amber)
                HStack {
                    NeonButton(title: "Reveal", icon: "folder") { NSWorkspace.shared.activateFileViewerSelecting([Database.shared.url]) }
                    NeonButton(title: "Compact", icon: "arrow.down.right.and.arrow.up.left", color: Theme.cyan) { Database.shared.vacuum() }
                }
            }.hud()
        }
        .toggleStyle(.switch)
        .font(Theme.mono(11))
        .onAppear { Notifier.shared.refreshKeyStatus(); stats = Database.shared.stats() }
    }
}

// MARK: - Menu bar

struct MenuBarView: View {
    let m = Monitor.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                RadarSweep(volumes: m.volumes, blips: [], size: 84, scanning: m.scan.running)
                VStack(alignment: .leading, spacing: 3) {
                    Text("DISKHOUND").font(Theme.mono(14, .black)).foregroundStyle(Theme.neon)
                    if let v = m.internalVolume {
                        Text("\(Fmt.bytes(v.free)) free").font(Theme.mono(12, .bold))
                        Text("24h \(Fmt.signed(v.change24h)) · \(Fmt.rate(v.burnPerHour))").font(Theme.mono(10)).foregroundStyle(Theme.dim)
                    }
                    if m.scan.running { Text("scanning \(m.scan.volumeName) \(Int(m.scan.fraction * 100))%").font(Theme.mono(9)).foregroundStyle(Theme.neon) }
                }
            }
            ForEach(m.volumes) { v in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(v.name).font(Theme.mono(10, .bold))
                        Spacer()
                        Text("\(Fmt.bytes(v.free)) / \(Fmt.bytes(v.total))").font(Theme.mono(10)).foregroundStyle(Theme.fillColor(v.usedFraction))
                    }
                    CapacityBar(fraction: v.usedFraction, height: 5, segments: 30)
                }
            }
            if !m.hot.isEmpty {
                Divider()
                Text("GROWING NOW").font(Theme.mono(9, .heavy)).foregroundStyle(Theme.magenta)
                ForEach(m.hot.prefix(4)) { f in
                    HStack {
                        Text(f.name).font(Theme.mono(10)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Fmt.rate(f.rate)).font(Theme.mono(10, .bold)).foregroundStyle(Theme.growthColor(f.rate))
                    }
                }
            }
            Divider()
            HStack {
                Button("Open DiskHound") { NSApp.activate(ignoringOtherApps: true); NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil) }
                Spacer()
                Button("Scan") { for v in m.volumes { m.enqueueScan(v.id) } }.disabled(m.scan.running)
                Button("Quit") { NSApp.terminate(nil) }
            }.font(Theme.mono(10, .semibold))
        }
        .padding(14)
        .frame(width: 320)
        .background(Theme.night)
        .foregroundStyle(Theme.text)
    }
}
