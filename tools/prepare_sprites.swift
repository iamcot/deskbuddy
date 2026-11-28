#!/usr/bin/env swift
// tools/prepare_sprites.swift
// 1. Cắt crab_sheet.png thành 28 frame, xóa nền đen
// 2. Dò badgeAnchor từng frame (đỉnh ăng-ten) → lưu crab_sheet.json
// Output: Sources/DeskBuddy/Resources/mascot/crab_<state>_<frame>.png
//         Resources/crab_sheet.json

import Foundation
import CoreGraphics
import ImageIO

let states = ["idle","working","attention","done","error","sleeping","talking"]
let rows = 7, cols = 4

let sheetPath = "Resources/crab_sheet.png"
let outDir = "Sources/DeskBuddy/Resources/mascot"
let jsonPath = "Resources/crab_sheet.json"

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

func isBackground(_ x: Int, _ y: Int) -> Bool {
    let i = idx(x, y)
    let r = Int(pixels[i]), g = Int(pixels[i+1]), b = Int(pixels[i+2]), a = Int(pixels[i+3])
    return a > 0 && (r + g + b) < 90
}

func alpha(_ x: Int, _ y: Int) -> Int { Int(pixels[idx(x, y) + 3]) }

func floodFill(x0: Int, y0: Int, x1: Int, y1: Int) {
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

// Step 1: flood fill background
for row in 0..<rows {
    let y0 = row * cellH, y1 = y0 + cellH
    for col in 0..<cols {
        let x0 = col * cellW, x1 = x0 + cellW
        floodFill(x0: x0, y0: y0, x1: x1, y1: y1)
        floodFill(x0: x1-1, y0: y0, x1: x1, y1: y1)
        floodFill(x0: x0, y0: y1-1, x1: x1, y1: y1)
        floodFill(x0: x1-1, y0: y1-1, x1: x1, y1: y1)
    }
}

// Step 2: dò badge anchor từng frame
// Anchor = tâm cụm pixel không trong suốt CAO NHẤT trong cell
// Với crab: đỉnh ăng-ten là pixel cao nhất, hơi lệch về trung tâm.
// Tìm top-most pixel, flood-fill cụm nhỏ (~12% cellW) quanh nó → tâm cụm.

func detectAnchor(col: Int, row: Int, refX: Int? = nil) -> (Double, Double)? {
    let x0 = col * cellW, y0 = row * cellH
    let x1 = x0 + cellW, y1 = y0 + cellH
    let searchWidth = cellW / 8  // ±12.5% quanh refX

    // Tìm pixel không trong suốt cao nhất (y nhỏ nhất)
    var topY = y1, topX = (x0 + x1) / 2
    for y in y0..<y1 {
        for x in x0..<x1 {
            // Nếu có refX thì chỉ tìm trong cột hẹp quanh nó
            if let ref = refX {
                let absRef = x0 + ref
                guard abs(x - absRef) <= searchWidth else { continue }
            }
            if alpha(x, y) > 30 {
                if y < topY { topY = y; topX = x }
            }
        }
        if topY < y1 { break }
    }
    guard topY < y1 else { return nil }

    // Flood-fill cụm nhỏ quanh topY, topX (giới hạn 12% cellW)
    let maxR = max(cellW / 8, 4)
    var sumX = 0, sumY = 0, count = 0
    for dy in -maxR...maxR {
        for dx in -maxR...maxR {
            let nx = topX + dx, ny = topY + dy
            guard nx >= x0, nx < x1, ny >= y0, ny < y1 else { continue }
            if alpha(nx, ny) > 30 {
                sumX += nx; sumY += ny; count += 1
            }
        }
    }
    guard count > 0 else { return nil }
    let cx = Double(sumX) / Double(count)
    let cy = Double(sumY) / Double(count)
    // Chuẩn hoá về [0,1] trong cell
    return ((cx - Double(x0)) / Double(cellW), (cy - Double(y0)) / Double(cellH))
}

// Dò anchor: idle frame 0 trước để lấy refX
var anchors: [String: [[Double]]] = [:]
var globalRefX: Int? = nil

for row in 0..<rows {
    let state = states[row]
    var stateAnchors: [[Double]] = []
    var stateRefX: Int? = nil

    for col in 0..<cols {
        let refX = stateRefX ?? globalRefX
        if let (ax, ay) = detectAnchor(col: col, row: row, refX: refX.map { Int(Double($0) * Double(cellW)) }) {
            stateAnchors.append([ax, ay])
            if stateRefX == nil {
                stateRefX = Int(ax * Double(cellW))
                if row == 0 && col == 0 { globalRefX = stateRefX }
            }
            print("  \(state)[\(col)]: anchor (\(String(format:"%.3f",ax)), \(String(format:"%.3f",ay)))")
        } else {
            // Fallback: dùng anchor frame trước hoặc default
            let fallback = stateAnchors.last ?? [0.5, 0.08]
            stateAnchors.append(fallback)
            print("  \(state)[\(col)]: FALLBACK \(fallback)")
        }
    }
    anchors[state] = stateAnchors
}

// Step 3: xuất frame PNG
let outURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/" + outDir)
try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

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
    }
}

// Step 4: ghi JSON
let json: [String: Any] = [
    "cell": cellW,
    "rows": rows,
    "cols": cols,
    "anchor": ["x": 0.5, "y": 0.5],
    "badgeAnchors": anchors
]
let jsonData = try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
let jsonURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/" + jsonPath)
try! jsonData.write(to: jsonURL)
print("\nJSON written to \(jsonPath)")
print("Done — \(rows*cols) frames.")
