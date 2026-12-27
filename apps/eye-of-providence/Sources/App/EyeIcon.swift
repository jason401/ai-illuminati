import Cocoa

// Independent icon renderer for Eye of Providence (menu bar status icon + 1024px app icon).
enum EyeMenuIconState: Equatable {
    case disconnected
    case ready
    case listening
    case working(phase: Double)
    case stopped
}

func eyeMenuBarIcon(state: EyeMenuIconState, fullAccess: Bool) -> NSImage {
    let size = NSSize(width: 22, height: 18)
    let colored = fullAccess || { if case .stopped = state { return true }; return false }()
    let image = NSImage(size: size, flipped: false) { _ in
        let ink: NSColor = colored ? .labelColor : .black
        ink.setStroke()
        ink.setFill()

        let center = NSPoint(x: 10, y: 9)
        let halfW: CGFloat = 7.0
        let bulge: CGFloat = 4.6
        let eye = NSBezierPath()
        eye.move(to: NSPoint(x: center.x - halfW, y: center.y))
        eye.curve(to: NSPoint(x: center.x + halfW, y: center.y),
                  controlPoint1: NSPoint(x: center.x - halfW * 0.45, y: center.y + bulge),
                  controlPoint2: NSPoint(x: center.x + halfW * 0.45, y: center.y + bulge))
        eye.curve(to: NSPoint(x: center.x - halfW, y: center.y),
                  controlPoint1: NSPoint(x: center.x + halfW * 0.45, y: center.y - bulge),
                  controlPoint2: NSPoint(x: center.x - halfW * 0.45, y: center.y - bulge))
        eye.close()
        eye.lineWidth = 1.35

        switch state {
        case .disconnected:
            ink.withAlphaComponent(0.48).setStroke()
            eye.stroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 2.1, y: center.y - 2.1, width: 4.2, height: 4.2))
            ring.lineWidth = 1.1
            ring.stroke()
        case .ready:
            eye.stroke()
            NSBezierPath(ovalIn: NSRect(x: center.x - 2.2, y: center.y - 2.2, width: 4.4, height: 4.4)).fill()
        case .listening:
            eye.stroke()
            NSBezierPath(ovalIn: NSRect(x: center.x - 2.2, y: center.y - 2.2, width: 4.4, height: 4.4)).fill()
            // Subtle sound-wave arc on the right side
            let wave = NSBezierPath()
            wave.appendArc(withCenter: NSPoint(x: 17.2, y: 9), radius: 2.6, startAngle: -42, endAngle: 42)
            wave.lineWidth = 1.2
            wave.stroke()
        case .working(let phase):
            eye.stroke()
            let dx = CGFloat(cos(phase) * 1.4)
            let dy = CGFloat(sin(phase) * 0.7)
            NSBezierPath(ovalIn: NSRect(x: center.x + dx - 2.2, y: center.y + dy - 2.2, width: 4.4, height: 4.4)).fill()
            let outer = NSBezierPath(ovalIn: NSRect(x: center.x - 3.6, y: center.y - 3.6, width: 7.2, height: 7.2))
            outer.lineWidth = 0.85
            ink.withAlphaComponent(0.55).setStroke()
            outer.stroke()
        case .stopped:
            eye.stroke()
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - 2.2, y: center.y - 2.2, width: 4.4, height: 4.4)).fill()
        }

        if fullAccess {
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: 16.5, y: 12.2, width: 4.6, height: 4.6)).fill()
        }
        return true
    }
    image.isTemplate = !colored
    image.accessibilityDescription = "Eye of Providence"
    return image
}

// 1024-grid app icon for Finder, Applications, and macOS System Settings Privacy lists.
func drawEyeAppIcon(in rect: NSRect) {
    let s = rect.width / 1024
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
    let tile = NSBezierPath(roundedRect: NSRect(origin: p(100, 100), size: NSSize(width: 824 * s, height: 824 * s)),
                            xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: NSColor(srgbRed: 0.08, green: 0.16, blue: 0.24, alpha: 1),
               ending: NSColor(srgbRed: 0.03, green: 0.07, blue: 0.12, alpha: 1))?.draw(in: tile, angle: -90)

    let center = p(512, 512)
    let cyanGlow = NSColor(srgbRed: 0.34, green: 0.82, blue: 0.96, alpha: 1)
    let gold = NSColor(srgbRed: 0.98, green: 0.85, blue: 0.48, alpha: 1)

    NSGraphicsContext.saveGraphicsState()
    tile.addClip()
    let aura = NSBezierPath(ovalIn: NSRect(x: center.x - 360 * s, y: center.y - 360 * s, width: 720 * s, height: 720 * s))
    NSGradient(starting: cyanGlow.withAlphaComponent(0.32), ending: cyanGlow.withAlphaComponent(0))?
        .draw(in: aura, relativeCenterPosition: .zero)
    NSGraphicsContext.restoreGraphicsState()

    // Outer eye contour
    let eye = NSBezierPath()
    eye.move(to: p(190, 512))
    eye.curve(to: p(834, 512), controlPoint1: p(350, 725), controlPoint2: p(674, 725))
    eye.curve(to: p(190, 512), controlPoint1: p(674, 299), controlPoint2: p(350, 299))
    eye.close()
    NSColor(srgbRed: 0.05, green: 0.10, blue: 0.17, alpha: 0.92).setFill()
    eye.fill()
    gold.setStroke()
    eye.lineWidth = 32 * s
    eye.lineJoinStyle = .round
    eye.stroke()

    // Iris ring + pupil + glint
    let iris = NSBezierPath(ovalIn: NSRect(x: center.x - 128 * s, y: center.y - 128 * s, width: 256 * s, height: 256 * s))
    cyanGlow.withAlphaComponent(0.92).setFill()
    iris.fill()
    gold.setStroke()
    iris.lineWidth = 14 * s
    iris.stroke()

    NSColor(srgbRed: 0.05, green: 0.08, blue: 0.14, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: center.x - 58 * s, y: center.y - 58 * s, width: 116 * s, height: 116 * s)).fill()

    NSColor.white.withAlphaComponent(0.9).setFill()
    NSBezierPath(ovalIn: NSRect(x: center.x + 26 * s, y: center.y + 30 * s, width: 34 * s, height: 34 * s)).fill()
}
