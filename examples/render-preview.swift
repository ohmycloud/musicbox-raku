// macOS: draw the actual layout spans with terminal cell positioning.
// Usage: swift examples/render-preview.swift frames.json menu output.png
import AppKit
import Foundation
import Darwin

@_silgen_name("wcwidth") func terminalWidth(_ cp: Int32) -> Int32
setlocale(LC_CTYPE, "")
let args = CommandLine.arguments
guard args.count == 4 else {
    fputs("Usage: render-preview.swift frames.json scene output.png\n", stderr)
    exit(2)
}
let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
let fixtures = try JSONSerialization.jsonObject(with: data) as! [String: Any]
guard let frame = fixtures[args[2]] as? [String: Any] else {
    fputs("Unknown scene: \(args[2])\n", stderr)
    exit(2)
}
let cols = frame["columns"] as! Int, rows = frame["height"] as! Int
let cellWidth: CGFloat = 10, lineHeight: CGFloat = 24, padding: CGFloat = 20
let width = CGFloat(cols) * cellWidth + padding * 2
let height = CGFloat(rows) * lineHeight + padding * 2
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(width * 2), pixelsHigh: Int(height * 2),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = NSSize(width: width, height: height)
func color(_ hex: UInt32) -> NSColor {
    NSColor(calibratedRed: CGFloat((hex >> 16) & 255) / 255,
        green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
// Default ANSI 256-color palette from MusicBox::TUI::Layout.role-color.
let palette: [String: UInt32] = [
    "quality": 0xff5f5f, "song": 0xffd75f, "accent": 0x5fd7af,
    "selected": 0x5fd7d7, "lyric": 0xff5f5f, "text": 0xd0d0d0,
    "muted": 0x8a8a8a, "faint": 0x767676, "qr": 0x000000
]
let font = NSFont(name: "Menlo-Regular", size: 16)
    ?? NSFont.monospacedSystemFont(ofSize: 16, weight: .regular)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
color(0x303741).setFill()
NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
for (y, row) in (frame["rows"] as! [[[String: Any]]]).enumerated() {
    for span in row {
        var cell = span["x"] as! Int
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color(palette[span["role"] as! String] ?? 0xd0d0d0)
        ]
        for character in span["text"] as! String {
            let glyph = String(character)
            (glyph as NSString).draw(at: NSPoint(
                x: padding + CGFloat(cell) * cellWidth,
                y: height - padding - CGFloat(y + 1) * lineHeight + 3), withAttributes: attrs)
            cell += glyph.unicodeScalars.map { max(0, Int(terminalWidth(Int32($0.value)))) }.reduce(0, +)
        }
    }
}
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[3]))
