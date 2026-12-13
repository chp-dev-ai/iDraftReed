// Usage: swift Scripts/generate-app-icon.swift Resources/AppIcon.icns
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

private func color(_ red: Int, _ green: Int, _ blue: Int, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        colorSpace: colorSpace,
        components: [CGFloat(red) / 255, CGFloat(green) / 255, CGFloat(blue) / 255, alpha]
    )!
}

private func saveIcon(size: Int, to url: URL) throws {
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: size * 4, space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)

    let base = CGPath(
        roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
        cornerWidth: 186, cornerHeight: 186, transform: nil
    )
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 24, color: color(31, 50, 56, alpha: 0.23))
    context.setFillColor(color(235, 242, 239))
    context.addPath(base)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(base)
    context.clip()
    let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [color(255, 254, 247), color(220, 235, 231)] as CFArray,
        locations: [0, 1]
    )!
    context.drawLinearGradient(
        gradient, start: CGPoint(x: 235, y: 925), end: CGPoint(x: 795, y: 102), options: []
    )
    context.restoreGState()
    context.setStrokeColor(color(145, 177, 169, alpha: 0.42))
    context.setLineWidth(6)
    context.addPath(base)
    context.strokePath()

    let sheet = CGMutablePath()
    sheet.move(to: CGPoint(x: 343, y: 226))
    sheet.addLine(to: CGPoint(x: 681, y: 226))
    sheet.addQuadCurve(to: CGPoint(x: 715, y: 260), control: CGPoint(x: 715, y: 226))
    sheet.addLine(to: CGPoint(x: 715, y: 629))
    sheet.addLine(to: CGPoint(x: 585, y: 759))
    sheet.addLine(to: CGPoint(x: 343, y: 759))
    sheet.addQuadCurve(to: CGPoint(x: 309, y: 725), control: CGPoint(x: 309, y: 759))
    sheet.addLine(to: CGPoint(x: 309, y: 260))
    sheet.addQuadCurve(to: CGPoint(x: 343, y: 226), control: CGPoint(x: 309, y: 226))
    sheet.closeSubpath()
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -18), blur: 23, color: color(28, 71, 66, alpha: 0.25))
    context.setFillColor(color(255, 255, 251))
    context.addPath(sheet)
    context.fillPath()
    context.restoreGState()
    context.setStrokeColor(color(65, 117, 108, alpha: 0.55))
    context.setLineWidth(8)
    context.addPath(sheet)
    context.strokePath()

    let fold = CGMutablePath()
    fold.move(to: CGPoint(x: 585, y: 759))
    fold.addLine(to: CGPoint(x: 585, y: 660))
    fold.addQuadCurve(to: CGPoint(x: 616, y: 629), control: CGPoint(x: 585, y: 629))
    fold.addLine(to: CGPoint(x: 715, y: 629))
    fold.closeSubpath()
    context.setFillColor(color(180, 213, 203))
    context.addPath(fold)
    context.fillPath()
    context.setStrokeColor(color(65, 117, 108, alpha: 0.48))
    context.setLineJoin(.round)
    context.addPath(fold)
    context.strokePath()

    context.setLineCap(.round)
    context.setLineWidth(38)
    context.setStrokeColor(color(24, 98, 85))
    for (start, end) in [
        (CGPoint(x: 447, y: 430), CGPoint(x: 483, y: 624)),
        (CGPoint(x: 535, y: 430), CGPoint(x: 571, y: 624)),
        (CGPoint(x: 404, y: 488), CGPoint(x: 593, y: 488)),
        (CGPoint(x: 421, y: 566), CGPoint(x: 610, y: 566))
    ] {
        context.move(to: start)
        context.addLine(to: end)
    }
    context.strokePath()

    context.setLineWidth(15)
    context.setStrokeColor(color(106, 155, 144))
    for (y, end) in [(358, 620), (308, 551)] {
        context.move(to: CGPoint(x: 404, y: y))
        context.addLine(to: CGPoint(x: end, y: y))
    }
    context.strokePath()

    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

guard CommandLine.arguments.count == 2 else {
    fatalError("Usage: swift Scripts/generate-app-icon.swift OUTPUT.icns")
}
let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
    .appendingPathExtension("iconset")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: directory) }

for size in [16, 32, 128, 256, 512] {
    try saveIcon(size: size, to: directory.appendingPathComponent("icon_\(size)x\(size).png"))
    try saveIcon(size: size * 2, to: directory.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["--convert", "icns", "--output", CommandLine.arguments[1], directory.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(iconutil.terminationStatus) }
