import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let backgroundTop = NSColor(srgbRed: 0.61, green: 0.32, blue: 0.22, alpha: 1)
let backgroundBottom = NSColor(srgbRed: 0.28, green: 0.12, blue: 0.09, alpha: 1)
let cream = NSColor(srgbRed: 1, green: 0.91, blue: 0.77, alpha: 1)

func stroke(_ path: NSBezierPath, width: CGFloat) {
    cream.setStroke()
    path.lineWidth = width
    path.lineCapStyle = .round
    path.stroke()
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bounds = NSRect(x: 0, y: 0, width: pixels, height: pixels)
        let image = NSImage(size: bounds.size, flipped: false) { _ in
            let transform = NSAffineTransform()
            transform.scale(by: CGFloat(pixels) / 1024)
            transform.concat()

            let tile = NSBezierPath(roundedRect: NSRect(x: 72, y: 72, width: 880, height: 880),
                                    xRadius: 196, yRadius: 196)
            NSGradient(starting: backgroundBottom, ending: backgroundTop)?.draw(in: tile, angle: 90)

            let handle = NSBezierPath()
            handle.move(to: NSPoint(x: 615, y: 551))
            handle.curve(to: NSPoint(x: 602, y: 413), controlPoint1: NSPoint(x: 807, y: 576),
                         controlPoint2: NSPoint(x: 762, y: 419))
            stroke(handle, width: 42)

            let cup = NSBezierPath()
            cup.move(to: NSPoint(x: 300, y: 584))
            cup.line(to: NSPoint(x: 647, y: 584))
            cup.curve(to: NSPoint(x: 472, y: 340), controlPoint1: NSPoint(x: 647, y: 439),
                      controlPoint2: NSPoint(x: 590, y: 340))
            cup.curve(to: NSPoint(x: 300, y: 584), controlPoint1: NSPoint(x: 354, y: 340),
                      controlPoint2: NSPoint(x: 300, y: 439))
            cup.close()
            cream.setFill()
            cup.fill()

            let saucer = NSBezierPath()
            saucer.move(to: NSPoint(x: 278, y: 286))
            saucer.line(to: NSPoint(x: 674, y: 286))
            stroke(saucer, width: 37)

            for x: CGFloat in [423, 522] {
                let steam = NSBezierPath()
                steam.move(to: NSPoint(x: x, y: 644))
                steam.curve(to: NSPoint(x: x + 18, y: 773), controlPoint1: NSPoint(x: x - 62, y: 697),
                            controlPoint2: NSPoint(x: x + 70, y: 720))
                stroke(steam, width: 30)
            }
            return true
        }
        guard let data = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: data),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            fatalError("Could not render the app icon")
        }
        let suffix = scale == 1 ? "" : "@2x"
        try png.write(to: directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
