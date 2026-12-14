import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: CGFloat(n), y: CGFloat(n))
        ctx.translateBy(x: 0.09, y: 0.91)
        ctx.scaleBy(x: 0.82, y: -0.82)
        let bg = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 1, height: 1), xRadius: 0.23, yRadius: 0.23)
        NSGradient(colors: [
            NSColor(srgbRed: 0.25, green: 0.83, blue: 1, alpha: 1), .systemBlue,
            NSColor(srgbRed: 0.22, green: 0.14, blue: 0.78, alpha: 1),
        ])!.draw(in: bg, angle: 55)
        ctx.move(to: CGPoint(x: 0.14, y: 0.56))
        ctx.addQuadCurve(to: CGPoint(x: 0.84, y: 0.20), control: CGPoint(x: 0.40, y: 0.26))
        ctx.addQuadCurve(to: CGPoint(x: 0.49, y: 0.85), control: CGPoint(x: 0.79, y: 0.63))
        ctx.addQuadCurve(to: CGPoint(x: 0.43, y: 0.62), control: CGPoint(x: 0.43, y: 0.73))
        ctx.addLine(to: CGPoint(x: 0.68, y: 0.36))
        ctx.addLine(to: CGPoint(x: 0.37, y: 0.56))
        ctx.addQuadCurve(to: CGPoint(x: 0.14, y: 0.56), control: CGPoint(x: 0.28, y: 0.59))
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillPath()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        try image.representation(using: .png, properties: [:])!.write(
            to: folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
