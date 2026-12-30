import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for (size, name) in [(16,"16x16"),(32,"16x16@2x"),(32,"32x32"),(64,"32x32@2x"),
                     (128,"128x128"),(256,"128x128@2x"),(256,"256x256"),(512,"256x256@2x"),
                     (512,"512x512"),(1024,"512x512@2x")] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(size) / 1024)
    transform.concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 78, y: 78, width: 868, height: 868), xRadius: 201, yRadius: 201)
    NSGradient(starting: NSColor(srgbRed: 0.14, green: 0.28, blue: 0.36, alpha: 1),
               ending: NSColor(srgbRed: 0.045, green: 0.09, blue: 0.16, alpha: 1))!.draw(in: tile, angle: -60)
    let grid = NSBezierPath()
    grid.lineWidth = 8
    for y in [340.0, 512, 684] {
        grid.move(to: NSPoint(x: 248, y: y)); grid.line(to: NSPoint(x: 776, y: y))
    }
    NSColor.white.withAlphaComponent(0.18).setStroke()
    grid.stroke()
    let wave = NSBezierPath()
    wave.lineWidth = 49
    wave.lineCapStyle = .round
    wave.lineJoinStyle = .round
    wave.move(to: NSPoint(x: 245, y: 480))
    for (x, y) in [(345.0, 480.0),(418, 680),(516, 354),(600, 572),(660, 480),(780, 480)] {
        wave.line(to: NSPoint(x: x, y: y))
    }
    NSColor(srgbRed: 0.48, green: 0.93, blue: 0.85, alpha: 1).setStroke()
    wave.stroke()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("icon_" + name + ".png"))
}
