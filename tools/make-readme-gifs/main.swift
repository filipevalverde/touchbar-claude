import Cocoa

// Renders the README's animated images (docs/images/*.gif) with the app's own drawing code.
//   tools/make-readme-gifs/run.sh
// Writes PNG frames to a temp folder; run.sh turns them into GIFs with ffmpeg.

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let scale: CGFloat = CommandLine.arguments.count > 2 ? CGFloat(Double(CommandLine.arguments[2]) ?? 2) : 2
let fps = 20.0

struct Tile {
    var label: String?
    var draw: (CGContext, CGRect, Double) -> Void      // bar rect, seconds into the loop
}

let bg = NSColor(srgbRed: 30 / 255, green: 30 / 255, blue: 32 / 255, alpha: 1)
let labelColor = NSColor(white: 0.66, alpha: 1)
let width: CGFloat = 1686, margin: CGFloat = 23, gap: CGFloat = 23, barH: CGFloat = 68.5
let labelH: CGFloat = 46

func scene(_ mood: Mood, _ t: Double, title: String = "", subtitle: String = "") -> Scene {
    var s = Scene(mood: mood, t: t, title: title, subtitle: subtitle)
    s.plantGrowth = 1; s.hour = 14
    return s
}

func bar(_ c: CGContext, _ r: CGRect) {
    c.setFillColor(.black)
    c.addPath(CGPath(roundedRect: r, cornerWidth: 18, cornerHeight: 18, transform: nil)); c.fillPath()
}

/// One animation: a grid of tiles (cols wide), `length` seconds long.
func render(_ name: String, tiles: [Tile], cols: Int, length: Double) {
    let rows = Int(ceil(Double(tiles.count) / Double(cols)))
    let labelled = tiles.contains { $0.label != nil }
    let tileW = (width - 2 * margin - CGFloat(cols - 1) * gap) / CGFloat(cols)
    let rowH = barH + (labelled ? labelH : gap)
    let height = margin + CGFloat(rows) * rowH + (labelled ? 0 : margin - gap) + (labelled ? 6 : 0)
    let dir = out.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: dir)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let frames = Int((length * fps).rounded())
    for f in 0..<frames { autoreleasepool {
        let t = Double(f) / fps
        let W = Int(width * scale), H = Int(height * scale)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        let c = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        c.translateBy(x: 0, y: CGFloat(H)); c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        c.interpolationQuality = .none
        c.scaleBy(x: scale, y: scale)
        bg.setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (i, tile) in tiles.enumerated() {
            let col = i % cols, row = i / cols
            let r = CGRect(x: margin + CGFloat(col) * (tileW + gap), y: margin + CGFloat(row) * rowH, width: tileW, height: barH)
            bar(c, r)
            c.saveGState()
            c.addPath(CGPath(roundedRect: r, cornerWidth: 18, cornerHeight: 18, transform: nil)); c.clip()
            // Drawn at the real Touch Bar's size (30 pt tall), then scaled up, text included.
            let k = r.height / 30
            c.translateBy(x: r.minX, y: r.minY); c.scaleBy(x: k, y: k)
            tile.draw(c, CGRect(x: 0, y: 0, width: r.width / k, height: 30), t)
            c.restoreGState()
            if let label = tile.label {
                let p = NSMutableParagraphStyle(); p.alignment = .center
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20, weight: .medium),
                                                        .foregroundColor: labelColor, .paragraphStyle: p]
                NSAttributedString(string: label, attributes: a)
                    .draw(in: NSRect(x: r.minX, y: r.maxY + 6, width: r.width, height: 28))
            }
        }
        NSGraphicsContext.current = nil
        try! rep.representation(using: .png, properties: [:])!
            .write(to: dir.appendingPathComponent(String(format: "f%04d.png", f)))
    } }
    print(name, frames, "frames")
}

func draw(_ c: CGContext, _ r: CGRect, _ s: Scene, compact: Bool = false) {
    Renderer.draw(c, bounds: r, scene: s, compact: compact)
}

Renderer.animatePlantIn = false

// Hero: running the tests.
render("hero", tiles: [Tile(label: nil) { c, r, t in
    var s = scene(.working, 1 + t, subtitle: "Running the tests · \(41 + Int(t))s")
    s.tool = "Bash"; s.prevTool = "Bash"
    draw(c, r, s)
}], cols: 1, length: 4)

// What he does while Claude works.
let tools: [(String, String)] = [("Thinking", ""), ("Reading", "Read"), ("Searching", "Grep"), ("Editing", "Edit"),
                                 ("Commands", "Bash"), ("Web", "WebFetch"), ("Subagent", "Task"), ("Planning", "TodoWrite"),
                                 ("Other tools", "mcp__x__y")]
render("working", tiles: tools.map { (label, tool) in Tile(label: label) { c, r, t in
    var s = scene(.working, 1 + t); s.tool = tool; s.prevTool = tool
    draw(c, r, s)
} }, cols: 3, length: 6)

// Status: searching, needs you, done, details.
let details: SessionDetails = { var d = SessionDetails(); d.model = "claude-opus-5-5"; d.effort = "medium"; return d }()
let limits: Limits = {
    var l = Limits(); let now = Date().timeIntervalSince1970
    l.fiveHour = 58; l.fiveReset = now + 3600 + 600; l.week = 22; l.weekReset = now + 4 * 86400 + 3600
    return l
}()
render("status", tiles: [
    Tile(label: nil) { c, r, t in
        var s = scene(.working, 1 + t, subtitle: "Searching for drawLamp · \(6 + Int(t))s"); s.tool = "Grep"; s.prevTool = "Grep"
        draw(c, r, s)
    },
    Tile(label: nil) { c, r, t in
        var s = scene(.waiting, t, title: "Needs you"); s.options = ["Commit and push", "Not yet"]
        draw(c, r, s)
    },
    Tile(label: nil) { c, r, t in
        draw(c, r, scene(.done, t, title: "Done!", subtitle: "Finished in 2m 4s"))
    },
    Tile(label: nil) { c, r, t in
        let home = r.minX + 8 + 75.5 * r.height / 110
        Renderer.draw(c, bounds: NSRect(x: home - 23, y: r.minY, width: 46, height: r.height), scene: scene(.idle, 2 + t), compact: true)
        DetailsRenderer.draw(c, bounds: r, details: details, limits: limits)
    },
], cols: 1, length: 6)

// Idle acts (each loops within one act slot) and the fancy walks.
let acts: [(String, IdleAct)] = [("Stretch", .stretch), ("Wave", .wave), ("Dance", .dance), ("Jumping jacks", .jumpingJacks),
                                 ("Watch", .watch), ("Coffee", .coffee), ("Juggle", .juggle), ("Night yawn", .nightYawn),
                                 ("Sneeze", .sneeze), ("Bubblegum", .bubblegum), ("Shades", .shades), ("Bubbles", .bubbles),
                                 ("Watering", .water)]
let walks: [(String, IdleWalk)] = [("Kick a ball", .kickBall), ("Hops", .hops), ("Butterfly", .chaseBug)]
var idleTiles: [Tile] = acts.enumerated().map { (i, a) in Tile(label: a.0) { c, r, t in
    idlePreviewAct = a.1; idlePreviewWalk = nil
    var s = scene(.idle, t); s.plantSpecies = i % 9
    draw(c, r, s)
} }
idleTiles[12] = Tile(label: "Watering") { c, r, t in       // he waters from the right end, after walking there
    idlePreviewAct = .water; idlePreviewWalk = nil
    var s = scene(.idle, 0); s.plantSpecies = 3
    s.t = Renderer.idleHalfCycle + t
    draw(c, r, s)
}
idleTiles += walks.enumerated().map { (i, w) in Tile(label: w.0) { c, r, t in
    idlePreviewAct = nil; idlePreviewWalk = w.1
    var s = scene(.idle, 0); s.plantSpecies = (i + 4) % 9
    s.t = Renderer.walkVariantStart + t * Renderer.walkVariantLength / 4.6
    draw(c, r, s)
} }
render("idle", tiles: idleTiles, cols: 4, length: 4.6)
idlePreviewAct = nil; idlePreviewWalk = nil

// When the bar dims: working (the lamp) and idle (bedtime), then you come back.
render("night", tiles: [
    Tile(label: "Working: lamp off, then you're back") { c, r, t in
        var s = scene(.working, 1 + t); s.tool = "Edit"; s.prevTool = "Edit"; s.plantSpecies = 0
        if t < 3.2 { s.sleep = t } else { s.wake = t - 3.2 }
        draw(c, r, s)
    },
    Tile(label: "Idle: bedtime, then you're back") { c, r, t in
        var s = scene(.idle, 0.5); s.plantSpecies = 0
        if t < 4.2 { s.sleep = t } else { s.wake = t - 4.2 }
        draw(c, r, s)
    },
], cols: 2, length: 6)
