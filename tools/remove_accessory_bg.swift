#!/usr/bin/env swift
import AppKit

let dir = URL(fileURLWithPath: "Sources/DeskBuddy/Resources/accessories")
let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "png" }

for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
    guard let img = NSImage(contentsOf: file),
          let rep = img.representations.first as? NSBitmapImageRep
    else { print("skip \(file.lastPathComponent)"); continue }

    let W = rep.pixelsWide, H = rep.pixelsHigh
    guard let raw = rep.bitmapData else { continue }

    func idx(_ x: Int, _ y: Int) -> Int { (y * W + x) * 4 }

    func isWhiteBg(_ x: Int, _ y: Int) -> Bool {
        let i = idx(x, y)
        let r = Int(raw[i]), g = Int(raw[i+1]), b = Int(raw[i+2]), a = Int(raw[i+3])
        guard a > 10 else { return true }  // already transparent
        return r > 200 && g > 200 && b > 200
    }

    func floodFill(startX: Int, startY: Int) {
        guard isWhiteBg(startX, startY) else { return }
        var queue = [(startX, startY)]
        var visited = Set<Int>()
        visited.insert(startY * W + startX)
        while !queue.isEmpty {
            let (x, y) = queue.removeFirst()
            let i = idx(x, y)
            raw[i] = 0; raw[i+1] = 0; raw[i+2] = 0; raw[i+3] = 0
            for (dx, dy) in [(-1,0),(1,0),(0,-1),(0,1)] {
                let nx = x+dx, ny = y+dy
                guard nx >= 0, nx < W, ny >= 0, ny < H else { continue }
                let key = ny * W + nx
                guard !visited.contains(key) else { continue }
                if isWhiteBg(nx, ny) { visited.insert(key); queue.append((nx, ny)) }
            }
        }
    }

    // Flood fill từ 4 góc
    floodFill(startX: 0, startY: 0)
    floodFill(startX: W-1, startY: 0)
    floodFill(startX: 0, startY: H-1)
    floodFill(startX: W-1, startY: H-1)

    // Save
    let out = NSBitmapImageRep(bitmapDataPlanes: nil,
        pixelsWide: W, pixelsHigh: H,
        bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
    rep.draw(in: NSRect(x: 0, y: 0, width: W, height: H))
    NSGraphicsContext.restoreGraphicsState()
    // Copy processed pixels back
    if let outRaw = out.bitmapData {
        outRaw.update(from: raw, count: W * H * 4)
    }
    // Write direct from rep
    if let data = rep.representation(using: .png, properties: [:]) {
        try data.write(to: file)
        print("✓ \(file.lastPathComponent)")
    }
}
