// Draws the disk image background as one TIFF with standard and Retina versions.
// Icon positions must match layout.py.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
// Slightly larger than the window, so a different title bar height never shows a gap.
let canvas = NSSize(width: 480, height: 300)
let visible = NSSize(width: 440, height: 230)
let iconY: CGFloat = 88

let top = NSColor(srgbRed: 0.992, green: 0.973, blue: 0.941, alpha: 1)
let bottom = NSColor(srgbRed: 0.957, green: 0.914, blue: 0.851, alpha: 1)
let cocoa = NSColor(srgbRed: 0.42, green: 0.26, blue: 0.19, alpha: 1)
let latte = NSColor(srgbRed: 0.72, green: 0.52, blue: 0.36, alpha: 1)

/// A coffee cup seen from above, mostly outside the window.
func drawCup(center: NSPoint, radius: CGFloat) {
    func circle(_ r: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
    }
    latte.withAlphaComponent(0.13).setFill()
    circle(radius * 0.72).fill()
    for (scale, width, alpha) in [(1.0, 1.0, 0.28), (0.80, 1.5, 0.38)] as [(CGFloat, CGFloat, CGFloat)] {
        let rim = circle(radius * scale)
        rim.lineWidth = width
        latte.withAlphaComponent(alpha).setStroke()
        rim.stroke()
    }
}

func draw() {
    NSGradient(starting: top, ending: bottom)?.draw(in: NSRect(origin: .zero, size: canvas), angle: 90)

    drawCup(center: NSPoint(x: -8, y: -12), radius: 74)
    drawCup(center: NSPoint(x: visible.width + 10, y: visible.height + 14), radius: 88)

    let middle = visible.width / 2
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: middle - 24, y: iconY))
    arrow.line(to: NSPoint(x: middle + 24, y: iconY))
    arrow.move(to: NSPoint(x: middle + 16, y: iconY - 8))
    arrow.line(to: NSPoint(x: middle + 24, y: iconY))
    arrow.line(to: NSPoint(x: middle + 16, y: iconY + 8))
    arrow.lineWidth = 1.75
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    cocoa.withAlphaComponent(0.8).setStroke()
    arrow.stroke()

    let caption = NSAttributedString(string: "Drag Cafe to Applications", attributes: [
        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: cocoa,
    ])
    let size = caption.size()
    caption.draw(at: NSPoint(x: middle - size.width / 2, y: 187 - size.height / 2))
}

let versions = [1, 2].map { scale -> NSBitmapImageRep in
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(canvas.width) * scale, pixelsHigh: Int(canvas.height) * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
        .retagging(with: .sRGB) else { fatalError("Could not create the background bitmap") }
    bitmap.size = canvas
    guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Could not draw the background")
    }
    // Use top-left coordinates, like Finder's icon positions.
    context.cgContext.translateBy(x: 0, y: canvas.height)
    context.cgContext.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
    draw()
    NSGraphicsContext.current = nil
    return bitmap
}
guard let tiff = NSBitmapImageRep.representationOfImageReps(
    in: versions, using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])
else { fatalError("Could not encode the background") }
try tiff.write(to: output)
