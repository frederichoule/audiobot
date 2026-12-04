import AppKit
let root = CommandLine.arguments[1]
struct Seg: Decodable { let track: String; let who: String; let start: Double; let end: Double }
struct TL: Decodable { let duration: Double; let segments: [Seg] }
let tl = try JSONDecoder().decode(TL.self, from: Data(contentsOf: URL(fileURLWithPath: root + "/timeline.json")))
let W = 1920, H = 1080
let tiles = [("Marc Lavoie", NSColor(calibratedRed: 0.55, green: 0.35, blue: 0.75, alpha: 1)),
             ("Julie Chen", NSColor(calibratedRed: 0.2, green: 0.55, blue: 0.45, alpha: 1)),
             ("You", NSColor(calibratedRed: 0.75, green: 0.45, blue: 0.2, alpha: 1))]
func draw(active: String?) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(calibratedRed: 0.125, green: 0.13, blue: 0.14, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: W, height: H).fill()
    let tw = 580.0, th = 420.0, gap = 30.0, y = 360.0
    var x = (Double(W) - 3 * tw - 2 * gap) / 2
    for (name, color) in tiles {
        let r = NSRect(x: x, y: y, width: tw, height: th)
        NSColor(calibratedRed: 0.235, green: 0.25, blue: 0.26, alpha: 1).setFill()
        NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14).fill()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: r.midX - 70, y: r.midY - 50, width: 140, height: 140)).fill()
        let initial = String(name.prefix(1)) as NSString
        initial.draw(at: NSPoint(x: r.midX - 22, y: r.midY - 10), withAttributes: [.font: NSFont.systemFont(ofSize: 64, weight: .medium), .foregroundColor: NSColor.white])
        (name as NSString).draw(at: NSPoint(x: r.minX + 18, y: r.minY + 14), withAttributes: [.font: NSFont.systemFont(ofSize: 24, weight: .medium), .foregroundColor: NSColor.white])
        if name == active {
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: 3, dy: 3), xRadius: 12, yRadius: 12)
            ring.lineWidth = 6
            NSColor(calibratedRed: 0.54, green: 0.71, blue: 0.97, alpha: 1).setStroke(); ring.stroke()
            NSColor(calibratedRed: 0.54, green: 0.71, blue: 0.97, alpha: 1).setFill()
            for (i, h) in [14.0, 26.0, 18.0].enumerated() {
                NSBezierPath(roundedRect: NSRect(x: r.maxX - 60 + Double(i) * 12, y: r.maxY - 50, width: 7, height: h), xRadius: 3, yRadius: 3).fill()
            }
        }
        x += tw + gap
    }
    ("abc-defg-hij  |  Weekly sync" as NSString).draw(at: NSPoint(x: 40, y: 40), withAttributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor(white: 0.85, alpha: 1)])
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7])!
}
var count = 0
for t in stride(from: 0.0, to: tl.duration, by: 1.0) {
    let seg = tl.segments.first { t >= $0.start + 0.3 && t <= $0.end + 0.3 }
    let active = seg.map { $0.track == "mic" ? "You" : $0.who }
    let name = String(format: "%09d.jpg", Int(t * 1000))
    try draw(active: active).write(to: URL(fileURLWithPath: root + "/meeting/frames/" + name))
    count += 1
}
print("\(count) frames")
