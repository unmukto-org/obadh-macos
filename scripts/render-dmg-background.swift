// Renders the disk image window's background, Resources/DiskImage/background.tiff,
// with 1x and 2x in one file so it is sharp on every display.
//
//   swift scripts/render-dmg-background.swift
//
// The layout matches packaging/dmg-settings.py: a 560 x 440 window, which Finder
// measures with its title bar, so about 412 pt of it shows the background. The
// app's 128 pt icon is centred at (280, 150), measured from the top left. Drawn a
// little taller than it shows, so a taller title bar crops margin, not text.
import AppKit

let width: CGFloat = 560
let height: CGFloat = 412

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

let deep: UInt32 = 0x16506F

func draw(in context: CGContext) {
    // AppKit's origin is bottom left; everything below is placed from the top.
    let base = NSGradient(starting: rgb(0xFFFFFF), ending: rgb(0xF3F5F6))!
    base.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)

    func glow(_ hex: UInt32, _ alpha: CGFloat, centre: CGPoint, radius: CGFloat) {
        let gradient = NSGradient(starting: rgb(hex, alpha), ending: rgb(hex, 0))!
        let point = CGPoint(x: centre.x, y: height - centre.y)
        gradient.draw(fromCenter: point, radius: 0, toCenter: point, radius: radius, options: [])
    }
    glow(0x3CBFBC, 0.22, centre: CGPoint(x: 320, y: 70), radius: 340)
    glow(0x2E9FBF, 0.14, centre: CGPoint(x: 110, y: 350), radius: 300)

    func line(_ text: String, font: NSFont, color: NSColor, top: CGFloat) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let string = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
        ])
        let lineHeight = string.size().height
        string.draw(in: NSRect(x: 0, y: height - top - lineHeight, width: width, height: lineHeight))
    }

    let rounded = NSFont.systemFont(ofSize: 20, weight: .semibold).fontDescriptor.withDesign(.rounded)!
    line("Double-click to install", font: NSFont(descriptor: rounded, size: 20)!, color: rgb(deep), top: 262)
    line("Obadh sets itself up. No need to drag it to Applications.",
         font: .systemFont(ofSize: 13), color: rgb(deep, 0.72), top: 292)
}

func png(scale: CGFloat) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: width, height: height)   // points, so 2x is 144 dpi
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(in: NSGraphicsContext.current!.cgContext)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Resources/DiskImage")
let scratch = FileManager.default.temporaryDirectory
let one = scratch.appendingPathComponent("obadh-dmg-background.png")
let two = scratch.appendingPathComponent("obadh-dmg-background@2x.png")
try png(scale: 1).write(to: one)
try png(scale: 2).write(to: two)

let tiffutil = Process()
tiffutil.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
tiffutil.arguments = ["-cathidpicheck", one.path, two.path, "-out", out.appendingPathComponent("background.tiff").path]
try tiffutil.run()
tiffutil.waitUntilExit()
