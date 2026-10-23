import AppKit
import Foundation

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let variants = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
for (size, scale) in variants {
    let pixels = size * scale
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ratio = CGFloat(pixels) / 512
    NSGraphicsContext.current?.cgContext.scaleBy(x: ratio, y: ratio)
    NSColor(red: 0.16, green: 0.19, blue: 0.14, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 25, y: 25, width: 462, height: 462), xRadius: 106, yRadius: 106).fill()
    NSColor(red: 0.79, green: 0.87, blue: 0.63, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 113, y: 126, width: 286, height: 264), xRadius: 103, yRadius: 103).fill()
    for x in [166, 303] { NSBezierPath(roundedRect: NSRect(x: x, y: 108, width: 38, height: 67), xRadius: 19, yRadius: 19).fill() }
    NSColor(red: 0.20, green: 0.27, blue: 0.16, alpha: 1).setFill()
    for x in [197, 285] { NSBezierPath(roundedRect: NSRect(x: x, y: 252, width: 23, height: 38), xRadius: 11, yRadius: 11).fill() }
    NSBezierPath(roundedRect: NSRect(x: 242, y: 201, width: 30, height: 8), xRadius: 4, yRadius: 4).fill()
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try rep.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
}
