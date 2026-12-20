// Draws the app icon and writes assets/AppIcon.icns:
//   swift tools/icon.swift
import AppKit

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    func grey(_ v: CGFloat) -> CGColor { CGColor(srgbRed: v, green: v, blue: v, alpha: 1) }
    func gradient(_ top: CGFloat, _ bottom: CGFloat) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [grey(top), grey(bottom)] as CFArray, locations: nil)!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
    }
    // Apple's icon grid: an 824 point rounded square in a 1024 point canvas.
    let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(pixels) / 1024), blur: 24 * CGFloat(pixels) / 1024, color: CGColor(gray: 0, alpha: 0.35))
    c.addPath(plate); c.setFillColor(grey(0.1)); c.fillPath()
    c.restoreGState()
    c.addPath(plate); c.clip()

    // The same scene twice: as a negative on the left, as a print on the right.
    for negative in [true, false] {
        c.saveGState()
        c.clip(to: CGRect(x: negative ? 0 : 512, y: 0, width: 512, height: 1024))
        func tone(_ v: CGFloat) -> CGFloat { negative ? 1 - v : v }
        gradient(tone(0.16), tone(0.40))
        c.setFillColor(grey(tone(0.94)))
        c.fillEllipse(in: CGRect(x: 512 - 190, y: 600 - 190, width: 380, height: 380))
        func ridge(_ points: [(CGFloat, CGFloat)], _ v: CGFloat) {
            c.move(to: CGPoint(x: 0, y: 0))
            for p in points { c.addLine(to: CGPoint(x: p.0, y: p.1)) }
            c.addLine(to: CGPoint(x: 1024, y: 0))
            c.closePath(); c.setFillColor(grey(tone(v))); c.fillPath()
        }
        ridge([(0, 330), (330, 520), (470, 400), (640, 560), (1024, 300)], 0.26)
        ridge([(0, 380), (210, 300), (512, 370), (790, 250), (1024, 340)], 0.07)
        c.restoreGState()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(getpid()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", "assets/AppIcon.icns"]
try tool.run()
tool.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
