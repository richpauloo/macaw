import AppKit

/// Macaw's menu-bar icon: a little parrot, drawn here (no image files). It's a template
/// image, so macOS tints it to match the menu bar, except while you dictate, when the
/// parrot turns scarlet.
enum ParrotGlyph {
    enum Style { case ready, busy, recording, attention, off }

    static let size = NSSize(width: 18, height: 18)

    static func image(_ style: Style, description: String) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(style, in: ctx, rect: rect)
            return true
        }
        image.isTemplate = style != .recording
        image.accessibilityDescription = description
        return image
    }

    /// The parrot on a 100-unit grid, facing right, perched.
    static func body() -> CGPath {
        let p = CGMutablePath()
        // Head, neck, chest and back, down to the base of the tail.
        p.move(to: CGPoint(x: 48, y: 90))
        p.addCurve(to: CGPoint(x: 78, y: 84), control1: CGPoint(x: 58, y: 97), control2: CGPoint(x: 72, y: 94))
        p.addCurve(to: CGPoint(x: 80, y: 62), control1: CGPoint(x: 82, y: 78), control2: CGPoint(x: 83, y: 68))
        p.addCurve(to: CGPoint(x: 72, y: 34), control1: CGPoint(x: 80, y: 52), control2: CGPoint(x: 78, y: 42))
        p.addCurve(to: CGPoint(x: 52, y: 22), control1: CGPoint(x: 66, y: 27), control2: CGPoint(x: 58, y: 23))
        // Tail: long, down to the left.
        p.addLine(to: CGPoint(x: 30, y: 2))
        p.addCurve(to: CGPoint(x: 22, y: 6), control1: CGPoint(x: 26, y: 0), control2: CGPoint(x: 21, y: 2))
        p.addLine(to: CGPoint(x: 40, y: 30))
        // Back up to the crown.
        p.addCurve(to: CGPoint(x: 36, y: 62), control1: CGPoint(x: 33, y: 40), control2: CGPoint(x: 31, y: 52))
        p.addCurve(to: CGPoint(x: 48, y: 90), control1: CGPoint(x: 40, y: 74), control2: CGPoint(x: 40, y: 84))
        p.closeSubpath()

        // The big hooked beak.
        let beak = CGMutablePath()
        beak.move(to: CGPoint(x: 74, y: 88))
        beak.addCurve(to: CGPoint(x: 96, y: 72), control1: CGPoint(x: 86, y: 92), control2: CGPoint(x: 96, y: 84))
        beak.addCurve(to: CGPoint(x: 88, y: 56), control1: CGPoint(x: 97, y: 64), control2: CGPoint(x: 93, y: 58))
        beak.addCurve(to: CGPoint(x: 86, y: 66), control1: CGPoint(x: 88, y: 60), control2: CGPoint(x: 88, y: 64))
        beak.addCurve(to: CGPoint(x: 76, y: 66), control1: CGPoint(x: 83, y: 68), control2: CGPoint(x: 79, y: 68))
        beak.closeSubpath()
        p.addPath(beak)
        return p
    }

    private static func draw(_ style: Style, in ctx: CGContext, rect: NSRect) {
        // The parrot fills about 90% of the square, like the system's menu-bar symbols.
        let k = rect.width / 100 * 0.9
        ctx.saveGState()
        ctx.translateBy(x: rect.width * 0.05, y: rect.height * 0.05)
        ctx.scaleBy(x: k, y: k)
        let color: CGColor = style == .recording ? NSColor.systemRed.cgColor : NSColor.black.cgColor
        let alpha: CGFloat = style == .busy ? 0.45 : 1

        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(color)
        ctx.addPath(body())
        ctx.fillPath()

        // Cut-outs: the eye, the line between beak and face, the edge of the wing.
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: CGRect(x: 61, y: 72, width: 9, height: 9))
        ctx.setLineCap(.round)
        ctx.setLineWidth(3.6)
        ctx.move(to: CGPoint(x: 76, y: 88))
        ctx.addCurve(to: CGPoint(x: 78, y: 67), control1: CGPoint(x: 72, y: 81), control2: CGPoint(x: 72, y: 72))
        ctx.strokePath()
        ctx.setLineWidth(5)
        ctx.move(to: CGPoint(x: 46, y: 60))
        ctx.addCurve(to: CGPoint(x: 52, y: 26), control1: CGPoint(x: 58, y: 52), control2: CGPoint(x: 62, y: 34))
        ctx.strokePath()

        switch style {
        case .off:
            // A slash, with a gap so it reads against the parrot.
            ctx.setLineWidth(16)
            ctx.move(to: CGPoint(x: 8, y: 96)); ctx.addLine(to: CGPoint(x: 96, y: 4))
            ctx.strokePath()
            ctx.setBlendMode(.normal)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(7)
            ctx.move(to: CGPoint(x: 8, y: 96)); ctx.addLine(to: CGPoint(x: 96, y: 4))
            ctx.strokePath()
        case .attention:
            // A small "!" badge at the top left.
            ctx.fillEllipse(in: CGRect(x: -4, y: 58, width: 46, height: 46))
            ctx.setBlendMode(.normal)
            ctx.setFillColor(color)
            ctx.fillEllipse(in: CGRect(x: 2, y: 64, width: 34, height: 34))
            ctx.setBlendMode(.clear)
            ctx.fill(CGRect(x: 16, y: 76, width: 6, height: 17))
            ctx.fillEllipse(in: CGRect(x: 15.5, y: 67, width: 7, height: 7))
        default:
            break
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}
