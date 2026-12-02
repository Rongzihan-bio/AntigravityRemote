#!/usr/bin/env swift
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation

// Original geometric placeholder; no Google branding or downloaded assets.
let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let folder = root.appendingPathComponent("AntigravityRemote/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func makePNG(pixels: Int) throws -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                            bytesPerRow: pixels * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let colors = [CGColor(red: 0.035, green: 0.05, blue: 0.09, alpha: 1),
                  CGColor(red: 0.10, green: 0.14, blue: 0.23, alpha: 1)] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1024, y: 1024), options: [])
    context.setStrokeColor(CGColor(red: 0.35, green: 0.76, blue: 0.97, alpha: 0.35))
    context.setLineWidth(7)
    context.addEllipse(in: CGRect(x: 184, y: 184, width: 656, height: 656))
    context.strokePath()
    context.setStrokeColor(CGColor(red: 0.77, green: 0.94, blue: 1, alpha: 1))
    context.setLineWidth(52)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: 322, y: 337))
    context.addLine(to: CGPoint(x: 512, y: 711))
    context.addLine(to: CGPoint(x: 702, y: 337))
    context.strokePath()
    context.setStrokeColor(CGColor(red: 0.40, green: 0.82, blue: 1, alpha: 1))
    context.setLineWidth(36)
    context.move(to: CGPoint(x: 431, y: 431))
    context.addLine(to: CGPoint(x: 593, y: 431))
    context.strokePath()
    context.setFillColor(CGColor(red: 0.63, green: 0.87, blue: 1, alpha: 1))
    context.fillEllipse(in: CGRect(x: 765, y: 688, width: 36, height: 36))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
}

var images: [[String: String]] = []
for (idiom, points, scales) in [
    ("iphone", "20", [2, 3]), ("iphone", "29", [2, 3]),
    ("iphone", "40", [2, 3]), ("iphone", "60", [2, 3]),
    ("ipad", "20", [1, 2]), ("ipad", "29", [1, 2]),
    ("ipad", "40", [1, 2]), ("ipad", "76", [1, 2]),
    ("ipad", "83.5", [2]), ("ios-marketing", "1024", [1])
] {
    for scale in scales {
        let pixels = Int(Double(points)! * Double(scale))
        let name = "AppIcon-\(pixels).png"
        try makePNG(pixels: pixels).write(to: folder.appendingPathComponent(name))
        images.append(["idiom": idiom, "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: folder.appendingPathComponent("Contents.json"))
print("Generated opaque AppIcon PNGs (including 1024×1024).")
