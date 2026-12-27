// Writes the system's own arrow, pointing-hand and I-beam cursors as PNGs at 2x (drawn from the cursor image's largest representation) into
// script/docs_media/cursors/, and prints each cursor's point size, pixel size and hot spot (in points, from the top left).
// Run from the repository root: swift script/docs_media/export_cursors.swift
import AppKit

_ = NSApplication.shared
let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("script/docs_media/cursors")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let cursors: [(String, NSCursor)] = [("arrow", NSCursor.arrow), ("pointingHand", NSCursor.pointingHand), ("iBeam", NSCursor.iBeam)]
for (name, c) in cursors {
    let img = c.image
    let reps = img.representations.map { "\($0.pixelsWide)x\($0.pixelsHigh)" }.joined(separator: ",")
    print(name, img.size, reps, c.hotSpot)
    let w = Int(ceil(img.size.width * 2)), h = Int(ceil(img.size.height * 2))
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { print("no rep for \(name)"); continue }
    rep.size = NSSize(width: Double(w) / 2, height: Double(h) / 2)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    img.draw(in: NSRect(x: 0, y: 0, width: Double(w) / 2, height: Double(h) / 2), from: .zero, operation: .copy, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("\(name).png"))
    print("\(name) size=\(img.size.width)x\(img.size.height) pt, png=\(w)x\(h) px, hotSpot=\(c.hotSpot.x),\(c.hotSpot.y), representations=[\(reps)]")
}
