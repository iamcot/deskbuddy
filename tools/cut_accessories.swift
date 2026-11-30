#!/usr/bin/env swift
import AppKit

let src = URL(fileURLWithPath: "docs/Pixel Art Accessory Collection.png")
let dst = URL(fileURLWithPath: "Sources/DeskBuddy/Resources/accessories")

guard let img = NSImage(contentsOf: src) else { fatalError("cannot load image") }
let rep = img.representations.first as! NSBitmapImageRep
let W = rep.pixelsWide   // 1774
let H = rep.pixelsHigh   // 887
let cols = 5, rows = 2
let cw = W / cols        // 354
let ch = H / rows        // 443

let names = [
    ["coffee", "sleep_cap", "tie", "scroll", "papers"],
    ["scarf",  "beanie",    "headphones", "cape", "crown"],
]

try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)

for row in 0..<rows {
    for col in 0..<cols {
        let name = names[row][col]
        // NSBitmapImageRep origin = bottom-left
        let x = col * cw
        let y = (rows - 1 - row) * ch   // flip Y
        let rect = NSRect(x: x, y: y, width: cw, height: ch)

        let out = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: cw, pixelsHigh: ch,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        rep.draw(in: NSRect(x: 0, y: 0, width: cw, height: ch),
                 from: rect, operation: .copy, fraction: 1,
                 respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()

        let data = out.representation(using: .png, properties: [:])!
        let outURL = dst.appendingPathComponent("\(name).png")
        try data.write(to: outURL)
        print("✓ \(name) (\(cw)×\(ch) from \(x),\(y))")
    }
}
