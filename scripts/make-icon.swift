import AppKit
import Foundation
let folder = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
        let context = NSGraphicsContext.current!.cgContext
        context.scaleBy(x: CGFloat(pixels)/1024, y: CGFloat(pixels)/1024)
        let rect = NSRect(x: 46, y: 46, width: 932, height: 932)
        let bg = NSBezierPath(roundedRect: rect, xRadius: 218, yRadius: 218)
        NSGradient(starting: NSColor(calibratedRed: 0.15, green: 0.17, blue: 0.21, alpha: 1), ending: NSColor(calibratedRed: 0.04, green: 0.05, blue: 0.07, alpha: 1))!.draw(in: bg, angle: -90)
        let track = NSBezierPath(ovalIn: NSRect(x: 180, y: 180, width: 664, height: 664))
        track.lineWidth = 35
        NSColor(calibratedRed: 1, green: 0.48, blue: 0.24, alpha: 0.14).setStroke(); track.stroke()
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: 512, y: 512), radius: 332, startAngle: 90, endAngle: -190, clockwise: true)
        arc.lineWidth = 35; arc.lineCapStyle = .round
        NSColor(calibratedRed: 1, green: 0.48, blue: 0.24, alpha: 1).setStroke(); arc.stroke()
        let flame = NSBezierPath()
        flame.move(to: NSPoint(x: 510, y: 765))
        flame.curve(to: NSPoint(x: 691, y: 432), controlPoint1: NSPoint(x: 710, y: 647), controlPoint2: NSPoint(x: 654, y: 570))
        flame.curve(to: NSPoint(x: 507, y: 291), controlPoint1: NSPoint(x: 747, y: 323), controlPoint2: NSPoint(x: 606, y: 270))
        flame.curve(to: NSPoint(x: 350, y: 487), controlPoint1: NSPoint(x: 360, y: 284), controlPoint2: NSPoint(x: 294, y: 407))
        flame.curve(to: NSPoint(x: 415, y: 589), controlPoint1: NSPoint(x: 376, y: 524), controlPoint2: NSPoint(x: 400, y: 542))
        flame.curve(to: NSPoint(x: 463, y: 473), controlPoint1: NSPoint(x: 415, y: 537), controlPoint2: NSPoint(x: 431, y: 496))
        flame.curve(to: NSPoint(x: 510, y: 765), controlPoint1: NSPoint(x: 563, y: 570), controlPoint2: NSPoint(x: 542, y: 650))
        flame.close()
        NSGradient(starting: NSColor(calibratedRed: 1, green: 0.40, blue: 0.20, alpha: 1), ending: NSColor(calibratedRed: 1, green: 0.72, blue: 0.38, alpha: 1))!.draw(in: flame, angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }
}
