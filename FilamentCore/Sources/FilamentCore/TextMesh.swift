#if canImport(SceneKit)
import CoreText
import Foundation
import ModelIO
import SceneKit

public enum TextMesh {
    /// Bold letters as a solid, lying flat and facing up. Nil when there is nothing to print, such as only spaces.
    public static func make(_ text: String) -> Mesh? {
        let base = CTFontCreateUIFontForLanguage(.emphasizedSystem, 20, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, 20, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): base]))
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &places)
            // Letters the font lacks come from another font.
            let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] as! CTFont
            for (glyph, place) in zip(glyphs, places) {
                if let shape = CTFontCreatePathForGlyph(font, glyph, nil) { path.addPath(shape, transform: CGAffineTransform(translationX: place.x, y: place.y)) }
            }
        }
        // Joins strokes that overlap within a letter.
        return Outline.solid(loops(in: path.normalized(using: .winding)), depth: 2)
    }

    /// The path as closed loops, with curves cut into short straight pieces.
    private static func loops(in path: CGPath) -> [[SIMD2<Double>]] {
        var loops: [[SIMD2<Double>]] = []
        path.applyWithBlock { item in
            let points = item.pointee.points
            func at(_ index: Int) -> SIMD2<Double> { SIMD2(Double(points[index].x), Double(points[index].y)) }
            let steps = 8
            switch item.pointee.type {
            case .moveToPoint: loops.append([at(0)])
            case .addLineToPoint: loops[loops.count - 1].append(at(0))
            case .addQuadCurveToPoint:
                let a = loops[loops.count - 1].last!, b = at(0), c = at(1)
                for step in 1...steps {
                    let t = Double(step) / Double(steps), u = 1 - t
                    let first = a * (u * u), second = b * (2 * u * t), third = c * (t * t)
                    loops[loops.count - 1].append(first + second + third)
                }
            case .addCurveToPoint:
                let a = loops[loops.count - 1].last!, b = at(0), c = at(1), d = at(2)
                for step in 1...steps {
                    let t = Double(step) / Double(steps), u = 1 - t
                    let first = a * (u * u * u), second = b * (3 * u * u * t), third = c * (3 * u * t * t), fourth = d * (t * t * t)
                    loops[loops.count - 1].append(first + second + third + fourth)
                }
            case .closeSubpath: break
            @unknown default: break
            }
        }
        return loops
    }
}

public extension Mesh {
    /// Copies the triangles out of a SceneKit shape.
    /// `color` gives the color at a place in the scan's picture.
    /// `splits` cuts each triangle into four that many times and gives every new corner its own color. Corners aren't shared then.
    init?(_ geometry: SCNGeometry, splits: Int = 0, color: ((SIMD2<Float>) -> SIMD3<UInt8>)? = nil) {
        guard let places = geometry.sources.firstIndex(where: { $0.semantic == .vertex }), let corners = Self.vectors(geometry.sources[places], 3) else { return nil }
        self.init(points: corners.map { SIMD3($0[0], $0[1], $0[2]) })
        let skins = geometry.sources.firstIndex { $0.semantic == .texcoord }
        let skin = color == nil ? nil : skins.flatMap { Self.vectors(geometry.sources[$0], 2) }
        let known = points
        if splits > 0 { points = [] }
        if skin != nil { colors = Array(repeating: SIMD3(repeating: 128), count: points.count) }

        func cut(_ p: [SIMD3<Float>], _ s: [SIMD2<Float>], _ left: Int) {
            guard left > 0 else {
                triangles.append(SIMD3(UInt32(points.count), UInt32(points.count + 1), UInt32(points.count + 2)))
                points += p
                if skin != nil, let color { colors += s.map(color) }
                return
            }
            let q = [(p[0] + p[1]) / 2, (p[1] + p[2]) / 2, (p[2] + p[0]) / 2], r = [(s[0] + s[1]) / 2, (s[1] + s[2]) / 2, (s[2] + s[0]) / 2]
            cut([p[0], q[0], q[2]], [s[0], r[0], r[2]], left - 1)
            cut([q[0], p[1], q[1]], [r[0], s[1], r[1]], left - 1)
            cut([q[2], q[1], p[2]], [r[2], r[1], s[2]], left - 1)
            cut(q, r, left - 1)
        }
        for element in geometry.elements {
            // A scan lists two numbers per corner: one for its place and one for its spot in the picture.
            let channels = max(1, element.indicesChannelCount), size = element.bytesPerIndex
            func channel(of source: Int) -> Int {
                guard channels > 1, let map = geometry.geometrySourceChannels, source < map.count else { return 0 }
                return min(channels - 1, map[source].intValue)
            }
            let place = channel(of: places), spot = skins.map(channel) ?? 0
            let total = element.data.count / size / channels
            element.data.withUnsafeBytes { bytes in
                func index(_ corner: Int, _ channel: Int) -> Int {
                    let at = element.hasInterleavedIndicesChannels ? corner * channels + channel : channel * total + corner
                    return size == 2 ? Int(bytes.loadUnaligned(fromByteOffset: at * 2, as: UInt16.self)) : size == 4 ? Int(bytes.loadUnaligned(fromByteOffset: at * 4, as: UInt32.self)) : Int(bytes[at])
                }
                func add(_ a: Int, _ b: Int, _ c: Int) {
                    guard max(a, b, c) < total else { return }
                    let at = [a, b, c].map { index($0, place) }
                    guard at.allSatisfy({ $0 < known.count }) else { return }
                    if splits > 0 {
                        let spots = [a, b, c].map { corner -> SIMD2<Float> in
                            let spot = index(corner, spot)
                            return skin.flatMap { spot < $0.count ? SIMD2($0[spot][0], $0[spot][1]) : nil } ?? .zero
                        }
                        return cut(at.map { known[$0] }, spots, splits)
                    }
                    triangles.append(SIMD3(UInt32(at[0]), UInt32(at[1]), UInt32(at[2])))
                    guard let skin, let color else { return }
                    for (corner, point) in zip([a, b, c], at) {
                        let spot = index(corner, spot)
                        if spot < skin.count { colors[point] = color(SIMD2(skin[spot][0], skin[spot][1])) }
                    }
                }
                switch element.primitiveType {
                case .triangles: for t in 0..<element.primitiveCount { add(t * 3, t * 3 + 1, t * 3 + 2) }
                case .triangleStrip: for t in 0..<element.primitiveCount { t % 2 == 0 ? add(t, t + 1, t + 2) : add(t + 1, t, t + 2) }
                default: break
                }
            }
        }
        guard !triangles.isEmpty else { return nil }
    }

    private static func vectors(_ source: SCNGeometrySource, _ parts: Int) -> [[Float]]? {
        guard source.usesFloatComponents, source.bytesPerComponent == 4, source.componentsPerVector >= parts else { return nil }
        return source.data.withUnsafeBytes { bytes in
            (0..<source.vectorCount).map { index in
                (0..<parts).map { bytes.loadUnaligned(fromByteOffset: source.dataOffset + index * source.dataStride + $0 * 4, as: Float.self) }
            }
        }
    }
}

/// The picture wrapped around a scan.
private struct TexturePaint {
    var bytes: [UInt8]
    let side = 2048

    init?(_ url: URL) {
        let asset = MDLAsset(url: url)
        asset.loadTextures()
        var picture: CGImage?
        for case let mesh as MDLMesh in asset.childObjects(of: MDLMesh.self) {
            for case let part as MDLSubmesh in mesh.submeshes ?? [] where picture == nil {
                picture = part.material?.property(with: .baseColor)?.textureSamplerValue?.texture?.imageFromTexture()?.takeUnretainedValue()
            }
        }
        guard let picture else { return nil }
        bytes = [UInt8](repeating: 128, count: side * side * 4)
        let side = side
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
    }

    func color(at spot: SIMD2<Float>) -> SIMD3<UInt8> {
        guard spot.x.isFinite, spot.y.isFinite else { return SIMD3(repeating: 128) }
        // SceneKit measures down from the top of the picture, as the bytes do.
        func pixel(_ part: Float) -> Int { Int(min(Float(side - 1), max(0, part * Float(side)))) }
        let at = (pixel(spot.y) * side + pixel(spot.x)) * 4
        return SIMD3(bytes[at], bytes[at + 1], bytes[at + 2])
    }

    /// Averaged over the nearest pixels, which evens out the picture's noise.
    func softColor(at spot: SIMD2<Float>) -> SIMD3<UInt8> {
        guard spot.x.isFinite, spot.y.isFinite else { return SIMD3(repeating: 128) }
        let x = Int(min(Float(side - 1), max(0, spot.x * Float(side)))), y = Int(min(Float(side - 1), max(0, spot.y * Float(side))))
        var sum = SIMD3<Float>.zero, whole: Float = 0
        for v in -2...2 { for u in -2...2 {
            let at = (min(side - 1, max(0, y + v)) * side + min(side - 1, max(0, x + u))) * 4, weight = Self.weights[abs(u)] * Self.weights[abs(v)]
            sum += SIMD3(Float(bytes[at]), Float(bytes[at + 1]), Float(bytes[at + 2])) * weight
            whole += weight
        } }
        return SIMD3<UInt8>((sum / whole).rounded(.toNearestOrAwayFromZero))
    }
    private static let weights: [Float] = [1, 0.8, 0.41]
}

public extension Mesh {
    /// Reads an object scan. Scans are in meters with y pointing up, and may be open underneath.
    /// `splits` makes the triangles smaller, with the picture's color at every new corner.
    static func scan(at url: URL, splits: Int = 0) throws -> Mesh {
        let scene = try SCNScene(url: url)
        let paint = TexturePaint(url)
        var result = Mesh()
        scene.rootNode.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry, let part = Mesh(geometry, splits: splits, color: splits > 0 ? paint?.softColor : paint?.color) else { return }
            let place = node.simdWorldTransform
            result.append(part.turned { point in
                let moved = place * SIMD4(point.x, point.y, point.z, 1)
                return SIMD3(moved.x, -moved.z, moved.y) * 1000
            })
        }
        guard !result.triangles.isEmpty else { throw ModelFileError.empty }
        return result.welded().withoutCrumbs().closingHoles()
    }
}
#endif
