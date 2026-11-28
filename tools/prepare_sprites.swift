#!/usr/bin/env swift
// tools/prepare_sprites.swift
// Cắt crab_sheet.png thành 28 frame riêng lẻ, xóa nền đen (flood fill từ góc).
// Output: Sources/DeskBuddy/Resources/mascot/crab_<state>_<frame>.png

import Foundation
import CoreGraphics
import ImageIO

let states = ["idle","working","attention","done","error","sleeping","talking"]
let rows = 7, cols = 4

let sheetPath = "Resources/crab_sheet.png"
let outDir = "Sources/DeskBuddy/Resources/mascot"

let sheetURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/" + sheetPath)
guard let src = CGImageSourceCreateWithURL(sheetURL as CFURL, nil),
      let sheet = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    print("ERROR: cannot load \(sheetPath)"); exit(1)
}

let W = sheet.width, H = sheet.height
let cellW = W / cols, cellH = H / rows
print("Sheet: \(W)x\(H), cell: \(cellW)x\(cellH)")

// Load pixels into RGBA buffer
var pixels = [UInt8](repeating: 0, count: W * H * 4)
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: &pixels, width: W, height: H,
                           bitsPerComponent: 8, bytesPerRow: W * 4,
                           space: colorSpace,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    print("ERROR: cannot create context"); exit(1)
}
ctx.draw(sheet, in: CGRect(x: 0, y: 0, width: W, height: H))

func idx(_ x: Int, _ y: Int) -> Int { (y * W + x) * 4 }

// Flood fill xóa nền đen từ 4 góc mỗi cell
// Ngưỡng: pixel "gần đen" = R+G+B < 60 và alpha > 0
func isBackground(_ x: Int, _ y: Int) -> Bool {
    let i = idx(x, y)
    let r = Int(pixels[i]), g = Int(pixels[i+1]), b = Int(pixels[i+2]), a = Int(pixels[i+3])
    return a > 0 && (r + g + b) < 90
}

func floodFill(x0: Int, y0: Int, x1: Int, y1: Int) {
    // BFS flood fill trong vùng [x0,x1) x [y0,y1)
    guard isBackground(x0, y0) else { return }
    var queue = [(x0, y0)]
    var visited = Set<Int>()
    visited.insert(y0 * W + x0)
    while !queue.isEmpty {
        let (x, y) = queue.removeFirst()
        let i = idx(x, y)
        pixels[i] = 0; pixels[i+1] = 0; pixels[i+2] = 0; pixels[i+3] = 0
        for (dx, dy) in [(-1,0),(1,0),(0,-1),(0,1)] {
            let nx = x+dx, ny = y+dy
            guard nx >= x0, nx < x1, ny >= y0, ny < y1 else { continue }
            let key = ny * W + nx
            guard !visited.contains(key) else { continue }
            if isBackground(nx, ny) { visited.insert(key); queue.append((nx, ny)) }
        }
    }
}

for row in 0..<rows {
    let y0 = row * cellH, y1 = y0 + cellH
    for col in 0..<cols {
        let x0 = col * cellW, x1 = x0 + cellW
        // Flood fill từ 4 góc
        floodFill(x0: x0, y0: y0, x1: x1, y1: y1)
        floodFill(x0: x1-1, y0: y0, x1: x1, y1: y1)
        floodFill(x0: x0, y0: y1-1, x1: x1, y1: y1)
        floodFill(x0: x1-1, y0: y1-1, x1: x1, y1: y1)
    }
}

// Xuất từng cell
let outURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/" + outDir)
try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

// Rebuild CGImage từ buffer đã xử lý
guard let cleanCtx = CGContext(data: &pixels, width: W, height: H,
                                bitsPerComponent: 8, bytesPerRow: W * 4,
                                space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let cleanSheet = cleanCtx.makeImage() else {
    print("ERROR: cannot rebuild image"); exit(1)
}

for row in 0..<rows {
    let state = states[row]
    for col in 0..<cols {
        let cropRect = CGRect(x: col*cellW, y: row*cellH, width: cellW, height: cellH)
        guard let cell = cleanSheet.cropping(to: cropRect) else { continue }
        let fname = "crab_\(state)_\(col).png"
        let dest = outURL.appendingPathComponent(fname)
        guard let dst = CGImageDestinationCreateWithURL(dest as CFURL, "public.png" as CFString, 1, nil) else { continue }
        CGImageDestinationAddImage(dst, cell, nil)
        CGImageDestinationFinalize(dst)
        print("  \(fname)")
    }
}
print("Done — \(rows*cols) frames.")
