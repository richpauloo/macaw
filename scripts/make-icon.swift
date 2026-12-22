// Renders Macaw's app icon: a scarlet macaw in profile, against a night-blue sky.
// Every shape is drawn here (no fonts, no symbol sets, no images).
// Usage: swift scripts/make-icon.swift <output-dir>
//   writes <output-dir>/AppIcon.iconset/*.png (for `iconutil`) and <output-dir>/icon-1024.png
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Draws the icon into a square context of side `s` (origin bottom left). Shapes are laid
/// out on a 1024-point grid and scaled.
func drawIcon(_ ctx: CGContext, _ s: CGFloat) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let k = s / 1024
    func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    func gradient(_ colors: [UInt32], _ locations: [CGFloat]? = nil, alpha: CGFloat = 1) -> CGGradient {
        CGGradient(colorsSpace: cs, colors: colors.map { color($0, alpha) } as CFArray, locations: locations)!
    }
    func fill(_ path: CGPath, _ g: CGGradient, from a: CGPoint, to b: CGPoint) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }
    func path(_ build: (CGMutablePath) -> Void) -> CGPath {
        let p = CGMutablePath()
        build(p)
        return p
    }

    // Body: Apple's icon grid leaves a ~10% margin around a continuous-corner square.
    let inset = 100 * k
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = body.width * 0.225
    let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * k), blur: 30 * k, color: color(0x000000, 0.4))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x0B1022))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()

    // Night: deep blue to near black, with warm light behind the head.
    ctx.drawLinearGradient(gradient([0x17244F, 0x0E1633, 0x060914], [0, 0.5, 1]),
                           start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
    let glow = CGGradient(colorsSpace: cs, colors: [color(0x4F8DFF, 0.55), color(0x3A5BD9, 0.18), color(0x3A5BD9, 0)] as CFArray,
                          locations: [0, 0.5, 1])!
    ctx.drawRadialGradient(glow, startCenter: P(640, 660), startRadius: 0, endCenter: P(640, 660), endRadius: 460 * k, options: [])

    // Shoulder: blue and yellow wing feathers below the red neck, bottom left.
    func feather(_ base: CGPoint, angle degrees: CGFloat, length: CGFloat, width: CGFloat, colors: [UInt32]) {
        let a = degrees * .pi / 180
        let dir = CGPoint(x: cos(a), y: sin(a)), n = CGPoint(x: -sin(a), y: cos(a))
        func at(_ along: CGFloat, _ side: CGFloat) -> CGPoint {
            CGPoint(x: (base.x + dir.x * along + n.x * side) * k, y: (base.y + dir.y * along + n.y * side) * k)
        }
        let f = path { p in
            p.move(to: at(0, 0))
            p.addCurve(to: at(length, 0), control1: at(length * 0.3, width * 0.6), control2: at(length * 0.9, width * 0.3))
            p.addCurve(to: at(0, 0), control1: at(length * 0.9, -width * 0.3), control2: at(length * 0.3, -width * 0.6))
        }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4 * k), blur: 14 * k, color: color(0x000000, 0.35))
        ctx.addPath(f)
        ctx.setFillColor(color(colors[1]))
        ctx.fillPath()
        ctx.restoreGState()
        fill(f, gradient(colors), from: at(0, 0), to: at(length, 0))
    }
    for a in [196, 214, 232, 250, 268] as [CGFloat] {
        feather(CGPoint(x: 330, y: 470), angle: a, length: 420, width: 118, colors: [0x2257D6, 0x3B86FF, 0x8CC0FF])
    }
    for a in [192, 210, 228, 246] as [CGFloat] {
        feather(CGPoint(x: 330, y: 470), angle: a, length: 270, width: 112, colors: [0xF09A00, 0xFFC53A, 0xFFE38A])
    }
    for a in [200, 226] as [CGFloat] {
        feather(CGPoint(x: 330, y: 470), angle: a, length: 150, width: 120, colors: [0xC8182A, 0xE8302F, 0xFF6A4F])
    }

    // Head and neck, one red shape cropped by the bottom left of the icon.
    let head = path { p in
        p.addEllipse(in: CGRect(x: 300 * k, y: 405 * k, width: 420 * k, height: 420 * k))
        p.move(to: P(330, 700))
        p.addCurve(to: P(250, 0), control1: P(270, 520), control2: P(250, 250))
        p.addLine(to: P(560, 0))
        p.addCurve(to: P(640, 450), control1: P(560, 220), control2: P(590, 380))
        p.closeSubpath()
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 40 * k, color: color(0x000000, 0.5))
    ctx.addPath(head)
    ctx.setFillColor(color(0xE0262E))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(head)
    ctx.clip()
    ctx.drawLinearGradient(gradient([0xFF6B4A, 0xF0322F, 0xC4162A, 0x7E0C22], [0, 0.35, 0.7, 1]),
                           start: P(560, 830), end: P(280, 200), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // Feathers: rows of soft scales down the neck.
    ctx.setLineCap(.round)
    for row in 0..<7 {
        let y = 500 - CGFloat(row) * 62
        for col in 0..<4 {
            let x = 290 + CGFloat(col) * 78 + CGFloat(row % 2) * 39 - CGFloat(row) * 8
            ctx.setStrokeColor(color(0x6E0A1C, 0.2))
            ctx.setLineWidth(9 * k)
            ctx.addArc(center: P(x, y + 30), radius: 40 * k, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false)
            ctx.strokePath()
            ctx.setStrokeColor(color(0xFF8A6A, 0.12))
            ctx.setLineWidth(5 * k)
            ctx.addArc(center: P(x, y + 38), radius: 40 * k, startAngle: .pi * 1.2, endAngle: .pi * 1.8, clockwise: false)
            ctx.strokePath()
        }
    }
    // Light along the crown.
    let rim = CGGradient(colorsSpace: cs, colors: [color(0xFFFFFF, 0.28), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(rim, startCenter: P(470, 800), startRadius: 0, endCenter: P(470, 800), endRadius: 220 * k, options: [])
    ctx.restoreGState()

    // Bare face: cream skin with lines of tiny dark feathers, from the eye to the beak.
    let face = path { p in
        p.move(to: P(520, 712))
        p.addCurve(to: P(668, 752), control1: P(560, 752), control2: P(620, 768))
        p.addLine(to: P(690, 548))
        p.addCurve(to: P(548, 560), control1: P(640, 520), control2: P(580, 526))
        p.addCurve(to: P(520, 712), control1: P(510, 600), control2: P(500, 670))
        p.closeSubpath()
    }
    fill(face, gradient([0xFFFBF4, 0xF3E6D6, 0xE2CDB8], [0, 0.6, 1]), from: P(560, 760), to: P(640, 530))
    ctx.saveGState()
    ctx.addPath(face)
    ctx.clip()
    ctx.setLineCap(.round)
    for (i, y) in ([614, 592, 570, 548] as [CGFloat]).enumerated() {
        ctx.setStrokeColor(color(0x8E1A24, 0.7 - CGFloat(i) * 0.1))
        ctx.setLineWidth(5 * k)
        ctx.move(to: P(548, y + 20))
        ctx.addCurve(to: P(690, y - 4), control1: P(590, y - 6), control2: P(640, y - 14))
        ctx.strokePath()
    }
    ctx.restoreGState()

    // Eye: amber iris, black pupil, a sharp highlight.
    ctx.setFillColor(color(0x1A0E0A))
    ctx.fillEllipse(in: CGRect(x: 560 * k, y: 636 * k, width: 76 * k, height: 76 * k))
    ctx.drawRadialGradient(gradient([0xFFE9A0, 0xF4B63C]), startCenter: P(598, 674), startRadius: 0,
                           endCenter: P(598, 674), endRadius: 32 * k, options: [])
    ctx.setFillColor(color(0x0E0A08))
    ctx.fillEllipse(in: CGRect(x: 582 * k, y: 658 * k, width: 32 * k, height: 32 * k))
    ctx.setFillColor(color(0xFFFFFF, 0.95))
    ctx.fillEllipse(in: CGRect(x: 600 * k, y: 672 * k, width: 11 * k, height: 11 * k))
    let lid = path { p in
        p.move(to: P(552, 690))
        p.addCurve(to: P(644, 694), control1: P(580, 704), control2: P(620, 706))
        p.addLine(to: P(646, 722))
        p.addLine(to: P(550, 722))
        p.closeSubpath()
    }
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: 558 * k, y: 634 * k, width: 80 * k, height: 80 * k))
    ctx.clip()
    fill(lid, gradient([0xF6EBDD, 0xE9D9C6]), from: P(598, 722), to: P(598, 690))
    ctx.setStrokeColor(color(0x1A0E0A))
    ctx.setLineWidth(6 * k)
    ctx.move(to: P(552, 690))
    ctx.addCurve(to: P(644, 694), control1: P(580, 704), control2: P(620, 706))
    ctx.strokePath()
    ctx.restoreGState()

    // Beak: a big ivory hook over a black lower mandible.
    let lower = path { p in
        p.move(to: P(690, 556))
        p.addCurve(to: P(800, 520), control1: P(730, 560), control2: P(780, 548))
        p.addCurve(to: P(760, 436), control1: P(818, 490), control2: P(800, 446))
        p.addCurve(to: P(668, 486), control1: P(720, 428), control2: P(682, 450))
        p.closeSubpath()
    }
    fill(lower, gradient([0x3A3B44, 0x16161B]), from: P(740, 560), to: P(740, 430))
    let upper = path { p in
        p.move(to: P(664, 760))
        p.addCurve(to: P(870, 600), control1: P(770, 790), control2: P(860, 720))
        p.addCurve(to: P(840, 412), control1: P(880, 520), control2: P(866, 450))
        p.addCurve(to: P(812, 470), control1: P(828, 420), control2: P(820, 448))
        p.addCurve(to: P(690, 556), control1: P(790, 520), control2: P(740, 552))
        p.addCurve(to: P(664, 760), control1: P(676, 620), control2: P(660, 700))
        p.closeSubpath()
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6 * k), blur: 18 * k, color: color(0x000000, 0.45))
    ctx.addPath(upper)
    ctx.setFillColor(color(0xEFE3CF))
    ctx.fillPath()
    ctx.restoreGState()
    fill(upper, gradient([0xFFF8EC, 0xEEDFC6, 0xB9A27E, 0x3A332C], [0, 0.45, 0.78, 1]), from: P(700, 780), to: P(850, 430))
    ctx.saveGState()
    ctx.addPath(upper)
    ctx.clip()
    // Gloss along the top of the beak.
    ctx.setStrokeColor(color(0xFFFFFF, 0.55))
    ctx.setLineWidth(12 * k)
    ctx.setLineCap(.round)
    ctx.move(to: P(700, 748))
    ctx.addCurve(to: P(842, 640), control1: P(760, 762), control2: P(820, 720))
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState()
}

func png(side: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let gc = NSGraphicsContext(bitmapImageRep: rep)!
    gc.cgContext.interpolationQuality = .high
    gc.cgContext.setShouldAntialias(true)
    drawIcon(gc.cgContext, CGFloat(side))
    gc.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let iconset = out + "/AppIcon.iconset"
try FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(side: base).write(to: URL(fileURLWithPath: "\(iconset)/icon_\(base)x\(base).png"))
    try png(side: base * 2).write(to: URL(fileURLWithPath: "\(iconset)/icon_\(base)x\(base)@2x.png"))
}
try png(side: 1024).write(to: URL(fileURLWithPath: out + "/icon-1024.png"))
print("wrote \(iconset) and \(out)/icon-1024.png")
