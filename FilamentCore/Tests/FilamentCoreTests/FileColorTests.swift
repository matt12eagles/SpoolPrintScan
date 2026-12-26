import XCTest
@testable import FilamentCore

final class FileColorTests: XCTestCase {
    private let box = Mesh.box(.zero, SIMD3(10, 10, 10))

    private func xml(_ mesh: Mesh, _ extra: (Int) -> String = { _ in "" }) -> String {
        "<mesh><vertices>" + mesh.points.map { "<vertex x='\($0.x)' y='\($0.y)' z='\($0.z)'/>" }.joined() + "</vertices><triangles>"
            + mesh.triangles.enumerated().map { "<triangle v1='\($1.x)' v2='\($1.y)' v3='\($1.z)' \(extra($0))/>" }.joined() + "</triangles></mesh>"
    }

    /// A Bambu Studio project with one object of two parts and a helper.
    private func project(_ paint: @escaping (Int) -> String = { _ in "" }) -> Data {
        Zip.write([
            ("3D/3dmodel.model", Data("<model unit='millimeter' xmlns:p='u'><resources><object id='9'><components><component p:path='/3D/Objects/o.model' objectid='1'/><component p:path='/3D/Objects/o.model' objectid='2' transform='1 0 0 0 1 0 0 0 1 20 0 0'/><component p:path='/3D/Objects/o.model' objectid='3' transform='1 0 0 0 1 0 0 0 1 90 0 0'/></components></object></resources><build><item objectid='9'/></build></model>".utf8)),
            ("3D/Objects/o.model", Data("<model><resources><object id='1'>\(xml(box, paint))</object><object id='2'>\(xml(box))</object><object id='3'>\(xml(box))</object></resources><build/></model>".utf8)),
            ("Metadata/model_settings.config", Data("<config><object id='9'><metadata key='name' value='Duck'/><metadata key='extruder' value='2'/><part id='1' subtype='normal_part'><metadata key='name' value='a'/></part><part id='2' subtype='normal_part'><metadata key='extruder' value='3'/></part><part id='3' subtype='support_blocker'><metadata key='extruder' value='1'/></part></object><plate><metadata key='plater_id' value='1'/></plate></config>".utf8)),
            ("Metadata/project_settings.config", Data(##"{"filament_colour": ["#FFFFFF", "#FF0000FF", "#00FF00", "#0000FF"]}"##.utf8)),
        ])
    }

    private func areas(_ mesh: Mesh, _ colors: FileColors) -> [String: Float] {
        var sum: [String: Float] = [:]
        for (face, t) in zip(colors.faces, mesh.triangles) { sum[colors.hexes[Int(face)], default: 0] += mesh.area(of: t) }
        return sum
    }

    func testRollOfEachPart() throws {
        let (mesh, colors) = try ThreeMF.load(project())
        XCTAssertEqual(mesh.bounds?.high.x, 30) // the helper at 90 mm isn't printed
        XCTAssertEqual(areas(mesh, try XCTUnwrap(colors)), ["#FF0000": 600, "#00FF00": 600])
    }

    func testPaintedTriangles() throws {
        // Whole triangles: "4" is roll 1, "8" roll 2, "0C" roll 3 and "1C" roll 4.
        let (mesh, colors) = try ThreeMF.load(project { [0: "paint_color='4'", 1: "paint_color='1C'", 2: "paint_color='0C'", 3: "paint_color='zz'"][$0] ?? "" })
        XCTAssertEqual(areas(mesh, try XCTUnwrap(colors)), ["#FFFFFF": 50, "#0000FF": 50, "#00FF00": 650, "#FF0000": 450])
        XCTAssertTrue(mesh.isClosed)
    }

    func testCutTriangles() throws {
        // Read from the end: 3 cuts all sides into four, then the last child first. One of the four is cut once more, along one side.
        let codes = [0: "8443", 4: "0C1C1", 7: "4\("8881")2"]
        for (index, code) in codes {
            let (mesh, rolls) = PaintCode.cut(box, [index: code])
            XCTAssertTrue(mesh.isClosed, code)
            XCTAssertEqual(mesh.volume, 1000, accuracy: 0.01)
            XCTAssertEqual(mesh.triangles.reduce(0) { $0 + mesh.area(of: $1) }, 600, accuracy: 0.01)
            XCTAssertEqual(rolls.count, mesh.triangles.count)
        }
        func area(_ code: String, _ roll: Int) -> Float {
            let (mesh, rolls) = PaintCode.cut(box, [0: code])
            return zip(mesh.triangles, rolls).reduce(0) { $0 + ($1.1 == roll ? mesh.area(of: $1.0) : 0) }
        }
        XCTAssertEqual(area("48083", 1), 12.5, accuracy: 0.01) // a quarter of the triangle
        XCTAssertEqual(area("48083", 2), 25, accuracy: 0.01)
        XCTAssertEqual(area("481", 1), 25, accuracy: 0.01) // half of it
        XCTAssertEqual(area("4802", 1), 12.5, accuracy: 0.01) // the corner between the two cut sides comes last
        XCTAssertEqual(area("0FC", 18), 50, accuracy: 0.01)
        XCTAssertEqual(area("443", 1), 0) // two of the four are missing, so the painting is left out
    }

    func testColorsOfTheStandard() throws {
        let part = ModelPart(name: "Model", mesh: box, colorName: "Red", hex: "#FF0000", paint: Paint(areas: (0..<12).map { $0 < 4 ? 1 : 0 }, rolls: [.init(colorName: "Red", hex: "#FF0000"), .init(colorName: "Black", hex: "#000000")]))
        let text = ModelPart(name: "Text", mesh: box.moved(by: SIMD3(20, 0, 0)), colorName: "Blue", hex: "#0000FF")
        for parts in [[part, text], [ModelPart(name: "Model", mesh: box, colorName: "Black", hex: "#000000"), text]] {
            let (mesh, colors) = try ThreeMF.load(ThreeMF.write(parts, title: "x"))
            XCTAssertEqual(areas(mesh, try XCTUnwrap(colors)), parts[0].paint == nil ? ["#000000": 600, "#0000FF": 600] : ["#FF0000": 400, "#000000": 200, "#0000FF": 600])
        }
        XCTAssertNil(try ThreeMF.load(ThreeMF.write([text], title: "x")).colors)
    }

    func testColorsReachThePrint() throws {
        let (mesh, colors) = try ThreeMF.load(project { [0: "paint_color='4'", 1: "paint_color='1C'"][$0] ?? "" })
        func roll(_ name: String, _ hex: String) -> Filament { Filament(brand: "", material: "PLA", color: name, hexes: [hex]) }
        let shelf = [roll("White", "#FFFFFF"), roll("Red", "#EE1111"), roll("Green", "#11DD11"), roll("Blue", "#1111EE")]
        var edit = ModelEdit(name: "Duck", mesh: mesh, colors: colors)
        XCTAssertTrue(edit.hasColors)
        edit.tipForward()
        let input = try ProjectInput(name: "Duck", parts: edit.parts(from: shelf, plain: shelf[0]))
        XCTAssertEqual(Set(input.rolls.map(\.colorName)), ["White", "Red", "Green", "Blue"])
        XCTAssertEqual(input.colors.filter { input.rolls[Int($0)].colorName == "Red" }.count, 10)
        XCTAssertEqual(try ProjectInput(name: "Plain", parts: ModelEdit(name: "Plain", mesh: box).parts(from: shelf, plain: shelf[1])).rolls.map(\.colorName), ["Red"])
    }

    func testFewerColorsAndRepainting() throws {
        let (mesh, file) = try ThreeMF.load(project { [0: "paint_color='4'", 1: "paint_color='4'", 2: "paint_color='1C'"][$0] ?? "" })
        let colors = try XCTUnwrap(file)
        var all = try XCTUnwrap(ColorAreas(colors, on: mesh, count: 10))
        XCTAssertEqual(all.colors.count, 4)
        XCTAssertEqual(all.colors.reduce(0) { $0 + $1.share }, 1, accuracy: 0.0001)
        let two = try XCTUnwrap(ColorAreas(colors, on: mesh, count: 2))
        XCTAssertEqual(Set(two.colors.map(\.hex)), ["#FF0000", "#00FF00"])
        XCTAssertEqual(Set(two.faces), [0, 1])
        // Both white triangles share an edge, so one tap changes both.
        let green = UInt8(all.colors.firstIndex { $0.hex == "#00FF00" }!), white = all.faces[0]
        XCTAssertTrue(all.repaint(patchAt: mesh.triangles[0], painted: white, as: green, on: mesh))
        XCTAssertEqual(all.faces[0], green)
        XCTAssertEqual(all.faces[1], green)
        XCTAssertFalse(all.faces.contains(white))
        XCTAssertEqual(all.faces.filter { $0 == green }.count, 14)
    }

    func testColorsStayAfterARepair() throws {
        let faces = box.triangles.map { t in (0..<3).allSatisfy { box.points[Int(t[$0])].x == 0 } ? "#000000" : "#FF0000" }
        var edit = ModelEdit(name: "Box", mesh: box, colors: FileColors(faces))
        XCTAssertTrue(edit.apply(.flatBase(4)))
        let after = try XCTUnwrap(edit.fileColors)
        XCTAssertEqual(after.faces.count, edit.original.triangles.count)
        // The new bottom may take either color. Every side keeps its own.
        let shape = edit.original, low = try XCTUnwrap(shape.bounds).low
        for (face, t) in zip(after.faces, shape.triangles) where !(0..<3).allSatisfy({ abs(shape.points[Int(t[$0])].z - low.z) < 0.001 }) {
            let isBlack = (0..<3).allSatisfy { abs(shape.points[Int(t[$0])].x - low.x) < 0.001 }
            XCTAssertEqual(after.hexes[Int(face)], isBlack ? "#000000" : "#FF0000")
        }
        edit.undoMend()
        XCTAssertEqual(edit.fileColors, FileColors(faces))
    }

    func testPlates() throws {
        let file = Zip.write([
            ("3D/3dmodel.model", Data("<model xmlns:p='u'><resources><object id='1'>\(xml(box))</object><object id='2'><components><component p:path='/3D/Objects/b.model' objectid='5'/></components></object></resources><build><item objectid='1'/><item objectid='1' transform='1 0 0 0 1 0 0 0 1 300 0 0'/><item objectid='2'/></build></model>".utf8)),
            // Broken on purpose: a plate without it must still open.
            ("3D/Objects/b.model", Data("<model".utf8)),
            ("Metadata/model_settings.config", Data("<config><object id='1'><metadata key='extruder' value='1'/></object><plate><metadata key='plater_id' value='1'/><metadata key='plater_name' value=''/><model_instance><metadata key='object_id' value='1'/><metadata key='instance_id' value='0'/><metadata key='identify_id' value='9'/></model_instance></plate><plate><metadata key='plater_id' value='2'/><metadata key='plater_name' value='Hat'/><model_instance><metadata key='object_id' value='1'/><metadata key='instance_id' value='1'/></model_instance><model_instance><metadata key='object_id' value='2'/><metadata key='instance_id' value='0'/></model_instance></plate><plate><metadata key='plater_id' value='3'/></plate></config>".utf8)),
        ])
        XCTAssertEqual(try ThreeMF.plates(in: file).map(\.name), ["Plate 1", "Plate 2: Hat"])
        XCTAssertEqual(try ThreeMF.load(file, plate: 1).mesh.bounds?.high.x, 10)
        XCTAssertThrowsError(try ThreeMF.load(file, plate: 2))
        XCTAssertThrowsError(try ThreeMF.load(file))
        XCTAssertTrue(try ThreeMF.plates(in: project()).isEmpty)
    }

    func testManyShades() {
        XCTAssertNil(FileColors(["#112233", "#112233"]))
        let shades = (0..<1000).map { String(format: "#%06X", $0 * 16_000) }
        XCTAssertLessThanOrEqual(FileColors(shades)?.hexes.count ?? 999, 216)
    }
}
