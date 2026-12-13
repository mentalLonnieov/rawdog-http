import SwiftUI
import AppKit

/// The mascot: a sausage in sunglasses that has ditched its bun. Drawn in a 100 × 100 grid and
/// scaled to fit, so the same drawing serves the empty states and the app icon.
struct HotDogMascot: View {
    var showsBun = true

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 100
            var grid = context
            grid.translateBy(x: (size.width - 100 * scale) / 2, y: (size.height - 100 * scale) / 2)
            grid.scaleBy(x: scale, y: scale)
            // The drawing spans about x 7…87, y 19…101 in the grid; shift it so it sits centred.
            grid.translateBy(x: 3, y: -9.5)
            if showsBun { Self.drawBun(in: grid) }
            Self.drawSausage(in: grid)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("A hot dog in sunglasses without its bun")
    }

    private enum Colors {
        static let sausageLight = Color(red: 0.95, green: 0.52, blue: 0.36)
        static let sausage = Color(red: 0.83, green: 0.36, blue: 0.24)
        static let sausageDark = Color(red: 0.60, green: 0.21, blue: 0.13)
        static let mustard = Color(red: 1.00, green: 0.80, blue: 0.16)
        static let crustLight = Color(red: 0.93, green: 0.69, blue: 0.38)
        static let crust = Color(red: 0.80, green: 0.52, blue: 0.24)
        static let crumb = Color(red: 0.99, green: 0.89, blue: 0.68)
        static let crumbShadow = Color(red: 0.90, green: 0.72, blue: 0.47)
        static let lensTop = Color(red: 0.24, green: 0.26, blue: 0.34)
        static let lensBottom = Color(red: 0.07, green: 0.07, blue: 0.10)
        static let ink = Color(red: 0.30, green: 0.09, blue: 0.06)
    }

    /// The empty bun, split open, lying under the sausage that left it.
    private static func drawBun(in context: GraphicsContext) {
        var bun = context
        bun.translateBy(x: 50, y: 83)
        bun.rotate(by: .degrees(4))

        func crustGradient(top: CGFloat, bottom: CGFloat) -> GraphicsContext.Shading {
            .linearGradient(
                Gradient(colors: [Colors.crustLight, Colors.crust]),
                startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom)
            )
        }

        // Back half: the top of the roll, seen over the empty slit.
        let back = Path(roundedRect: CGRect(x: -32, y: -11, width: 64, height: 15), cornerRadius: 7.5)
        shadowed(bun, radius: 2.5, y: 2) { $0.fill(back, with: .color(Colors.crust)) }
        bun.fill(back, with: crustGradient(top: -11, bottom: 4))
        bun.fill(Path(roundedRect: CGRect(x: -24, y: -9, width: 30, height: 2.4), cornerRadius: 1.2), with: .color(.white.opacity(0.28)))

        // The slit: soft crumb where the sausage used to be.
        let slit = Path(roundedRect: CGRect(x: -29, y: -5, width: 58, height: 10), cornerRadius: 5)
        bun.fill(slit, with: .linearGradient(
            Gradient(colors: [Colors.crumbShadow, Colors.crumb]),
            startPoint: CGPoint(x: 0, y: -5), endPoint: CGPoint(x: 0, y: 4)
        ))

        // Front half, a little lower, hiding the bottom of the slit.
        let front = Path(roundedRect: CGRect(x: -32, y: 2.5, width: 64, height: 11), cornerRadius: 5.5)
        bun.fill(front, with: crustGradient(top: 2.5, bottom: 13.5))
        bun.stroke(Path(roundedRect: CGRect(x: -31, y: 3, width: 62, height: 3), cornerRadius: 1.5), with: .color(Colors.crustLight.opacity(0.9)), lineWidth: 0.8)
    }

    /// The sausage, diagonal, with a mustard zigzag, sunglasses and a smirk at its upper end.
    private static func drawSausage(in context: GraphicsContext) {
        var sausage = context
        sausage.translateBy(x: 47, y: 46)
        sausage.rotate(by: .degrees(-28))

        let body = Path(roundedRect: CGRect(x: -39, y: -12.5, width: 78, height: 25), cornerRadius: 12.5)
        shadowed(sausage, radius: 3, y: 2.5) { $0.fill(body, with: .color(Colors.sausage)) }
        sausage.fill(body, with: .linearGradient(
            Gradient(stops: [
                .init(color: Colors.sausageLight, location: 0),
                .init(color: Colors.sausage, location: 0.45),
                .init(color: Colors.sausageDark, location: 1),
            ]),
            startPoint: CGPoint(x: 0, y: -12.5), endPoint: CGPoint(x: 0, y: 12.5)
        ))
        // Sheen along the top, and the twisted ends.
        sausage.fill(Path(roundedRect: CGRect(x: -31, y: -9, width: 40, height: 3), cornerRadius: 1.5), with: .color(.white.opacity(0.3)))
        for x in [-35.5, 35.5] {
            var crease = Path()
            crease.move(to: CGPoint(x: x, y: -7))
            crease.addQuadCurve(to: CGPoint(x: x, y: 7), control: CGPoint(x: x + (x < 0 ? 2.5 : -2.5), y: 0))
            sausage.stroke(crease, with: .color(Colors.sausageDark.opacity(0.55)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
        }

        // Mustard, stopping short of the face.
        var mustard = Path()
        mustard.move(to: CGPoint(x: -31, y: -1))
        var x = -31.0
        var up = true
        while x < 3 {
            x += 4.6
            mustard.addLine(to: CGPoint(x: x, y: up ? -5 : 2))
            up.toggle()
        }
        sausage.stroke(mustard, with: .color(Colors.mustard), style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round))

        // Sunglasses.
        let leftLens = Path(roundedRect: CGRect(x: 12.5, y: -8, width: 10, height: 7.5), cornerRadius: 2.8)
        let rightLens = Path(roundedRect: CGRect(x: 24.5, y: -8, width: 10, height: 7.5), cornerRadius: 2.8)
        var bridge = Path()
        bridge.move(to: CGPoint(x: 22, y: -6))
        bridge.addQuadCurve(to: CGPoint(x: 25, y: -6), control: CGPoint(x: 23.5, y: -7.5))
        sausage.stroke(bridge, with: .color(Colors.lensBottom), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        for lens in [leftLens, rightLens] {
            sausage.fill(lens, with: .linearGradient(
                Gradient(colors: [Colors.lensTop, Colors.lensBottom]),
                startPoint: CGPoint(x: 0, y: -8), endPoint: CGPoint(x: 0, y: -0.5)
            ))
        }
        for lensX in [14.5, 26.5] {
            var glint = Path()
            glint.move(to: CGPoint(x: lensX, y: -3))
            glint.addLine(to: CGPoint(x: lensX + 3, y: -6.5))
            sausage.stroke(glint, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1, lineCap: .round))
        }

        // Smirk, higher on the right.
        var smirk = Path()
        smirk.move(to: CGPoint(x: 19, y: 4.5))
        smirk.addQuadCurve(to: CGPoint(x: 31, y: 2.2), control: CGPoint(x: 26, y: 7.8))
        sausage.stroke(smirk, with: .color(Colors.ink), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
    }

    private static func shadowed(_ context: GraphicsContext, radius: CGFloat = 2, y: CGFloat = 1.5, _ draw: (inout GraphicsContext) -> Void) {
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.28), radius: radius, x: 0, y: y))
            draw(&layer)
        }
    }
}

/// What an empty response pane shows: the mascot, waiting.
struct RawdogWaiting: View {
    var detail: String?

    var body: some View {
        VStack(spacing: 6) {
            HotDogMascot()
                .frame(width: 132, height: 132)
                .padding(.bottom, 4)
            Text("Rawdog is waiting.")
                .font(.title3.weight(.medium))
            Text("Bun not included.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
        }
        .multilineTextAlignment(.center)
    }
}

/// The app icon: the mascot on a dark rounded square, laid out like macOS icons (8% margin).
struct AppIconView: View {
    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let card = side * 0.84
            ZStack {
                RoundedRectangle(cornerRadius: card * 0.225, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(red: 0.20, green: 0.17, blue: 0.30), Color(red: 0.10, green: 0.10, blue: 0.16)],
                        startPoint: .top, endPoint: .bottom
                    ))
                    .frame(width: card, height: card)
                    .shadow(color: .black.opacity(0.3), radius: side * 0.012, y: side * 0.008)
                HotDogMascot()
                    .frame(width: card * 0.86, height: card * 0.86)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// Writes the app icon as an .icns file; `build_app.sh` runs the binary with `--render-icon <path>`.
enum IconRenderer {
    @MainActor
    static func writeICNS(to path: String) throws {
        let chunks: [(type: String, pixels: Int)] = [
            ("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128),
            ("ic08", 256), ("ic09", 512), ("ic10", 1024),
        ]
        var body = Data()
        for chunk in chunks {
            guard let png = png(pixels: chunk.pixels) else { continue }
            body.append(Data(chunk.type.utf8))
            body.append(bigEndian(UInt32(8 + png.count)))
            body.append(png)
        }
        var icns = Data("icns".utf8)
        icns.append(bigEndian(UInt32(8 + body.count)))
        icns.append(body)
        try icns.write(to: URL(fileURLWithPath: path))
    }

    @MainActor
    private static func png(pixels: Int) -> Data? {
        let renderer = ImageRenderer(content: AppIconView().frame(width: CGFloat(pixels), height: CGFloat(pixels)))
        renderer.scale = 1
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private static func bigEndian(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}
