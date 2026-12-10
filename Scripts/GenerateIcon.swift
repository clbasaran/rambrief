import AppKit
import CoreGraphics
import Foundation

let deviceRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func tint(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
    CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
}

func iconPNG(size: Int) -> Data {
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
        space: deviceRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let factor = CGFloat(size) / 1024
    context.scaleBy(x: factor, y: factor)

    let tile = CGRect(x: 84, y: 84, width: 856, height: 856)
    context.setFillColor(tint(0.13, 0.16, 0.21))
    context.addPath(CGPath(roundedRect: tile, cornerWidth: 190, cornerHeight: 190, transform: nil))
    context.fillPath()

    context.setStrokeColor(tint(0.24, 0.28, 0.34))
    context.setLineWidth(12)
    context.setLineCap(.round)
    for y in [329.0, 511.0, 693.0] {
        context.move(to: CGPoint(x: 240, y: y))
        context.addLine(to: CGPoint(x: 784, y: y))
    }
    context.strokePath()

    context.setStrokeColor(tint(0.62, 0.78, 0.91))
    context.setLineWidth(54)
    context.setLineJoin(.round)
    let points = [(252, 329), (418, 329), (418, 511), (568, 511), (568, 693), (756, 693)]
    context.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    context.strokePath()

    context.setFillColor(tint(1.0, 0.72, 0.37))
    context.fillEllipse(in: CGRect(x: 713, y: 650, width: 86, height: 86))
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

func integer(_ size: Int) -> Data {
    var value = UInt32(size).bigEndian
    return withUnsafeBytes(of: &value) { Data($0) }
}

var chunks = Data()
for (name, size) in [("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024)] {
    let png = iconPNG(size: size)
    chunks.append(contentsOf: name.utf8)
    chunks.append(integer(png.count + 8))
    chunks.append(png)
}

var icon = Data("icns".utf8)
icon.append(integer(chunks.count + 8))
icon.append(chunks)
try icon.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
