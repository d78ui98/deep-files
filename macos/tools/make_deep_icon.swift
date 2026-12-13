// Builds Deep Files' app icon (an .icns): a white "D" on a two-tone blue tile, in the spirit of a
// Finder-like Mac icon but with no Apple artwork. A terminal cursor sits in the D's bowl: the shell
// under the folders. Drawn on Apple's icon grid (an 824 px body in a 1024 px canvas), because
// macOS 26 boxes icons that are not a rounded square into a grey tile of its own.
//
// Usage: swift macos/tools/make_deep_icon.swift <out.icns> [preview.png]
import AppKit
import CoreText

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: make_deep_icon.swift <out.icns> [preview.png]\n".data(using: .utf8)!)
    exit(1)
}

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func gradient(_ c: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: c as CFArray, locations: nil)!
}

/// The "D": SF Pro Rounded, black weight, as a path so it can be centred on its real outline.
func letterD(height: CGFloat) -> CGPath {
    var desc = NSFont.systemFont(ofSize: 100, weight: .black).fontDescriptor
    desc = desc.withDesign(.rounded) ?? desc
    let font = CTFontCreateWithFontDescriptor(desc as CTFontDescriptor, 100, nil)
    var ch: UniChar = 0x44, glyph: CGGlyph = 0
    CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1)
    let raw = CTFontCreatePathForGlyph(font, glyph, nil)!
    let b = raw.boundingBoxOfPath
    var t = CGAffineTransform(scaleX: height / b.height, y: height / b.height)
        .translatedBy(x: -b.minX, y: -b.minY)
    return raw.copy(using: &t)!
}

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    let c = g.cgContext
    let s = CGFloat(px) / 1024
    c.scaleBy(x: s, y: s)   // from here on, 1024-point coordinates; y goes up

    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tile = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // a soft shadow under the tile, as the Dock's own icons have
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0x000000, 0.28))
    c.addPath(tile)
    c.setFillColor(rgb(0x1a73e8))
    c.fillPath()
    c.restoreGState()

    // the two tones: a light sky blue on the left, a deep blue on the right, split down the middle
    c.saveGState()
    c.addPath(tile)
    c.clip()
    c.drawLinearGradient(gradient([rgb(0x8fdcff), rgb(0x3aa8f8)]),
                         start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
    c.clip(to: CGRect(x: 512, y: 0, width: 512, height: 1024))
    c.drawLinearGradient(gradient([rgb(0x2f86f6), rgb(0x0b4fc4)]),
                         start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
    c.restoreGState()

    // the D, white, with a gentle shadow so it lifts off both tones
    let d = letterD(height: 500)
    let db = d.boundingBoxOfPath
    var move = CGAffineTransform(translationX: 512 - db.width / 2 - db.minX + 6, y: 512 - db.height / 2 - db.minY)
    let placed = d.copy(using: &move)!
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -12), blur: 22, color: rgb(0x062a6b, 0.35))
    c.addPath(placed)
    c.setFillColor(rgb(0xffffff))
    c.fillPath()
    c.restoreGState()

    // the terminal cursor in the D's bowl: a short white bar, clear of the stroke on every side
    let pb = placed.boundingBoxOfPath
    let cursor = CGRect(x: pb.minX + pb.width * 0.43, y: pb.minY + pb.height * 0.30, width: pb.width * 0.17, height: 30)
    c.addPath(CGPath(roundedRect: cursor, cornerWidth: 10, cornerHeight: 10, transform: nil))
    c.setFillColor(rgb(0xffffff))
    c.fillPath()

    // a hairline of light along the edge
    c.addPath(tile)
    c.setStrokeColor(rgb(0xffffff, 0.22))
    c.setLineWidth(3)
    c.strokePath()
    g.flushGraphics()
    return rep
}

if args.count >= 3 {
    try render(1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
}
let set = FileManager.default.temporaryDirectory.appendingPathComponent("deepfiles-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(base).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", args[1]]
try p.run()
p.waitUntilExit()
try? FileManager.default.removeItem(at: set)
exit(p.terminationStatus)
