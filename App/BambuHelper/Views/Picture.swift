import FilamentCore
import SwiftUI
import UIKit

/// Rendered rolls and prints, tinted with any filament color. `Art/render.py` makes the files.
enum Picture {
    private static let made = NSCache<NSString, UIImage>()
    private static let tiles = NSCache<NSString, Tiles>()

    private final class Tiles: Sendable { let bytes: [UInt8], width: Int, height: Int, count: Int
        init(bytes: [UInt8], width: Int, height: Int, count: Int) { self.bytes = bytes; self.width = width; self.height = height; self.count = count }
    }

    static func key(_ name: String, _ zones: [[String]], small: Bool) -> String { "\(name) \(zones) \(small)" }
    /// A picture that was made before.
    static func ready(_ key: String) -> UIImage? { made.object(forKey: key as NSString) }

    /// One list of colors for each part that can be tinted. Several colors blend from left to right. Takes a moment, so not on the main thread.
    static func tinted(_ name: String, zones: [[String]], small: Bool) -> UIImage? {
        let key = key(name, zones, small: small)
        if let image = ready(key) { return image }
        guard let art = load(name, count: zones.count + 1), let image = paint(art, zones: zones.map { $0.map(linear) }, step: small ? 2 : 1) else { return nil }
        made.setObject(image, forKey: key as NSString)
        return image
    }

    private static func load(_ name: String, count: Int) -> Tiles? {
        if let art = tiles.object(forKey: name as NSString) { return art }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"), let image = UIImage(contentsOfFile: url.path)?.cgImage else { return nil }
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { place -> Bool in
            guard let context = CGContext(data: place.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let art = Tiles(bytes: bytes, width: width / count, height: height, count: count)
        tiles.setObject(art, forKey: name as NSString)
        return art
    }

    private static let toLinear: [Float] = (0..<256).map { let v = Float($0) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    private static let toScreen: [UInt8] = (0...4096).map { let v = Float($0) / 4096; return UInt8((255 * (v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055)).rounded()) }

    private static func linear(_ hex: String) -> SIMD3<Float> {
        let value = Int(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")).prefix(6), radix: 16) ?? 0xC5CED2
        return SIMD3(toLinear[value >> 16 & 255], toLinear[value >> 8 & 255], toLinear[value & 255])
    }

    private static func paint(_ art: Tiles, zones: [[SIMD3<Float>]], step size: Int) -> UIImage? {
        let row = art.width * art.count * 4
        let width = art.width / size, height = art.height / size
        var result = [UInt8](repeating: 0, count: width * height * 4)
        // How far each zone reaches, so a blend of colors runs across all of it.
        let reach = (0..<art.count).map { tile -> ClosedRange<Int> in
            var low = art.width, high = 0
            for y in stride(from: 0, to: art.height, by: 4) {
                for x in 0..<art.width where art.bytes[y * row + (tile * art.width + x) * 4 + 2] > 128 { low = min(low, x); high = max(high, x) }
            }
            return low <= high ? low...high : 0...0
        }
        for line in 0..<height {
            for column in 0..<width {
                let x = column * size, y = line * size
                var light = SIMD3<Float>.zero, solid: Float = 0
                for tile in 0..<art.count {
                    let at = y * row + (tile * art.width + x) * 4, alpha = Float(art.bytes[at + 2]) / 255
                    guard alpha > 0 else { continue }
                    let shade = toLinear[Int(art.bytes[at])]
                    if tile == 0 { light += SIMD3(repeating: shade * alpha) } else {
                        let colors = zones[tile - 1], range = reach[tile]
                        var color = colors.first ?? SIMD3(repeating: 0.5)
                        if colors.count > 1 {
                            let along = min(0.9999, max(0, Float(x - range.lowerBound) / Float(max(1, range.count)))) * Float(colors.count - 1), step = Int(along)
                            color = colors[step] + (colors[step + 1] - colors[step]) * (along - Float(step))
                        }
                        // The pictures were lit on a material that returns 80% of the light.
                        light += (color * (shade / 0.8) + SIMD3(repeating: toLinear[Int(art.bytes[at + 1])])) * alpha
                    }
                    solid += alpha
                }
                guard solid > 0 else { continue }
                let opacity = min(1, solid), color = light / solid, at = (line * width + column) * 4
                for channel in 0..<3 { result[at + channel] = UInt8(Float(toScreen[Int(min(1, max(0, color[channel])) * 4096)]) * opacity) }
                result[at + 3] = UInt8(opacity * 255)
            }
        }
        guard let data = CGDataProvider(data: Data(result) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// A picture that takes the filament colors it is given.
struct PictureView: View {
    var name: String
    var zones: [[String]]
    /// Half the detail, for lists.
    var small = false
    @State private var made: (key: String, image: UIImage)?

    var body: some View {
        let key = Picture.key(name, zones, small: small)
        ZStack {
            Color.clear
            if let image = made?.key == key ? made?.image : Picture.ready(key) { Image(uiImage: image).resizable().scaledToFit() }
        }
        .accessibilityHidden(true)
        .task(id: key) {
            guard made?.key != key else { return }
            let name = name, zones = zones, small = small
            if let image = await Task.detached(priority: .userInitiated, operation: { Picture.tinted(name, zones: zones, small: small) }).value, !Task.isCancelled { made = (key, image) }
        }
    }
}
