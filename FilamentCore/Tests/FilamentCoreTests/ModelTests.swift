#if canImport(SceneKit)
import ImageIO
import SceneKit
#endif
import XCTest
@testable import FilamentCore

final class ModelTests: XCTestCase {
    let cube = Mesh.box(SIMD3(0, 0, 0), SIMD3(20, 10, 30))

    func testBoxIsClosedAndFacesOutward() {
        XCTAssertTrue(cube.isClosed)
        XCTAssertEqual(cube.volume, 6000, accuracy: 0.01)
        XCTAssertEqual(cube.tippedForward().volume, 6000, accuracy: 0.01)
        XCTAssertEqual(cube.spun().volume, 6000, accuracy: 0.01)
    }

    func testSTLRoundTrip() throws {
        let data = STL.write([ModelPart(name: "a", mesh: cube, colorName: "Red", hex: "#FF0000")])
        XCTAssertEqual(data.count, 84 + 12 * 50)
        let back = try STL.read(data)
        XCTAssertEqual(back.points.count, 8)
        XCTAssertTrue(back.isClosed)
        XCTAssertEqual(back.volume, 6000, accuracy: 0.01)
    }

    func testTextSTLAndBadFiles() throws {
        let facet = "facet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1e1 0\nendloop\nendfacet\n"
        XCTAssertEqual(try STL.read(Data("solid x\n\(facet)endsolid".utf8)).triangles.count, 1)
        XCTAssertThrowsError(try STL.read(Data("hello".utf8)))
        XCTAssertThrowsError(try STL.read(Data("solid x\nendsolid".utf8)))
        XCTAssertThrowsError(try ThreeMF.read(Data("hello".utf8)))
    }

    func testClosingHoles() {
        var open = cube
        open.triangles.removeFirst(2)
        XCTAssertFalse(open.isClosed)
        let closed = open.closingHoles()
        XCTAssertTrue(closed.isClosed)
        XCTAssertEqual(closed.volume, 6000, accuracy: 0.01)
        open.triangles.removeAll { $0.x == 4 }
        XCTAssertTrue(open.closingHoles().isClosed)
    }

    func test3MFRoundTrip() throws {
        let parts = [ModelPart(name: "Model & co", mesh: cube, colorName: "Red", hex: "#FF0000"), ModelPart(name: "Text", mesh: cube.moved(by: SIMD3(30, 0, 0)), colorName: "Black", hex: "000000FF")]
        let data = ThreeMF.write(parts, title: "A <test>")
        let model = String(decoding: try Zip.read(data) { $0.hasSuffix(".model") }["3D/3dmodel.model"]!, as: UTF8.self)
        XCTAssertTrue(model.contains("displaycolor=\"#000000\""))
        let back = try ThreeMF.read(data)
        XCTAssertEqual(back.volume, 12000, accuracy: 0.1)
        XCTAssertEqual(back.bounds?.size, SIMD3(50, 10, 30))
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("sample.3mf"))
    }

    func test3MFWithPartsInOtherFilesAndTransforms() throws {
        let mesh = "<mesh><vertices><vertex x='0' y='0' z='0'/><vertex x='1' y='0' z='0'/><vertex x='0' y='1' z='0'/><vertex x='0' y='0' z='1'/></vertices><triangles><triangle v1='0' v2='2' v3='1'/><triangle v1='0' v2='1' v3='3'/><triangle v1='1' v2='2' v3='3'/><triangle v1='0' v2='3' v3='2'/></triangles></mesh>"
        let data = Zip.write([
            ("3D/3dmodel.model", Data("<model unit='centimeter' xmlns:p='u'><resources><object id='2'><components><component p:path='/3D/Objects/a.model' objectid='1' transform='2 0 0 0 2 0 0 0 2 0 0 0'/></components></object></resources><build><item objectid='2' transform='-1 0 0 0 1 0 0 0 1 5 0 0'/></build></model>".utf8)),
            ("3D/Objects/a.model", Data("<model><resources><object id='1'>\(mesh)</object></resources><build/></model>".utf8)),
        ])
        let back = try ThreeMF.read(data)
        XCTAssertEqual(back.bounds, Mesh.Bounds(low: SIMD3(30, 0, 0), high: SIMD3(50, 20, 20)))
        XCTAssertEqual(back.volume, 8000 / 6, accuracy: 0.5)
    }

    #if canImport(Compression)
    func testCompressed3MF() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/compressed", withExtension: "3mf"))
        XCTAssertEqual(try ThreeMF.read(Data(contentsOf: url)).volume, 1000, accuracy: 0.1)
    }
    #endif

    func testResizeAndText() {
        var edit = ModelEdit(name: "Box", mesh: cube.moved(by: SIMD3(100, 100, 100)))
        edit.setWidth(40)
        XCTAssertEqual(edit.size, SIMD3(40, 20, 60))
        let letters = Mesh.box(SIMD3(0, 0, 0), SIMD3(30, 10, 2))
        edit.textHeight = 5

        let base = edit.assembled(letters: letters)
        XCTAssertEqual(base.base!.bounds!.low.z, 0)
        XCTAssertLessThan(base.model.bounds!.low.z, base.base!.bounds!.high.z)
        XCTAssertLessThan(base.text!.bounds!.high.y, base.model.bounds!.low.y)

        edit.placement = .top
        let top = edit.assembled(letters: letters)
        XCTAssertFalse(top.textOverhangs)
        XCTAssertEqual(top.text!.bounds!.size.x, 15, accuracy: 0.01)
        XCTAssertEqual(top.text!.bounds!.high.z, 60 + ModelEdit.raise, accuracy: 0.01)
        XCTAssertLessThan(top.text!.bounds!.low.z, 60)

        edit.placement = .front
        edit.textUp = 1
        let front = edit.assembled(letters: letters)
        XCTAssertEqual(front.text!.bounds!.low.y, -10 - ModelEdit.raise, accuracy: 0.01)
        XCTAssertEqual(front.text!.bounds!.high.z, 60, accuracy: 0.01)
        XCTAssertGreaterThan(front.text!.volume, 0)

        edit.textHeight = 30
        XCTAssertTrue(edit.assembled(letters: letters).textOverhangs)
        XCTAssertNil(edit.assembled(letters: nil).text)
    }

    #if canImport(SceneKit)
    func testLettersAreSolid() throws {
        for text in ["Boo & 8", "Hello", "é%", "@g$B", "日本 ♥"] {
            let letters = try XCTUnwrap(TextMesh.make(text))
            XCTAssertGreaterThan(letters.volume, 0, text)
            XCTAssertTrue(letters.isClosed, text)
            let size = letters.bounds!.size
            XCTAssertEqual(size.z, 2, accuracy: 0.01)
        }
        XCTAssertNil(TextMesh.make("  "))
    }

    /// Stands in for a real scan: an object 10 cm tall, saved and read back in the format scans use.
    func testScanBecomesMillimetersWithZUp() throws {
        let scene = SCNScene()
        scene.rootNode.addChildNode(SCNNode(geometry: SCNCylinder(radius: 0.02, height: 0.1)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scan.usdz")
        XCTAssertTrue(scene.write(to: url, options: nil, delegate: nil, progressHandler: nil))
        let mesh = try Mesh.scan(at: url)
        XCTAssertEqual(mesh.bounds!.size.z, 100, accuracy: 0.5)
        XCTAssertEqual(mesh.bounds!.size.x, 40, accuracy: 0.5)
        XCTAssertGreaterThan(mesh.volume, 0)
        XCTAssertTrue(mesh.isClosed)
    }

    /// Real scans number places and picture spots separately, in one mixed list.
    func testScanWithSeparatePictureNumbers() throws {
        let places = SCNGeometrySource(vertices: [SCNVector3(0, 0, 0), SCNVector3(1, 0, 0), SCNVector3(1, 1, 0), SCNVector3(0, 1, 0)])
        let spots = SCNGeometrySource(textureCoordinates: (0..<6).map { CGPoint(x: Double($0) / 10, y: 0) })
        let mixed: [UInt32] = [0, 5, 1, 4, 2, 3, 0, 5, 2, 3, 3, 0], apart: [UInt32] = [0, 1, 2, 0, 2, 3, 5, 4, 3, 5, 3, 0]
        for (list, interleaved) in [(mixed, true), (apart, false)] {
            let element = SCNGeometryElement(data: list.withUnsafeBytes { Data($0) }, primitiveType: .triangles, primitiveCount: 2, indicesChannelCount: 2, interleavedIndicesChannels: interleaved, bytesPerIndex: 4)
            let geometry = SCNGeometry(sources: [places, spots], elements: [element], sourceChannels: [0, 1])
            let mesh = try XCTUnwrap(Mesh(geometry) { SIMD3(UInt8(($0.x * 10).rounded()), 0, 0) })
            XCTAssertEqual(mesh.triangles, [SIMD3(0, 1, 2), SIMD3(0, 2, 3)])
            XCTAssertEqual(mesh.colors.map(\.x), [5, 4, 3, 0])
        }
    }

    func testScanKeepsItsColors() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Red in the top half, blue in the bottom half.
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 32, width: 64, height: 32))
        let picture = CGImageDestinationCreateWithURL(folder.appendingPathComponent("skin.png") as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(picture, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(picture))
        let file = folder.appendingPathComponent("scan.usda")
        try #"""
        #usda 1.0
        (
            defaultPrim = "Scan"
            metersPerUnit = 1
            upAxis = "Y"
        )
        def Xform "Scan" {
            def Mesh "Shape" (prepend apiSchemas = ["MaterialBindingAPI"]) {
                int[] faceVertexCounts = [3, 3]
                int[] faceVertexIndices = [0, 1, 2, 0, 2, 3]
                point3f[] points = [(0, 0, 0), (0.1, 0, 0), (0.1, 0.1, 0), (0, 0.1, 0)]
                texCoord2f[] primvars:st = [(0.1, 0.9), (0.9, 0.9), (0.9, 0.1), (0.1, 0.1)] (interpolation = "faceVarying")
                int[] primvars:st:indices = [3, 2, 1, 3, 1, 0]
                rel material:binding = </Scan/Paint>
            }
            def Material "Paint" {
                token outputs:surface.connect = </Scan/Paint/Surface.outputs:surface>
                def Shader "Surface" {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor.connect = </Scan/Paint/Skin.outputs:rgb>
                    token outputs:surface
                }
                def Shader "Where" {
                    uniform token info:id = "UsdPrimvarReader_float2"
                    string inputs:varname = "st"
                    float2 outputs:result
                }
                def Shader "Skin" {
                    uniform token info:id = "UsdUVTexture"
                    asset inputs:file = @skin.png@
                    float2 inputs:st.connect = </Scan/Paint/Where.outputs:result>
                    float3 outputs:rgb
                }
            }
        }
        """#.write(to: file, atomically: true, encoding: .utf8)
        let mesh = try Mesh.scan(at: file)
        XCTAssertEqual(mesh.colors.count, mesh.points.count)
        XCTAssertEqual(mesh.bounds!.size.x, 100, accuracy: 0.1)
        XCTAssertEqual(mesh.bounds!.size.z, 100, accuracy: 0.1)
        for (point, color) in zip(mesh.points, mesh.colors) where point.z < 1 || point.z > 99 {
            XCTAssertGreaterThan(point.z > 50 ? color.x : color.z, 200, "\(point) \(color)")
            XCTAssertLessThan(point.z > 50 ? color.z : color.x, 60, "\(point) \(color)")
        }
    }
    #endif

    func testOutlinesWithHoles() throws {
        func circle(_ x: Double, _ y: Double, _ radius: Double, _ sides: Int) -> [Outline.Point] {
            (0..<sides).map { Outline.Point(x + radius * cos(Double($0) / Double(sides) * 2 * .pi), y + radius * sin(Double($0) / Double(sides) * 2 * .pi)) }
        }
        let square: [Outline.Point] = [.init(0, 0), .init(10, 0), .init(20, 0), .init(20, 20), .init(0, 20)]
        let shapes: [[[Outline.Point]]] = [
            [square],
            [square, circle(10, 10, 5, 24).reversed()],
            [square, circle(5, 5, 3, 16), circle(15, 5, 3, 16), circle(5, 15, 3, 16), circle(15, 15, 3, 17)],
            [square, circle(10, 10, 8, 40), circle(10, 10, 4, 30), circle(10, 10, 2, 9), circle(40, 10, 8, 12)],
        ]
        for (index, shape) in shapes.enumerated() {
            let solid = try XCTUnwrap(Outline.solid(shape, depth: 2))
            XCTAssertTrue(solid.isClosed, "\(index)")
            let nested = index == 3 ? [1.0, -1, 1, -1, 1] : [1.0] + Array(repeating: -1, count: shape.count - 1)
            let expected = zip(shape, nested).reduce(0) { $0 + abs(Outline.area($1.0)) * $1.1 } * 2
            XCTAssertEqual(Double(solid.volume), expected, accuracy: 0.01, "\(index)")
            // Overlapping or flipped triangles would make the top larger than the shape.
            let top = solid.triangles.filter { t in [t.x, t.y, t.z].allSatisfy { solid.points[Int($0)].z == 2 } }
            let covered = top.reduce(0.0) { sum, t in
                let p = [t.x, t.y, t.z].map { solid.points[Int($0)] }
                let turn = (p[1].x - p[0].x) * (p[2].y - p[0].y) - (p[2].x - p[0].x) * (p[1].y - p[0].y)
                XCTAssertGreaterThanOrEqual(turn, -1e-4)
                return sum + Double(abs(turn)) / 2
            }
            XCTAssertEqual(covered, expected / 2, accuracy: 0.01, "\(index)")
        }
    }

    func testColorDistance() {
        XCTAssertEqual(ColorDistance.between("#FF0000", "#FF0000"), 0)
        // Published check value for pure red and pure green.
        XCTAssertEqual(ColorDistance.between("#FF0000", "#00FF00"), 86.6, accuracy: 0.2)
        XCTAssertEqual(ColorDistance.between("#000000", "#FFFFFF"), 100, accuracy: 0.1)
    }

    func testIdeasAndBuying() {
        func color(_ code: String) -> Filament { ColorCatalog.bambu.entry(code: code)!.filament }
        let shelf = ["10603", "10100", "10101", "10400"].map(color)
        let matches = Ideas.matches(for: shelf)
        XCTAssertTrue(matches.first { $0.idea.name == "Panda" }!.missing.isEmpty)
        let photo = matches.first { $0.idea.name == "Full-color photo lithophane" }!
        XCTAssertEqual(photo.missing.map(\.name), ["Magenta"])
        let buy = Ideas.buyNext(for: shelf)
        XCTAssertTrue(buy.contains { $0.filament.code == "10202" && $0.completes.contains { $0.name == photo.idea.name } })
        XCTAssertEqual(Set(buy.map(\.id)).count, buy.count)
        XCTAssertFalse(buy.contains { shelf.map(\.key).contains($0.id) })
        // Every color an idea asks for can be bought.
        for need in Set(Ideas.all.flatMap(\.needs)) {
            XCTAssertTrue(ColorCatalog.bambu.entries.contains { ["PLA Basic", "PLA Matte"].contains($0.line) && need.distance(to: $0.filament) != nil }, need.name)
        }
    }

    /// A ball made of latitude rings, with a bump on every other point.
    private func roughBall(bump: Float) -> Mesh {
        let rings = 24, sides = 48
        var ball = Mesh(points: [SIMD3(0, 0, -20), SIMD3(0, 0, 20)])
        for ring in 1..<rings {
            for side in 0..<sides {
                let up = Float(ring) / Float(rings) * .pi, around = Float(side) / Float(sides) * 2 * .pi
                let radius = 20 + ((ring + side) % 2 == 0 ? bump : -bump)
                ball.points.append(SIMD3(sin(up) * cos(around), sin(up) * sin(around), -cos(up)) * radius)
            }
        }
        func at(_ ring: Int, _ side: Int) -> UInt32 { UInt32(2 + (ring - 1) * sides + side % sides) }
        for side in 0..<sides {
            ball.triangles += [SIMD3(0, at(1, side + 1), at(1, side)), SIMD3(1, at(rings - 1, side), at(rings - 1, side + 1))]
            for ring in 1..<rings - 1 { ball.triangles += [SIMD3(at(ring, side), at(ring, side + 1), at(ring + 1, side + 1)), SIMD3(at(ring, side), at(ring + 1, side + 1), at(ring + 1, side))] }
        }
        return ball
    }

    func testSmoothingRemovesBumpsAndKeepsSize() {
        let rough = roughBall(bump: 1), smooth = rough.smoothed(rounds: 6)
        func unevenness(_ mesh: Mesh) -> Float { mesh.points.map { abs(($0 * $0).sum().squareRoot() - 20) }.reduce(0, +) / Float(mesh.points.count) }
        XCTAssertTrue(rough.isClosed)
        XCTAssertTrue(smooth.isClosed)
        XCTAssertLessThan(unevenness(smooth), unevenness(rough) / 3)
        XCTAssertEqual(smooth.volume / roughBall(bump: 0).volume, 1, accuracy: 0.03)

        var edit = ModelEdit(name: "Ball", mesh: rough)
        edit.smooth(2)
        edit.spin()
        edit.smooth(0)
        XCTAssertEqual(edit.original, rough.onPlate().spun().onPlate())
    }

    func testLapCoverage() {
        var lap = LapCoverage()
        for _ in 0..<50 { lap.add(angle: 0.02) }
        XCTAssertLessThan(lap.share, 0.12)
        for step in -6...6 { lap.add(angle: Double(step) * .pi / 6) }
        XCTAssertTrue(lap.isAllAround)
        var half = LapCoverage()
        for step in 0...12 { half.add(angle: Double(step) * .pi / 12) }
        XCTAssertEqual(half.share, 0.55, accuracy: 0.05)
        half.add(angle: .nan)
    }

    func testBlindSpot() {
        func spot(_ degrees: [Double], taken: Int) -> BlindSpot {
            BlindSpot(offsets: degrees.map { SIMD3(Float(sin($0 * .pi / 180)), 0.4, Float(cos($0 * .pi / 180))) }, taken: taken)
        }
        let lap = stride(from: 0.0, to: 360, by: 18).map { $0 }, whole = spot(lap, taken: 20)
        XCTAssertEqual(whole.gap, 18, accuracy: 0.1)
        XCTAssertFalse(whole.isWide || whole.isWorthAnotherBuild)
        // Five photos in a row that didn't line up.
        let half = spot(lap.filter { $0 < 60 || $0 > 220 }, taken: 20)
        XCTAssertEqual(half.gap, 180, accuracy: 0.1)
        XCTAssertTrue(half.isWide && half.isWorthAnotherBuild)
        XCTAssertTrue(whole.isBetter(than: half))
        XCTAssertFalse(half.isBetter(than: whole) || half.isBetter(than: half))
        // The gap can lie across the angle where counting starts again.
        XCTAssertEqual(spot([-100, 0, 100], taken: 3).gap, 160, accuracy: 0.1)
        // A side the person never walked to can't be won back.
        XCTAssertFalse(spot(stride(from: 0.0, through: 180, by: 15).map { $0 }, taken: 13).isWorthAnotherBuild)
        XCTAssertTrue(BlindSpot(offsets: [], taken: 12).isWide)
    }

    func testMendsADent() throws {
        let whole = roughBall(bump: 0)
        // Push in the side facing x, up to 5 mm deep.
        var dented = whole
        for at in dented.points.indices {
            let gap = dented.points[at] - SIMD3(20, 0, 0), far = (gap * gap).sum().squareRoot()
            if far < 9 { dented.points[at].x -= 5 * (1 - far / 9) }
        }
        let spot = try XCTUnwrap(dented.triangles.indices.max { a, b in
            func x(_ t: SIMD3<UInt32>) -> Float { let p = whole.points[Int(t.x)] + whole.points[Int(t.y)] + whole.points[Int(t.z)]; return p.x }
            return x(dented.triangles[a]) < x(dented.triangles[b])
        })
        func worst(_ mesh: Mesh) -> Float { mesh.points.map { abs(($0 * $0).sum().squareRoot() - 20) }.max()! }
        let mended = try XCTUnwrap(dented.repaired(around: spot, radius: 12))
        XCTAssertGreaterThan(worst(dented), 4)
        XCTAssertLessThan(worst(mended), 0.8)
        XCTAssertEqual(mended.triangles, dented.triangles)
        XCTAssertTrue(mended.isClosed)
        // The far side didn't move.
        for (a, b) in zip(dented.points, mended.points) where a.x < 0 { XCTAssertEqual(a, b) }
        XCTAssertNil(dented.repaired(around: spot, radius: 500))

        var edit = ModelEdit(name: "Ball", mesh: dented)
        let start = edit.original
        XCTAssertEqual(try XCTUnwrap(edit.mend(triangle: spot, radius: 12)), 5, accuracy: 1)
        XCTAssertNotEqual(edit.original, start)
        XCTAssertEqual(edit.lastShape, start)
        edit.undoMend()
        XCTAssertEqual(edit.original, start)
        XCTAssertFalse(edit.canUndoMend)
    }

    func testCrumbsAndColors() {
        var scan = roughBall(bump: 0)
        scan.colors = Array(repeating: SIMD3(200, 30, 30), count: scan.points.count)
        let whole = scan
        var crumb = Mesh.box(SIMD3(50, 0, 0), SIMD3(51, 1, 1))
        crumb.colors = Array(repeating: SIMD3(0, 0, 0), count: 8)
        scan.append(crumb)
        let clean = scan.welded().withoutCrumbs().closingHoles().smoothed(rounds: 1)
        XCTAssertEqual(clean.triangles.count, whole.triangles.count)
        XCTAssertEqual(clean.colors.count, clean.points.count)
        XCTAssertEqual(PhotoColors.main(of: clean).map(\.hex), ["#C81E1E"])
        XCTAssertEqual(PhotoColors.main(of: .box(.zero, SIMD3(1, 1, 1))), [])
    }
}
