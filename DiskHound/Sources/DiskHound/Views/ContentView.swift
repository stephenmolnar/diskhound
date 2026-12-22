import SwiftUI
import Charts
import AppKit

enum Page: String, CaseIterable, Identifiable {
    case overview = "Command Center", volumes = "Volumes", explorer = "Explorer", largest = "Largest Files",
         growth = "Growth Radar", newFiles = "New Files", history = "History", events = "Events", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: return "scope"
        case .volumes: return "externaldrive.connected.to.line.below"
        case .explorer: return "square.grid.3x3.square"
        case .largest: return "doc.badge.ellipsis"
        case .growth: return "chart.line.uptrend.xyaxis"
        case .newFiles: return "sparkle.magnifyingglass"
        case .history: return "calendar"
        case .events: return "bell.badge"
        case .settings: return "slider.horizontal.3"
        }
    }
}

@MainActor
@Observable
final class Nav {
    static let shared = Nav()
    var page: Page = .overview
    var explorerVolume = "internal"
    var explorerPath = ""
}

struct ContentView: View {
    @Bindable var nav = Nav.shared
    @Namespace private var ns
    let m = Monitor.shared

    var body: some View {
        ZStack {
            MatrixBackground(tint: alertTint, intensity: 0.9)
            HStack(spacing: 0) {
                sidebar
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !m.fullDiskAccess { FDABanner() }
                        Group {
                            switch nav.page {
                            case .overview: OverviewPage()
                            case .volumes: VolumesPage()
                            case .explorer: ExplorerPage()
                            case .largest: LargestPage()
                            case .growth: GrowthPage()
                            case .newFiles: NewFilesPage()
                            case .history: HistoryPage()
                            case .events: EventsPage()
                            case .settings: SettingsPage()
                            }
                        }
                        .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .bottom)).combined(with: .scale(scale: 0.985)), removal: .opacity))
                        .id(nav.page)
                    }
                    .padding(22)
                }
                .scrollIndicators(.hidden)
            }
        }
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .frame(minWidth: 1200, minHeight: 780)
    }

    private var alertTint: Color {
        guard let v = m.internalVolume else { return Theme.neon }
        return v.usedFraction > 0.95 ? Theme.red : Theme.neon
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.void).frame(width: 38, height: 38)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.neon.opacity(0.6)))
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.neon)
                }
                .shadow(color: Theme.neon.opacity(0.6), radius: 10)
                VStack(alignment: .leading, spacing: 0) {
                    GlitchText(text: "DiskHound", size: 18)
                    Text("storage intelligence").font(Theme.mono(9)).foregroundStyle(Theme.dim)
                }
            }
            .padding(.bottom, 18).padding(.top, 34)

            ForEach(Page.allCases) { p in
                Button {
                    withAnimation(.spring(duration: 0.4, bounce: 0.25)) { nav.page = p }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: p.icon).frame(width: 18)
                        Text(p.rawValue)
                        Spacer()
                        if p == .events && m.events24h > 0 { Pill(text: "\(m.events24h)", color: Theme.amber) }
                        if p == .growth && !m.hot.isEmpty { Pill(text: "\(m.hot.count)", color: Theme.magenta) }
                        if p == .volumes && m.scan.running { ProgressView().controlSize(.mini) }
                    }
                    .font(Theme.mono(12, nav.page == p ? .bold : .regular))
                    .foregroundStyle(nav.page == p ? Theme.neon : Theme.dim)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background {
                        if nav.page == p {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(LinearGradient(colors: [Theme.neon.opacity(0.18), Theme.neon.opacity(0.03)], startPoint: .leading, endPoint: .trailing))
                                .overlay(alignment: .leading) { Rectangle().fill(Theme.neon).frame(width: 2).shadow(color: Theme.neon, radius: 4) }
                                .matchedGeometryEffect(id: "sel", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 8) {
                ForEach(m.volumes) { v in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Image(systemName: v.isInternal ? "internaldrive" : "externaldrive").font(.system(size: 10))
                            Text(v.name).font(Theme.mono(10, .bold)).lineLimit(1)
                            Spacer()
                            Text(Fmt.bytes(v.free)).font(Theme.mono(10)).foregroundStyle(Theme.fillColor(v.usedFraction))
                        }
                        CapacityBar(fraction: v.usedFraction, height: 5, segments: 24)
                    }
                }
                HStack(spacing: 6) {
                    Circle().fill(Theme.neon).frame(width: 6, height: 6).shadow(color: Theme.neon, radius: 4)
                    Text("LIVE · \(Fmt.count(m.watchedEvents)) fs events").font(Theme.mono(9)).foregroundStyle(Theme.faint)
                }
            }
            .hud(Theme.neon, padding: 10)
            .padding(.bottom, 16)
        }
        .padding(.horizontal, 12)
        .frame(width: 236)
        .background(Theme.void.opacity(0.75))
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.neon.opacity(0.12)).frame(width: 1) }
    }
}

struct FDABanner: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield").font(.system(size: 18)).foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Full Disk Access not granted").font(Theme.mono(12, .bold))
                Text("Protected folders (Mail, Messages, Safari, other apps' containers) are skipped, so totals run low. Grant access, then rescan.")
                    .font(Theme.mono(10)).foregroundStyle(Theme.dim)
            }
            Spacer()
            NeonButton(title: "Open Settings", icon: "gear", color: Theme.amber) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            }
            NeonButton(title: "Recheck", icon: "arrow.clockwise", color: Theme.amber) { Monitor.shared.fullDiskAccess = Monitor.checkFullDiskAccess() }
        }
        .hud(Theme.amber, padding: 12)
    }
}

// MARK: - Shared file row

struct FileRow: View {
    let f: FileEntry
    var showGrowth = false
    var showBorn = false
    var maxSize: Int64 = 0
    var disk: String?
    @State private var confirmTrash = false
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: Category.icon(f.category)).font(.system(size: 11)).foregroundStyle(Theme.categoryColor(f.category))
                .frame(width: 26, height: 26).background(RoundedRectangle(cornerRadius: 5).fill(Theme.categoryColor(f.category).opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name).font(Theme.mono(12, .semibold)).lineLimit(1).truncationMode(.middle)
                Text(Fmt.shortPath(f.folder)).font(Theme.mono(9)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.head)
                if maxSize > 0 {
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 1).fill(Theme.categoryColor(f.category).opacity(0.6))
                            .frame(width: g.size.width * CGFloat(Double(f.size) / Double(max(maxSize, 1))), height: 2)
                    }.frame(height: 2)
                }
            }
            Spacer(minLength: 8)
            if let disk { Pill(text: disk, color: Theme.cyan) }
            if let s = f.spark, s.count > 2 { Sparkline(values: s, color: Theme.growthColor(f.rate)).frame(width: 70, height: 20) }
            if showGrowth {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Fmt.signed(f.growth)).font(Theme.mono(11, .bold)).foregroundStyle(Theme.growthColor(f.rate))
                    Text(Fmt.rate(f.rate)).font(Theme.mono(9)).foregroundStyle(Theme.dim)
                }.frame(width: 110, alignment: .trailing)
            }
            if showBorn { Text(Fmt.ago(f.firstSeen)).font(Theme.mono(10)).foregroundStyle(Theme.dim).frame(width: 90, alignment: .trailing) }
            Text(Fmt.bytes(f.size)).font(Theme.mono(12, .black)).foregroundStyle(Theme.text).frame(width: 84, alignment: .trailing)
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 4).fill(hover ? Theme.neon.opacity(0.06) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { reveal() }
        .contextMenu {
            Button("Reveal in Finder") { reveal() }
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(f.path, forType: .string) }
            Button("Show Folder in Explorer") {
                Nav.shared.explorerVolume = f.volume
                Nav.shared.explorerPath = f.folder
                Nav.shared.page = .explorer
            }
            Divider()
            Button("Move to Trash…", role: .destructive) { confirmTrash = true }
        }
        .confirmationDialog("Move \(f.name) to the Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash (\(Fmt.bytes(f.size)))", role: .destructive) { Task { _ = await Monitor.shared.trash(f.path) } }
        } message: { Text(Fmt.shortPath(f.path)) }
    }

    private func reveal() {
        let p = FileManager.default.fileExists(atPath: f.path) ? f.path : PathMap.dataRoot + f.path
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
    }
}

struct EventRow: View {
    let e: StorageEvent
    @State private var expanded = false
    var icon: String {
        switch e.kind {
        case "lowspace": return "exclamationmark.octagon.fill"
        case "burn": return "flame.fill"
        case "balloon": return "arrow.up.forward.circle.fill"
        case "milestone": return "flag.checkered"
        case "newfile": return "sparkles"
        case "mount": return "externaldrive.badge.plus"
        case "unmount": return "eject.fill"
        case "scan": return "dot.radiowaves.left.and.right"
        case "daily": return "doc.text.fill"
        case "trash": return "trash.fill"
        case "recovered": return "checkmark.seal.fill"
        case "hugedir": return "folder.badge.questionmark"
        default: return "bell.fill"
        }
    }
    var body: some View {
        let c = Theme.severity(e.severity)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(c)
                    .frame(width: 26, height: 26).background(RoundedRectangle(cornerRadius: 5).fill(c.opacity(0.14)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.title).font(Theme.mono(12, .bold)).lineLimit(1)
                    Text(e.detail.components(separatedBy: "\n").first ?? "").font(Theme.mono(10)).foregroundStyle(Theme.dim).lineLimit(1)
                }
                Spacer()
                Text(Fmt.dt(e.ts)).font(Theme.mono(10)).foregroundStyle(Theme.faint)
                Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 180 : 0)).foregroundStyle(Theme.faint).font(.system(size: 9))
            }
            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    Text(e.detail).font(Theme.mono(10)).foregroundStyle(Theme.dim).textSelection(.enabled)
                    if !e.path.isEmpty {
                        HStack {
                            Text(Fmt.shortPath(e.path)).font(Theme.mono(10)).foregroundStyle(Theme.cyan).textSelection(.enabled)
                            Button("Reveal") {
                                let p = FileManager.default.fileExists(atPath: e.path) ? e.path : PathMap.dataRoot + e.path
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
                            }.buttonStyle(.link).font(Theme.mono(10))
                        }
                    }
                }
                .padding(.leading, 36).transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
    }
}

// MARK: - Terminal feed

struct TerminalFeed: View {
    let m = Monitor.shared
    var lines = 14
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(m.liveFeed.prefix(lines).enumerated()), id: \.offset) { i, l in
                HStack(alignment: .top, spacing: 6) {
                    Text(Fmt.t(l.ts)).foregroundStyle(Theme.faint)
                    Text(">").foregroundStyle(Theme.neon)
                    Text(l.text).foregroundStyle(color(l.color)).lineLimit(1).truncationMode(.middle)
                }
                .opacity(1 - Double(i) / Double(lines + 4))
                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
            }
            HStack(spacing: 6) { Text("$").foregroundStyle(Theme.neon); BlinkingCursor() }
        }
        .font(Theme.mono(10))
        .animation(.snappy, value: m.liveFeed.first?.ts)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func color(_ c: Int) -> Color { [Theme.mint, Theme.cyan, Theme.amber, Theme.red][min(max(c, 0), 3)] }
}
