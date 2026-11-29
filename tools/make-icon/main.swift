// Draws the app icon from Clawd's own renderer: him standing on a little Touch Bar.
// Rebuild it with:  swiftc -o /tmp/make-icon Sources/Mascot.swift tools/make-icon/main.swift -framework Cocoa
//                   /tmp/make-icon Resources/AppIcon.iconset && iconutil -c icns Resources/AppIcon.iconset
import Cocoa

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = g
    let c = g.cgContext
    c.translateBy(x: 0, y: s); c.scaleBy(x: 1, y: -1)              // top-left origin, like the Touch Bar view

    // macOS icon grid: an 824/1024 rounded square, centred.
    let inset = s * 100 / 1024, side = s - 2 * inset, radius = side * 0.225
    let tile = CGRect(x: inset, y: inset, width: side, height: side)
    let shape = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: s * 0.012), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.35))
    c.addPath(shape); c.setFillColor(CGColor(gray: 0.1, alpha: 1)); c.fillPath()
    c.restoreGState()
    c.saveGState(); c.addPath(shape); c.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        CGColor(srgbRed: 0.20, green: 0.20, blue: 0.23, alpha: 1), CGColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 1)] as CFArray,
        locations: [0, 1])!
    c.drawLinearGradient(grad, start: CGPoint(x: 0, y: tile.minY), end: CGPoint(x: 0, y: tile.maxY), options: [])

    // The Touch Bar he stands on.
    let barW = side * 0.78, barH = side * 0.085
    let barY = inset + side * 0.70
    let bar = CGRect(x: inset + (side - barW) / 2, y: barY, width: barW, height: barH)
    let barPath = CGPath(roundedRect: bar, cornerWidth: barH * 0.35, cornerHeight: barH * 0.35, transform: nil)
    c.addPath(barPath); c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fillPath()
    c.addPath(barPath); c.setStrokeColor(CGColor(gray: 1, alpha: 0.12)); c.setLineWidth(max(1, s * 0.004)); c.strokePath()

    // Clawd (his body spans x 0...107, feet at y 86 in his own units), feet on the bar.
    let m = side * 0.58 / 107
    c.translateBy(x: inset + (side - 107 * m) / 2, y: barY - 86 * m + barH * 0.15)
    c.scaleBy(x: m, y: m)
    Renderer.drawMascot(c, Pose())
    c.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: dir.appendingPathComponent("icon_\(name).png"))
}
print("wrote", dir.path)
