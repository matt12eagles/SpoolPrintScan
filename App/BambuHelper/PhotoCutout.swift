import CoreImage
import FilamentCore
import ImageIO
import UIKit
import Vision

/// A picture with the objects in it cut out from the background, on the iPhone itself.
struct PhotoCutout: Sendable {
    let width: Int, height: Int
    private let rgba: [UInt8]
    /// One mask per object, the largest first.
    private let masks: [[UInt8]]
    var count: Int { masks.count }

    static func image(_ data: Data, side: Int = 640) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
    }

    /// Nil when nothing stands out from the background.
    init?(_ image: CGImage) {
        let width = image.width, height = image.height
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            // A see-through background counts as white.
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil, let found = request.results?.first else { return nil }
        var masks: [(bytes: [UInt8], size: Int)] = []
        for object in found.allInstances.prefix(8) {
            guard let buffer = try? found.generateScaledMaskForImage(forInstances: IndexSet(integer: object), from: handler), let bytes = Self.bytes(buffer, width, height) else { continue }
            let size = bytes.reduce(0) { $0 + ($1 > 127 ? 1 : 0) }
            if size * 200 > width * height { masks.append((bytes, size)) }
        }
        guard !masks.isEmpty else { return nil }
        self.width = width
        self.height = height
        self.rgba = rgba
        self.masks = masks.sorted { $0.size > $1.size }.map(\.bytes)
    }

    private static func bytes(_ buffer: CVPixelBuffer, _ width: Int, _ height: Int) -> [UInt8]? {
        guard CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        var result = [UInt8](repeating: 0, count: width * height)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let line = (base + y * row).assumingMemoryBound(to: Float32.self)
            for x in 0..<width { result[y * width + x] = UInt8(max(0, min(255, line[x] * 255))) }
        }
        return result
    }

    func photo(of object: Int) -> ObjectPhoto? {
        guard masks.indices.contains(object) else { return nil }
        return ObjectPhoto(rgba: rgba, mask: masks[object], width: width, height: height)
    }

    /// The object at a place in the picture, given from 0 to 1.
    func object(at place: CGPoint) -> Int? {
        let x = Int(place.x * CGFloat(width)), y = Int(place.y * CGFloat(height))
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return masks.firstIndex { $0[y * width + x] > 127 }
    }

    /// The picture with everything but one object faded.
    func picture(of object: Int) -> UIImage? {
        guard masks.indices.contains(object) else { return nil }
        var faded = rgba
        for at in 0..<width * height {
            let share = 0.25 + 0.75 * Double(masks[object][at]) / 255
            for c in 0..<3 { faded[at * 4 + c] = UInt8(Double(faded[at * 4 + c]) * share + 232 * (1 - share)) }
        }
        guard let provider = CGDataProvider(data: Data(faded) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image)
    }
}
