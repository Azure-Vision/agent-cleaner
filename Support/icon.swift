// 画图标：一把扫帚扫过，扬起几颗亮点。
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
func pill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}
func P(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }

/// 四角星，边向内弯。
func sparkle(_ c: NSPoint, _ r: CGFloat) -> NSBezierPath {
    let p = NSBezierPath(), k = r * 0.14
    p.move(to: P(c.x, c.y + r))
    p.curve(to: P(c.x + r, c.y), controlPoint1: P(c.x + k, c.y + k), controlPoint2: P(c.x + k, c.y + k))
    p.curve(to: P(c.x, c.y - r), controlPoint1: P(c.x + k, c.y - k), controlPoint2: P(c.x + k, c.y - k))
    p.curve(to: P(c.x - r, c.y), controlPoint1: P(c.x - k, c.y - k), controlPoint2: P(c.x - k, c.y - k))
    p.curve(to: P(c.x, c.y + r), controlPoint1: P(c.x - k, c.y + k), controlPoint2: P(c.x - k, c.y + k))
    p.close()
    return p
}

func shadow(_ color: NSColor, _ dy: CGFloat, _ blur: CGFloat, _ scale: CGFloat, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let s = NSShadow()
    s.shadowColor = color
    s.shadowOffset = NSSize(width: 0, height: dy * scale)   // 阴影不随坐标变换缩放
    s.shadowBlurRadius = blur * scale
    s.set()
    body()
    NSGraphicsContext.restoreGraphicsState()
}

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024, small = px <= 32
    let scale = NSAffineTransform()
    scale.scale(by: s)
    scale.concat()

    let plate = pill(100, 100, 824, 824, 186)
    shadow(rgb(0x000000, 0.28), -10, 22, s) { rgb(0x2563EB).setFill(); plate.fill() }
    NSGradient(colors: [rgb(0x4FD1FF), rgb(0x2F7BFF), rgb(0x3B3FE0)])!.draw(in: plate, angle: -70)

    // 扫帚：先竖直画好，再整体倾斜
    NSGraphicsContext.saveGraphicsState()
    let t = NSAffineTransform()
    t.translateX(by: 500, yBy: 500)
    t.rotate(byDegrees: -38)
    t.scale(by: small ? 1.12 : 1)
    t.concat()

    let brush = NSBezierPath()
    brush.move(to: P(-92, -30))
    brush.line(to: P(92, -30))
    brush.curve(to: P(182, -286), controlPoint1: P(112, -130), controlPoint2: P(150, -210))
    brush.curve(to: P(-182, -286), controlPoint1: P(80, -336), controlPoint2: P(-80, -336))
    brush.curve(to: P(-92, -30), controlPoint1: P(-150, -210), controlPoint2: P(-112, -130))
    brush.close()
    brush.lineJoinStyle = .round

    shadow(rgb(0x0B1B6B, 0.35), -16, 34, s) {
        NSGraphicsContext.current!.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        rgb(0xFFFFFF).setFill()
        pill(-29, 20, 58, 370, 29).fill()
        NSGradient(colors: [rgb(0xFFE08A), rgb(0xFFB52E)])!.draw(in: brush, angle: -90)
        rgb(0xFFFFFF).setFill()
        pill(-112, -42, 224, 84, 34).fill()
        NSGraphicsContext.current!.cgContext.endTransparencyLayer()
    }
    if !small {
        rgb(0xE08A00, 0.55).setStroke()
        for (a, b) in [(CGFloat(-36), CGFloat(-74)), (0, 0), (36, 74)] {
            let l = NSBezierPath()
            l.move(to: P(a, -110))
            l.curve(to: P(b, -258), controlPoint1: P(a * 1.1, -160), controlPoint2: P(b * 0.85, -210))
            l.lineWidth = 15
            l.lineCapStyle = .round
            l.stroke()
        }
    }
    NSGraphicsContext.restoreGraphicsState()

    rgb(0xFFFFFF).setFill()
    sparkle(P(690, 345), small ? 120 : 92).fill()
    if !small {
        sparkle(P(800, 490), 50).fill()
        rgb(0xFFFFFF, 0.85).setFill()
        sparkle(P(300, 700), 58).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
