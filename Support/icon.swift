// 画图标：三条逐渐变短、变淡的横条，像进程列表被扫走；右上一颗亮点。
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x * s, y: y * s, width: w * s, height: h * s), xRadius: r * s, yRadius: r * s)
    }
    NSColor(srgbRed: 0.05, green: 0.36, blue: 0.34, alpha: 1).setFill()
    rounded(100, 100, 824, 824, 186).fill()
    for (i, (w, a)) in [(CGFloat(300), CGFloat(1)), (440, 0.72), (560, 0.42)].enumerated() {
        NSColor(white: 1, alpha: a).setFill()
        rounded(232, 600 - CGFloat(i) * 150, w, 84, 42).fill()
    }
    let c = NSPoint(x: 706 * s, y: 690 * s), long = 130 * s, short = 34 * s
    let star = NSBezierPath()
    for k in 0..<8 {
        let a = CGFloat(k) * .pi / 4 + .pi / 2, r = k % 2 == 0 ? long : short
        let pt = NSPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
        k == 0 ? star.move(to: pt) : star.line(to: pt)
    }
    star.close()
    NSColor(srgbRed: 1, green: 0.80, blue: 0.30, alpha: 1).setFill()
    star.fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
