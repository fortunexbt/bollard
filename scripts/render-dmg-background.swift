import AppKit

// Background for the Bollard disk image window, in the colours of the app icon.
// Usage: swift scripts/render-dmg-background.swift <out.tiff>
// Writes a 1x and a 2x bitmap and joins them into one multi-resolution TIFF with tiffutil.
// The layout constants must match scripts/dmg.sh.
let width: CGFloat = 660
let height: CGFloat = 400
let appX: CGFloat = 180
let applicationsX: CGFloat = 480
let iconY: CGFloat = 195  // icon centre, measured from the top of the window

let navy = NSColor(srgbRed: 0.043, green: 0.164, blue: 0.266, alpha: 1)
let sky = NSColor(srgbRed: 0.85, green: 0.94, blue: 0.99, alpha: 1)
let paper = NSColor(srgbRed: 0.998, green: 0.974, blue: 0.919, alpha: 1)
let red = NSColor(srgbRed: 0.89, green: 0.216, blue: 0.083, alpha: 1)
let artwork = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("site/assets/riviera.webp")
guard let harbor = NSImage(contentsOf: artwork) else { fatalError("Missing installer artwork") }

func draw(scale: CGFloat) -> NSBitmapImageRep {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  rep.size = NSSize(width: width, height: height)  // 144 dpi at 2x, which tiffutil needs
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let bounds = NSRect(x: 0, y: 0, width: width, height: height)
  NSGraphicsContext.current?.imageInterpolation = .high
  let artHeight = width * harbor.size.height / harbor.size.width
  harbor.draw(in: NSRect(x: 0, y: 0, width: width, height: artHeight))
  // Keep Finder's black icon labels legible in both appearances.
  NSGradient(colorsAndLocations:
    (paper.withAlphaComponent(0), 0), (paper.withAlphaComponent(0), 0.22),
    (paper.withAlphaComponent(0.9), 0.33), (sky.withAlphaComponent(0.72), 0.72),
    (sky.withAlphaComponent(0.38), 1)
  )!.draw(in: bounds, angle: 90)

  func text(_ string: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat, y: CGFloat, kern: CGFloat = 0) {
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: size, weight: weight),
      .foregroundColor: navy.withAlphaComponent(alpha),
      .kern: kern,
    ]
    let s = NSAttributedString(string: string, attributes: attributes)
    let w = s.size().width
    s.draw(at: NSPoint(x: (width - w) / 2, y: height - y))
  }
  text("Bollard", size: 32, weight: .bold, alpha: 1, y: 65, kern: -0.8)
  text("Drag Bollard to Applications to install.", size: 14, weight: .medium, alpha: 0.85, y: 90)

  let y = height - iconY
  let x0 = appX + 102
  let x1 = applicationsX - 102
  let arrow = NSBezierPath()
  arrow.lineWidth = 3
  arrow.lineCapStyle = .round
  arrow.lineJoinStyle = .round
  arrow.move(to: NSPoint(x: x0, y: y))
  arrow.line(to: NSPoint(x: x1, y: y))
  arrow.move(to: NSPoint(x: x1 - 12, y: y + 11))
  arrow.line(to: NSPoint(x: x1, y: y))
  arrow.line(to: NSPoint(x: x1 - 12, y: y - 11))
  red.setStroke()
  arrow.stroke()
  NSGraphicsContext.restoreGraphicsState()
  return rep
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("bollard-dmg-\(getpid())")
try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: scratch) }
var parts: [String] = []
for (name, scale) in [("bg.tiff", CGFloat(1)), ("bg@2x.tiff", CGFloat(2))] {
  let rep = draw(scale: scale)
  let url = scratch.appendingPathComponent(name)
  try rep.representation(using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.none])!.write(to: url)
  parts.append(url.path)
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
tool.arguments = ["-cathidpicheck"] + parts + ["-out", out.path]
try tool.run()
tool.waitUntilExit()
exit(tool.terminationStatus)
