// Draws the DMG window background in bigjim.tv's console palette.
// Run: swift tools/release/dmg-background.swift OUT_DIR   (writes background.png and background-2x.png)
//
// Finder draws a window background at its own size from the top-left corner and never stretches or
// tiles it. So the picture is much larger than the window: the layout sits in the top-left 640 x 440
// points (the window's size), and the grid carries on beyond it for a window the user makes larger.
import AppKit

let width = 2000.0, height = 1400.0   // the whole picture
let windowWidth = 640.0, windowHeight = 440.0
let out = URL(fileURLWithPath: CommandLine.arguments[1])

func color(_ hex: UInt32, _ alpha: Double = 1) -> NSColor {
    NSColor(srgbRed: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, alpha: alpha)
}

func text(_ string: String, size: Double, weight: NSFont.Weight, color c: NSColor, at point: NSPoint, glow: NSColor? = nil) {
    let shadow = NSShadow()
    if let glow { shadow.shadowColor = glow; shadow.shadowBlurRadius = 6; shadow.shadowOffset = .zero }
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: size, weight: weight), .foregroundColor: c,
        .shadow: glow == nil ? NSShadow() : shadow, .kern: size * 0.04,
    ]
    let s = NSAttributedString(string: string, attributes: attributes)
    s.draw(at: NSPoint(x: point.x - s.size().width / 2, y: point.y))
}

func render(scale: Double, name: String) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Console background with a faint grid, as on the site.
    color(0x0d0f0b).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    color(0x86f08f, 0.045).setStroke()
    let grid = NSBezierPath()
    for x in stride(from: 0.0, through: width, by: 32) { grid.move(to: NSPoint(x: x, y: 0)); grid.line(to: NSPoint(x: x, y: height)) }
    for y in stride(from: 0.0, through: height, by: 32) { grid.move(to: NSPoint(x: 0, y: y)); grid.line(to: NSPoint(x: width, y: y)) }
    grid.lineWidth = 1
    grid.stroke()
    // Scan lines.
    color(0x000000, 0.18).setFill()
    for y in stride(from: 0.0, through: height, by: 3) { NSRect(x: 0, y: y, width: width, height: 1).fill() }

    // Title block (top). Finder's coordinates are top-left; AppKit's are bottom-left.
    text("MacSDS", size: 30, weight: .bold, color: color(0xf2c230), at: NSPoint(x: windowWidth / 2, y: height - 62),
         glow: color(0xffbf3c, 0.5))
    text("UNIDEN SDS100 / SDS200 FOR macOS", size: 11, weight: .medium, color: color(0x86f08f, 0.85),
         at: NSPoint(x: windowWidth / 2, y: height - 84), glow: color(0x5aff78, 0.35))

    // Arrow from the app (x 170) to Applications (x 470), icons centred at y 190 from the top.
    let y = height - 190
    color(0xf2c230, 0.85).setStroke()
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 250, y: y)); arrow.line(to: NSPoint(x: 384, y: y))
    arrow.move(to: NSPoint(x: 370, y: y + 10)); arrow.line(to: NSPoint(x: 386, y: y)); arrow.line(to: NSPoint(x: 370, y: y - 10))
    arrow.lineWidth = 3
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    let dash: [CGFloat] = [8, 6]
    arrow.setLineDash(dash, count: 1, phase: 0)
    arrow.stroke()

    // Divider and the bottom row's caption.
    color(0x5b6650, 0.6).setFill()
    NSRect(x: 40, y: height - 272, width: windowWidth - 80, height: 1).fill()
    text("FIRST OPEN: SEE READ ME. macOS ASKS YOU TO ALLOW MacSDS ONCE.", size: 10, weight: .regular,
         color: color(0xd5ffd9, 0.7), at: NSPoint(x: windowWidth / 2, y: height - windowHeight + 14))

    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}

render(scale: 1, name: "background.png")
render(scale: 2, name: "background-2x.png")
