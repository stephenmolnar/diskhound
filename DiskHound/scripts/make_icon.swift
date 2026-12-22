import SwiftUI
import AppKit

// Renders the DiskHound app icon (1024px): void squircle, neon radar rings,
// sweep wedge, drive glyph at the centre and a hot blip.
let neon = Color(red: 0.22, green: 1.0, blue: 0.53)
let magenta = Color(red: 1.0, green: 0.17, blue: 0.84)

struct Icon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 230, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.03, green: 0.05, blue: 0.07), Color(red: 0.02, green: 0.10, blue: 0.07)], startPoint: .top, endPoint: .bottom))
            // grid
            Path { p in
                for i in stride(from: 0, through: 1024, by: 64) {
                    p.move(to: CGPoint(x: i, y: 0)); p.addLine(to: CGPoint(x: i, y: 1024))
                    p.move(to: CGPoint(x: 0, y: i)); p.addLine(to: CGPoint(x: 1024, y: i))
                }
            }.stroke(neon.opacity(0.06), lineWidth: 2)
            ForEach(1..<5) { i in
                Circle().stroke(neon.opacity(0.18 + Double(i) * 0.05), lineWidth: 6).frame(width: CGFloat(i) * 190, height: CGFloat(i) * 190)
            }
            Circle()
                .fill(AngularGradient(gradient: Gradient(stops: [.init(color: neon.opacity(0), location: 0), .init(color: neon.opacity(0), location: 0.72), .init(color: neon.opacity(0.65), location: 1)]), center: .center))
                .frame(width: 760, height: 760)
                .rotationEffect(.degrees(-50))
            Rectangle().fill(LinearGradient(colors: [neon, neon.opacity(0)], startPoint: .leading, endPoint: .trailing))
                .frame(width: 380, height: 8).offset(x: 190).rotationEffect(.degrees(-50)).shadow(color: neon, radius: 20)
            // drive glyph
            RoundedRectangle(cornerRadius: 40, style: .continuous).fill(Color(red: 0.04, green: 0.07, blue: 0.09))
                .frame(width: 330, height: 220)
                .overlay(RoundedRectangle(cornerRadius: 40, style: .continuous).stroke(neon, lineWidth: 14))
                .overlay(alignment: .bottom) {
                    HStack(spacing: 22) {
                        ForEach(0..<4) { i in Capsule().fill(i < 3 ? neon : magenta).frame(width: 46, height: 18) }
                    }.padding(.bottom, 34)
                }
                .overlay(alignment: .topTrailing) { Circle().fill(neon).frame(width: 26, height: 26).padding(30) }
                .shadow(color: neon.opacity(0.8), radius: 30)
            // hot blip
            Circle().fill(magenta).frame(width: 58, height: 58).shadow(color: magenta, radius: 30).offset(x: 230, y: -250)
            Circle().stroke(magenta.opacity(0.6), lineWidth: 6).frame(width: 120, height: 120).offset(x: 230, y: -250)
        }
        .frame(width: 1024, height: 1024)
        .clipShape(RoundedRectangle(cornerRadius: 230, style: .continuous))
    }
}

@main
struct Main {
    @MainActor static func main() {
        let out = CommandLine.arguments[1]
        let r = ImageRenderer(content: Icon())
        r.scale = 1
        if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            try! png.write(to: URL(fileURLWithPath: out))
            print("wrote \(out)")
        }
    }
}
