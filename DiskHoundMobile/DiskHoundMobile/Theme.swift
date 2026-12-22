import SwiftUI

extension Color {
    init(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0
        Scanner(string: h).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

enum Theme {
    static let void     = Color(hex: "030508")
    static let night    = Color(hex: "070C12")
    static let panel    = Color(hex: "0A121A")
    static let grid     = Color(hex: "0F2A22")
    static let neon     = Color(hex: "39FF88")
    static let mint     = Color(hex: "7CFFC4")
    static let cyan     = Color(hex: "22D3EE")
    static let ice      = Color(hex: "A5F3FC")
    static let magenta  = Color(hex: "FF2BD6")
    static let violet   = Color(hex: "9D7BFF")
    static let amber    = Color(hex: "FFB020")
    static let red      = Color(hex: "FF3B5C")
    static let text     = Color(hex: "D7FFE9")
    static let dim      = Color(hex: "7FA79A")
    static let faint    = Color(hex: "3E5A50")

    static let palette: [Color] = [neon, cyan, magenta, violet, amber, mint, ice, red, Color(hex: "4ADE80"), Color(hex: "F472B6"), Color(hex: "60A5FA"), Color(hex: "FACC15"), Color(hex: "2DD4BF"), Color(hex: "64748B"), Color(hex: "94A3B8")]

    static func categoryColor(_ c: String) -> Color {
        let i = Category.all.firstIndex(of: c) ?? (Category.all.count - 1)
        return palette[i % palette.count]
    }

    /// Fill-level colour: green → cyan → amber → red as a volume fills.
    static func fillColor(_ usedFraction: Double) -> Color {
        usedFraction < 0.7 ? neon : usedFraction < 0.85 ? cyan : usedFraction < 0.93 ? amber : red
    }
    static func severity(_ s: Int) -> Color { s >= 2 ? red : s == 1 ? amber : cyan }
    static func growthColor(_ bph: Double) -> Color {
        bph > 1e9 ? red : bph > 1e8 ? magenta : bph > 1e7 ? amber : bph > 0 ? cyan : dim
    }

    static func mono(_ size: CGFloat, _ w: Font.Weight = .regular) -> Font { .system(size: size, weight: w, design: .monospaced) }
    static let titleFont = Font.system(size: 26, weight: .black, design: .monospaced)
}

// MARK: - Matrix background

struct MatrixBackground: View {
    var tint: Color = Theme.neon
    var intensity: Double = 1
    private static let glyphs = Array("01ｱｲｳｴｵｶｷｸｹｺｻｼｽｾｿﾀﾁﾂﾃﾄ0123456789ABCDEF$#%&@<>")
    private static let symbolCount = 16
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 10)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(Gradient(colors: [Theme.void, Theme.night, Color(hex: "04120C")]),
                                               startPoint: .zero, endPoint: CGPoint(x: size.width * 0.4, y: size.height)))
                var g = Path()
                let step: CGFloat = 44
                var x: CGFloat = 0
                while x < size.width { g.move(to: CGPoint(x: x, y: 0)); g.addLine(to: CGPoint(x: x, y: size.height)); x += step }
                var y: CGFloat = 0
                while y < size.height { g.move(to: CGPoint(x: 0, y: y)); g.addLine(to: CGPoint(x: size.width, y: y)); y += step }
                ctx.stroke(g, with: .color(Theme.grid.opacity(0.35 * intensity)), lineWidth: 0.5)

                // glyph rain — glyphs are pre-rendered symbols, so a frame is just blits
                let symbols = (0..<Self.symbolCount).compactMap { ctx.resolveSymbol(id: $0) }
                guard !symbols.isEmpty else { return }
                let colW: CGFloat = 22
                let cols = Int(size.width / colW)
                for c in 0..<cols where c % 3 == 0 {
                    let seed = Double(c) * 12.9898
                    let r = abs((sin(seed) * 43758.5453).truncatingRemainder(dividingBy: 1))
                    let speed = 40 + r * 90
                    let len = 8 + Int(r * 12)
                    let headY = (t * speed + r * 2000).truncatingRemainder(dividingBy: Double(size.height) + Double(len) * 16) - Double(len) * 4
                    for k in 0..<len {
                        let yy = headY - Double(k) * 16
                        guard yy > -16 && yy < Double(size.height) else { continue }
                        var cc = ctx
                        cc.opacity = (k == 0 ? 0.55 : 0.22 * (1 - Double(k) / Double(len))) * intensity
                        cc.draw(symbols[(c + k + Int(t * 2)) % symbols.count], at: CGPoint(x: CGFloat(c) * colW + 8, y: yy))
                    }
                }
                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .radialGradient(Gradient(colors: [.clear, Theme.void.opacity(0.85)]),
                                               center: CGPoint(x: size.width / 2, y: size.height / 2), startRadius: size.width * 0.25, endRadius: size.width * 0.8))
            } symbols: {
                ForEach(0..<Self.symbolCount, id: \.self) { i in
                    Text(String(Self.glyphs[(i * 7) % Self.glyphs.count]))
                        .font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundColor(tint)
                        .tag(i)
                }
            }
            .drawingGroup()
        }
        .overlay(Scanlines().opacity(0.5))
        .ignoresSafeArea()
    }
}

struct Scanlines: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            var y: CGFloat = 0
            while y < size.height { p.addRect(CGRect(x: 0, y: y, width: size.width, height: 1)); y += 3 }
            ctx.fill(p, with: .color(Color.black.opacity(0.18)))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - HUD panel

struct HUDPanel: ViewModifier {
    var glow: Color = Theme.neon
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.panel.opacity(0.92), Theme.night.opacity(0.85)], startPoint: .top, endPoint: .bottom))
            )
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(glow.opacity(0.22), lineWidth: 1))
            .overlay(CornerBrackets(color: glow))
    }
}

struct CornerBrackets: View {
    var color: Color
    var len: CGFloat = 12
    var body: some View {
        GeometryReader { g in
            Path { p in
                let w = g.size.width, h = g.size.height
                p.move(to: CGPoint(x: 0, y: len)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: len, y: 0))
                p.move(to: CGPoint(x: w - len, y: 0)); p.addLine(to: CGPoint(x: w, y: 0)); p.addLine(to: CGPoint(x: w, y: len))
                p.move(to: CGPoint(x: w, y: h - len)); p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w - len, y: h))
                p.move(to: CGPoint(x: len, y: h)); p.addLine(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: 0, y: h - len))
            }
            .stroke(color.opacity(0.85), lineWidth: 1.5)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    func hud(_ glow: Color = Theme.neon, padding: CGFloat = 16) -> some View { modifier(HUDPanel(glow: glow, padding: padding)) }
}

struct SectionTitle: View {
    let icon: String; let text: String; var trailing: String = ""; var color: Color = Theme.neon
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(color)
            Text("// " + text.uppercased()).font(Theme.mono(11, .heavy)).tracking(1.5).foregroundStyle(Theme.dim)
            Spacer()
            if !trailing.isEmpty { Text(trailing).font(Theme.mono(10)).foregroundStyle(Theme.faint) }
        }
    }
}

// MARK: - Glitch title

struct GlitchText: View {
    let text: String
    var size: CGFloat = 30
    var color: Color = Theme.neon
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 8)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let burst = sin(t * 0.9) > 0.94 || sin(t * 2.3 + 1) > 0.985
            let dx: CGFloat = burst ? CGFloat(sin(t * 80) * 3) : 0
            ZStack {
                Text(text).foregroundStyle(Theme.magenta.opacity(burst ? 0.8 : 0.0)).offset(x: dx, y: -dx / 3)
                Text(text).foregroundStyle(Theme.cyan.opacity(burst ? 0.8 : 0.0)).offset(x: -dx, y: dx / 3)
                Text(text).foregroundStyle(color)
            }
            .font(.system(size: size, weight: .black, design: .monospaced))
        }
    }
}

struct BlinkingCursor: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { tl in
            Rectangle().fill(Theme.neon).frame(width: 8, height: 14)
                .opacity(Int(tl.date.timeIntervalSinceReferenceDate * 2) % 2 == 0 ? 1 : 0)
        }
    }
}

// MARK: - Radar sweep

struct RadarBlip: Identifiable { var id: String; var angle: Double; var radius: Double; var color: Color; var size: CGFloat }

struct RadarSweep: View {
    var volumes: [VolumeInfo]
    var blips: [RadarBlip]
    var size: CGFloat = 300
    var scanning = false
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let sweep = (t * (scanning ? 140 : 60)).truncatingRemainder(dividingBy: 360)
            ZStack {
                // range rings + crosshair
                ForEach(0..<4) { i in
                    Circle().stroke(Theme.neon.opacity(0.12), lineWidth: 1).frame(width: size * CGFloat(i + 1) / 4, height: size * CGFloat(i + 1) / 4)
                }
                Path { p in p.move(to: CGPoint(x: size / 2, y: 0)); p.addLine(to: CGPoint(x: size / 2, y: size)); p.move(to: CGPoint(x: 0, y: size / 2)); p.addLine(to: CGPoint(x: size, y: size / 2)) }
                    .stroke(Theme.neon.opacity(0.08), lineWidth: 1).frame(width: size, height: size)
                // volume capacity rings (outermost = internal)
                ForEach(Array(volumes.prefix(4).enumerated()), id: \.element.id) { i, v in
                    let d = size * (0.98 - CGFloat(i) * 0.13)
                    Circle().stroke(Color.white.opacity(0.05), lineWidth: 7).frame(width: d, height: d)
                    Circle().trim(from: 0, to: v.usedFraction)
                        .stroke(AngularGradient(colors: [Theme.neon, Theme.fillColor(v.usedFraction)], center: .center),
                                style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90)).frame(width: d, height: d)
                        .shadow(color: Theme.fillColor(v.usedFraction).opacity(0.8), radius: 6)
                }
                // sweep wedge
                Circle()
                    .fill(AngularGradient(gradient: Gradient(stops: [.init(color: Theme.neon.opacity(0.0), location: 0),
                                                                      .init(color: Theme.neon.opacity(0.0), location: 0.80),
                                                                      .init(color: Theme.neon.opacity(0.38), location: 1)]),
                                          center: .center))
                    .frame(width: size * 0.7, height: size * 0.7)
                    .rotationEffect(.degrees(sweep - 90))
                Rectangle().fill(LinearGradient(colors: [Theme.neon, .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: size * 0.35, height: 1.5)
                    .offset(x: size * 0.175)
                    .rotationEffect(.degrees(sweep))
                    .shadow(color: Theme.neon, radius: 4)
                // blips: brighten as the sweep passes
                ForEach(blips) { b in
                    let diff = (sweep - b.angle + 360).truncatingRemainder(dividingBy: 360)
                    let glow = max(0.25, 1 - diff / 300)
                    Circle().fill(b.color).frame(width: b.size, height: b.size)
                        .shadow(color: b.color, radius: 6 * glow)
                        .opacity(glow)
                        .offset(x: cos(b.angle * .pi / 180) * size * 0.35 * b.radius, y: sin(b.angle * .pi / 180) * size * 0.35 * b.radius)
                }
                Circle().fill(Theme.neon).frame(width: 6, height: 6).shadow(color: Theme.neon, radius: 6)
            }
            .frame(width: size, height: size)
            .padding(16).drawingGroup().padding(-16)   // room for stroke + glow outside the frame
        }
    }
}

// MARK: - Ring gauge

struct RingGauge: View {
    let fraction: Double
    let label: String
    let value: String
    var sub: String = ""
    var size: CGFloat = 130
    var body: some View {
        let c = Theme.fillColor(fraction)
        ZStack {
            Circle().stroke(Color.white.opacity(0.06), lineWidth: 10)
            Circle().trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(AngularGradient(colors: [Theme.neon, Theme.cyan, c], center: .center), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: c.opacity(0.7), radius: 6)
                .padding(16).drawingGroup().padding(-16)   // room for stroke + glow outside the frame
            Canvas { ctx, sz in
                let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
                for i in 0..<40 {
                    let a = Double(i) * 9 * .pi / 180, major = i % 5 == 0
                    let r0 = sz.width / 2 - 16, r1 = r0 - (major ? 6 : 3)
                    var p = Path()
                    p.move(to: CGPoint(x: c.x + sin(a) * r0, y: c.y - cos(a) * r0))
                    p.addLine(to: CGPoint(x: c.x + sin(a) * r1, y: c.y - cos(a) * r1))
                    ctx.stroke(p, with: .color(Color.white.opacity(major ? 0.25 : 0.08)), lineWidth: 1)
                }
            }
            VStack(spacing: 1) {
                Text(value).font(Theme.mono(size * 0.14, .black)).foregroundStyle(Theme.text).contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.5)
                Text(label.uppercased()).font(Theme.mono(size * 0.065, .bold)).foregroundStyle(Theme.dim).lineLimit(1)
                if !sub.isEmpty { Text(sub).font(Theme.mono(size * 0.06)).foregroundStyle(c).lineLimit(1) }
            }
            .padding(.horizontal, 18)
        }
        .frame(width: size, height: size)
        .animation(.spring(duration: 0.8), value: fraction)
    }
}

// MARK: - Tiles, bars, sparklines

struct MetricTile: View {
    let icon: String; let label: String; let value: String; var sub: String = ""; var color: Color = Theme.neon
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(color)
                    .frame(width: 20, height: 20).background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.14)))
                Text(label.uppercased()).font(Theme.mono(9, .heavy)).tracking(1).foregroundStyle(Theme.dim)
            }
            Text(value).font(Theme.mono(21, .black)).foregroundStyle(Theme.text)
                .contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.55)
            if !sub.isEmpty { Text(sub).font(Theme.mono(9)).foregroundStyle(Theme.faint).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hud(color, padding: 12)
        .animation(.snappy, value: value)
    }
}

struct CapacityBar: View {
    let fraction: Double
    var height: CGFloat = 10
    var segments = 40
    var body: some View {
        Canvas { ctx, size in
            let gap: CGFloat = 2
            let w = (size.width - gap * CGFloat(segments - 1)) / CGFloat(segments)
            let filled = Int((fraction * Double(segments)).rounded())
            for i in 0..<segments {
                let r = CGRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: size.height)
                let c = i < filled ? Theme.fillColor(Double(i) / Double(segments)) : Color.white.opacity(0.06)
                ctx.fill(Path(roundedRect: r, cornerRadius: 1), with: .color(c))
            }
        }
        .frame(height: height)
    }
}

struct Sparkline: View {
    let values: [Double]
    var color: Color = Theme.cyan
    var body: some View {
        GeometryReader { g in
            let lo = values.min() ?? 0, hi = values.max() ?? 1
            let span = max(hi - lo, 1)
            if values.count > 1 {
                let pts = values.enumerated().map { i, v in
                    CGPoint(x: g.size.width * CGFloat(i) / CGFloat(values.count - 1), y: g.size.height * (1 - CGFloat((v - lo) / span)))
                }
                ZStack {
                    Path { p in p.move(to: CGPoint(x: 0, y: g.size.height)); pts.forEach { p.addLine(to: $0) }; p.addLine(to: CGPoint(x: g.size.width, y: g.size.height)) }
                        .fill(LinearGradient(colors: [color.opacity(0.3), .clear], startPoint: .top, endPoint: .bottom))
                    Path { p in p.addLines(pts) }.stroke(color, lineWidth: 1.4)
                }
            }
        }
    }
}

struct Row: View {
    let k: String; let v: String; var color: Color = Theme.text
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).font(Theme.mono(11)).foregroundStyle(Theme.dim)
            Spacer(minLength: 12)
            Text(v).font(Theme.mono(11, .semibold)).foregroundStyle(color).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
        }
        .padding(.vertical, 1)
    }
}

struct NeonButton: View {
    let title: String; let icon: String; var color: Color = Theme.neon; var busy = false; let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy { ProgressView().controlSize(.small) } else { Image(systemName: icon) }
                Text(title.uppercased()).tracking(0.8)
            }
            .font(Theme.mono(11, .heavy))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(hover ? 0.28 : 0.14)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color.opacity(hover ? 0.9 : 0.5)))
            .foregroundStyle(color)
            .shadow(color: color.opacity(hover ? 0.6 : 0.2), radius: hover ? 10 : 4)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.snappy) { hover = h } }
        .disabled(busy)
    }
}

struct Pill: View {
    let text: String; var color: Color = Theme.neon
    var body: some View {
        Text(text).font(Theme.mono(9, .heavy)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15))).overlay(Capsule().strokeBorder(color.opacity(0.45))).foregroundStyle(color)
    }
}
