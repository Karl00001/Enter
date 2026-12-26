import AppKit

let path = CommandLine.arguments[1]
func color(_ v: Int, _ opacity: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat(v >> 16) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255,
        alpha: opacity)
}
func drawTile(_ context: CGContext, _ size: Int) {
    let tile = CGPath(
        roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 190, cornerHeight: 190,
        transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 22, color: color(0x000000, 0.23).cgColor)
    context.setFillColor(color(0xffffff).cgColor)
    context.addPath(tile)
    context.fillPath()
    context.restoreGState()
    color(0x000000, 0.08).setStroke()
    let rim = NSBezierPath(
        roundedRect: NSRect(x: 104, y: 106, width: 816, height: 814), xRadius: 186, yRadius: 186)
    rim.lineWidth = 3
    rim.stroke()
    let ink = color(0x000000)
    let width: CGFloat = size <= 32 ? 55 : 48
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: 1024 - y) }
    func draw(_ points: [CGPoint], _ w: CGFloat) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(w)
        context.setStrokeColor(ink.cgColor)
        context.addLines(between: points)
        context.strokePath()
    }
    let originX: CGFloat = size <= 32 ? 208 : 213
    let originY: CGFloat = size <= 32 ? 784 : 765
    let thickness: CGFloat = size <= 16 ? 41 : size <= 32 ? 29 : 20
    draw([point(originX, 214), point(originX, originY)], size >= 64 ? thickness * 0.82 : thickness)
    draw([point(originX, originY), point(831, originY)], thickness)
    let peak = 303.0
    let samples = [(305.0, 420.0, 665.0, 3.75), (420.0, 578.0, 600.0, 2.95), (578.0, 786.0, 515.0, 2.25)]
    for (i, (_, x1, low, _)) in samples.enumerated() {
        if i < 2 {
            draw([point(x1, low + 8), point(x1, peak - 3)], width * (size >= 64 ? 0.53 : 0.68))
        }
    }
    for (x0, x1, low, rate) in samples {
        var curve = [point(x0, peak)]
        for k in 1...100 {
            let t = Double(k) / 100
            let y = peak + (low - peak) * (1 - exp(-rate * t)) / (1 - exp(-rate))
            curve.append(point(x0 + (x1 - x0) * t, y))
        }
        draw(curve, width)
    }
}
for n in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = n * scale
        let bmp = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bmp)!
        let c = NSGraphicsContext.current!.cgContext
        c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
        drawTile(c, size)
        let suffix = scale == 2 ? "@2x" : ""
        try bmp.representation(using: .png, properties: [:])!.write(
            to: URL(fileURLWithPath: "\(path)/icon_\(n)x\(n)\(suffix).png"))
    }
}
func block(_ name: String, _ payload: Data) -> Data {
    var n = UInt32(payload.count + 8).bigEndian
    return Data(name.utf8) + Data(bytes: &n, count: 4) + payload
}
var all = Data()
for (code, file) in [
    ("icp4", "16"), ("icp5", "32"), ("ic11", "16x16@2x"), ("ic12", "32x32@2x"), ("ic07", "128"), ("ic08", "256"),
    ("ic09", "512"), ("ic13", "128x128@2x"), ("ic14", "256x256@2x"), ("ic10", "512x512@2x"),
] {
    let f = file.contains("x") ? file : "\(file)x\(file)"
    all += block(code, try Data(contentsOf: URL(fileURLWithPath: "\(path)/icon_\(f).png")))
}
try block("icns", all).write(to: URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("icns"))
