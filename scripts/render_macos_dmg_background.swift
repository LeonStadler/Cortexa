import AppKit
import Foundation

enum BackgroundRenderError: Error {
    case invalidArguments
    case invalidImage(URL)
    case bitmapCreationFailed
    case pngEncodingFailed
}

func renderBackground(_ image: NSImage, scale: Int, destination: URL) throws {
    let size: NSSize = image.size
    let width: Int = Int(size.width) * scale
    let height: Int = Int(size.height) * scale
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw BackgroundRenderError.bitmapCreationFailed
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()

    // Both representations occupy the same number of Finder points.
    bitmap.size = size
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw BackgroundRenderError.pngEncodingFailed
    }
    try png.write(to: destination)
}

guard CommandLine.arguments.count == 4 else {
    throw BackgroundRenderError.invalidArguments
}
let source: URL = URL(fileURLWithPath: CommandLine.arguments[1])
guard let image = NSImage(contentsOf: source), image.size.width > 0, image.size.height > 0 else {
    throw BackgroundRenderError.invalidImage(source)
}
image.cacheMode = .never
try renderBackground(image, scale: 1, destination: URL(fileURLWithPath: CommandLine.arguments[2]))
try renderBackground(image, scale: 2, destination: URL(fileURLWithPath: CommandLine.arguments[3]))
