#!/usr/bin/env swift
// Generates AppIcon.appiconset from code (docs/phases/08-polish-and-release.md, task 8.3):
// two stylized displays on a graphite tile. Run from the repository root:
//     swift scripts/generate-icon.swift
import AppKit

let outDir = "App/Resources/Assets.xcassets/AppIcon.appiconset"

func srgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// Draws the whole icon at `size`×`size` points into the current graphics context.
func drawIcon(size: Double) {
    // Tile: the macOS Big Sur superellipse approximation — a rounded rect at 22.37%.
    let radius = size * 0.2237
    let tile = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: size, height: size),
                            xRadius: radius, yRadius: radius)
    tile.addClip()
    NSGradient(starting: srgb(58, 69, 80), ending: srgb(16, 20, 24))?
        .draw(in: tile, angle: -90)

    /// Midpoint of two colors — for the stand (gradients cannot stroke or fill a path).
    func blend(_ a: NSColor, _ b: NSColor) -> NSColor {
        let a = a.usingColorSpace(.sRGB)!, b = b.usingColorSpace(.sRGB)!
        return NSColor(srgbRed: (a.redComponent + b.redComponent) / 2,
                       green: (a.greenComponent + b.greenComponent) / 2,
                       blue: (a.blueComponent + b.blueComponent) / 2,
                       alpha: (a.alphaComponent + b.alphaComponent) / 2)
    }

    /// One display: rounded frame, inner screen, neck and base.
    func monitor(in rect: NSRect, frameTop: NSColor, frameBottom: NSColor, dim: Bool) {
        let line = max(rect.width * 0.05, 2)
        let body = NSBezierPath(roundedRect: rect.insetBy(dx: line, dy: line),
                                xRadius: rect.width * 0.10, yRadius: rect.width * 0.10)
        NSGradient(starting: srgb(8, 12, 16, dim ? 0.35 : 0.85),
                   ending: srgb(4, 6, 8, dim ? 0.35 : 0.85))?
            .draw(in: body, angle: -90)
        frameTop.setStroke()
        body.lineWidth = line
        body.stroke()

        let screen = NSBezierPath(roundedRect: rect.insetBy(dx: line * 3.2, dy: line * 3.2),
                                  xRadius: rect.width * 0.05, yRadius: rect.width * 0.05)
        NSGradient(starting: srgb(126, 212, 255, dim ? 0.25 : 0.9),
                   ending: srgb(62, 142, 247, dim ? 0.15 : 0.55))?
            .draw(in: screen, angle: -90)

        blend(frameTop, frameBottom).setFill()
        let neckWidth = rect.width * 0.10
        let neckHeight = rect.height * 0.10
        let neck = NSRect(x: rect.midX - neckWidth / 2, y: rect.minY - line - neckHeight,
                          width: neckWidth, height: neckHeight)
        NSBezierPath(rect: neck).fill()
        let baseWidth = rect.width * 0.46
        let baseHeight = line * 1.6
        let base = NSBezierPath(roundedRect: NSRect(x: rect.midX - baseWidth / 2,
                                                    y: neck.minY - baseHeight,
                                                    width: baseWidth, height: baseHeight),
                                xRadius: baseHeight / 2, yRadius: baseHeight / 2)
        base.fill()
    }

    // Back display up-right, dimmer; front display down-left.
    let back = NSRect(x: size * 0.47, y: size * 0.47, width: size * 0.38, height: size * 0.30)
    monitor(in: back, frameTop: srgb(126, 212, 255, 0.55), frameBottom: srgb(62, 142, 247, 0.45),
            dim: true)
    let front = NSRect(x: size * 0.14, y: size * 0.17, width: size * 0.56, height: size * 0.44)
    monitor(in: front, frameTop: srgb(190, 232, 255), frameBottom: srgb(90, 160, 250), dim: false)
}

func writePNG(size: Int, to url: URL) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .calibratedRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    drawIcon(size: Double(size))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

let entries: [(name: String, size: Int, scale: String, point: String)] = [
    ("icon_16x16", 16, "1x", "16x16"),
    ("icon_16x16@2x", 32, "2x", "16x16"),
    ("icon_32x32", 32, "1x", "32x32"),
    ("icon_32x32@2x", 64, "2x", "32x32"),
    ("icon_128x128", 128, "1x", "128x128"),
    ("icon_128x128@2x", 256, "2x", "128x128"),
    ("icon_256x256", 256, "1x", "256x256"),
    ("icon_256x256@2x", 512, "2x", "256x256"),
    ("icon_512x512", 512, "1x", "512x512"),
    ("icon_512x512@2x", 1024, "2x", "512x512"),
]

try! FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
for entry in entries {
    writePNG(size: entry.size, to: URL(fileURLWithPath: "\(outDir)/\(entry.name).png"))
    print(entry.name, entry.size)
}

let images = entries.map { """
    {
      "filename" : "\($0.name).png",
      "idiom" : "macOS",
      "scale" : "\($0.scale)",
      "size" : "\($0.point)"
    }
""" }.joined(separator: ",\n")
let json = """
{
  "images" : [
\(images)
  ],
  "info" : {
    "author" : "Xcode",
    "version" : 1
  }
}

"""
try! json.write(toFile: "\(outDir)/Contents.json", atomically: true, encoding: .utf8)
print("done: \(outDir)")
