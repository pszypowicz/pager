#!/usr/bin/env swift
//
// Generate the Pager app icon: a rounded-square with a gradient and a white
// bell glyph, rendered to Resources/icon.png (1024 master) and compiled to
// Resources/Pager.icns via iconutil.
//
// Usage: swift scripts/generate-icon.swift   (run from the repo root)
//
// It draws a placeholder brand mark - swap the palette or glyph here to
// restyle. bundle.sh embeds Resources/Pager.icns when present.

import AppKit
import Foundation

let master: CGFloat = 1024

func hex(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
}

// Render the icon at an arbitrary pixel size so small sizes stay crisp rather
// than downscaling a single master.
func renderIcon(size s: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Rounded-square shape inset from the canvas, Apple's ~22.37% corner ratio.
    let inset = s * 0.09
    let side = s - 2 * inset
    let rect = CGRect(x: inset, y: inset, width: side, height: side)
    let radius = side * 0.2237
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [hex(56, 132, 255).cgColor, hex(28, 74, 196).cgColor] as CFArray,
        locations: [0, 1])!
    ctx.drawLinearGradient(
        gradient, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])
    ctx.restoreGState()

    // White bell glyph, centered.
    let glyphSide = side * 0.56
    let config = NSImage.SymbolConfiguration(pointSize: glyphSide, weight: .semibold)
    if let symbol = NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let sz = symbol.size
        let tinted = NSImage(size: sz)
        tinted.lockFocus()
        symbol.draw(at: .zero, from: NSRect(origin: .zero, size: sz), operation: .sourceOver, fraction: 1)
        NSColor.white.set()
        NSRect(origin: .zero, size: sz).fill(using: .sourceAtop)
        tinted.unlockFocus()
        let origin = NSPoint(x: (s - sz.width) / 2, y: (s - sz.height) / 2)
        tinted.draw(at: origin, from: NSRect(origin: .zero, size: sz), operation: .sourceOver, fraction: 1)
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func writePNG(_ rep: NSBitmapImageRep, to url: URL) throws {
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "generate-icon", code: 1)
    }
    try data.write(to: url)
}

let fm = FileManager.default
let repoRoot = URL(fileURLWithPath: fm.currentDirectoryPath)
let resources = repoRoot.appendingPathComponent("Resources")
try fm.createDirectory(at: resources, withIntermediateDirectories: true)

// 1024 master for reference / DMG art.
try writePNG(renderIcon(size: master), to: resources.appendingPathComponent("icon.png"))

// Build a .iconset with every size iconutil expects, then compile to .icns.
let iconset = fm.temporaryDirectory.appendingPathComponent("Pager.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

let sizes: [(name: String, px: CGFloat)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    try writePNG(renderIcon(size: px), to: iconset.appendingPathComponent("\(name).png"))
}

let icns = resources.appendingPathComponent("Pager.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try iconutil.run()
iconutil.waitUntilExit()
try? fm.removeItem(at: iconset)

if iconutil.terminationStatus == 0 {
    print("Wrote \(icns.path) and \(resources.appendingPathComponent("icon.png").path)")
} else {
    print("iconutil failed with status \(iconutil.terminationStatus)")
    exit(1)
}
