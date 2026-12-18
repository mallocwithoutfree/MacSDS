// Renders the MacSDS app icon layers (1024 x 1024 PNG) for App/AppIcon.icon.
// Run: swift tools/icon/render.swift App/AppIcon.icon/Assets
// Palette from bigjim.tv's console.css: near-black olive #0b0d09, phosphor green #86f08f / #2f7d48,
// pale phosphor #d5ffd9, amber rgba(255,191,60) / #f2c230.
import AppKit
import CoreGraphics

let size = 1024.0
let center = CGPoint(x: size / 2, y: size / 2)
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, alpha: alpha)
}

func render(_ name: String, _ draw: (CGContext) -> Void) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(context)
    let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
    print("wrote", name)
}

let scopeRadius = 345.0

// The scope face: phosphor rings, crosshair, amber sweep with its fading trail, and contacts.
render("scope.png") { c in
    // Face: dark green, a little lighter in the middle, like a lit CRT.
    c.saveGState()
    c.addEllipse(in: CGRect(x: center.x - scopeRadius, y: center.y - scopeRadius, width: scopeRadius * 2, height: scopeRadius * 2))
    c.clip()
    let face = CGGradient(colorsSpace: nil, colors: [color(0x16301c), color(0x0b140c), color(0x060906)] as CFArray,
                          locations: [0, 0.7, 1])!
    c.drawRadialGradient(face, startCenter: center, startRadius: 0, endCenter: center, endRadius: scopeRadius, options: [])

    // Sweep trail: thin wedges, amber fading out over 75 degrees behind the beam.
    let beam = 52.0 * .pi / 180  // beam angle (up and to the right)
    let trail = 90.0 * .pi / 180
    let steps = 150
    for i in 0..<steps {
        let f = Double(i) / Double(steps)
        let a0 = beam - trail * (1 - f)
        let a1 = a0 + trail / Double(steps) + 0.002
        c.move(to: center)
        c.addArc(center: center, radius: scopeRadius, startAngle: a0, endAngle: a1, clockwise: false)
        c.closePath()
        c.setFillColor(color(0xffbf3c, 0.62 * pow(f, 1.8)))
        c.fillPath()
    }

    // Range rings and crosshair, phosphor green.
    c.setStrokeColor(color(0x3c9a5a, 0.95))
    c.setLineWidth(5)
    for r in [0.25, 0.5, 0.75] {
        let rr = scopeRadius * r
        c.strokeEllipse(in: CGRect(x: center.x - rr, y: center.y - rr, width: rr * 2, height: rr * 2))
    }
    c.setLineWidth(4)
    c.move(to: CGPoint(x: center.x - scopeRadius, y: center.y)); c.addLine(to: CGPoint(x: center.x + scopeRadius, y: center.y))
    c.move(to: CGPoint(x: center.x, y: center.y - scopeRadius)); c.addLine(to: CGPoint(x: center.x, y: center.y + scopeRadius))
    c.strokePath()

    // The beam itself: a bright amber line with a glow.
    c.setShadow(offset: .zero, blur: 28, color: color(0xffbf3c, 0.9))
    c.setStrokeColor(color(0xf2c230))
    c.setLineWidth(12)
    c.setLineCap(.round)
    c.move(to: center)
    c.addLine(to: CGPoint(x: center.x + cos(beam) * (scopeRadius - 8), y: center.y + sin(beam) * (scopeRadius - 8)))
    c.strokePath()

    // Contacts: green blips with glow; the one just swept is brightest.
    for (angle, r, size, alpha) in [(38.0, 0.62, 40.0, 1.0), (-35.0, 0.42, 26.0, 0.6), (155.0, 0.76, 24.0, 0.4)] {
        let a = angle * .pi / 180
        let p = CGPoint(x: center.x + cos(a) * scopeRadius * r, y: center.y + sin(a) * scopeRadius * r)
        c.setShadow(offset: .zero, blur: 30, color: color(0x86f08f, alpha))
        c.setFillColor(color(0xd5ffd9, alpha))
        c.fillEllipse(in: CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size))
    }
    c.restoreGState()

    // Hub.
    c.setShadow(offset: .zero, blur: 16, color: color(0xffbf3c, 0.8))
    c.setFillColor(color(0xf2c230))
    c.fillEllipse(in: CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28))
}

// The bezel: a ring around the scope with tick marks, drawn opaque; the glass group gives it depth.
render("bezel.png") { c in
    let outer = scopeRadius + 58
    let inner = scopeRadius + 6
    c.addEllipse(in: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2))
    c.addEllipse(in: CGRect(x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2))
    c.setFillColor(color(0x5b6650))
    c.fillPath(using: .evenOdd)
    // Tick marks every 10 degrees, longer every 30, cut out of the ring.
    c.setBlendMode(.clear)
    for i in 0..<36 {
        let a = Double(i) * 10 * .pi / 180
        let long = i % 3 == 0
        let r0 = inner + 12, r1 = inner + (long ? 40 : 24)
        c.setLineWidth(long ? 9 : 6)
        c.setLineCap(.round)
        c.move(to: CGPoint(x: center.x + cos(a) * r0, y: center.y + sin(a) * r0))
        c.addLine(to: CGPoint(x: center.x + cos(a) * r1, y: center.y + sin(a) * r1))
        c.strokePath()
    }
}
