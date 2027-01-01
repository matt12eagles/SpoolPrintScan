import CoreGraphics
import ImageIO
import XCTest
@testable import BambuEngine

/// Models are built from small blocks: only the outer faces of the filled blocks are kept, so each part is a closed surface.
private struct Mesh {
    var points: [SIMD3<Float>] = [], triangles: [SIMD3<UInt32>] = [], colors: [UInt8] = []

    mutating func add(_ filled: Set<SIMD3<Int>>, cell: SIMD3<Float>, at origin: SIMD3<Float> = .zero, paint: (Int) -> UInt8 = { _ in 0 }) {
        var index: [SIMD3<Int>: UInt32] = [:], count = 0
        for block in filled.sorted(by: { ($0.z, $0.y, $0.x) < ($1.z, $1.y, $1.x) }) {
            for axis in 0..<3 { for side in 0...1 {
                var next = block; next[axis] += side * 2 - 1
                if filled.contains(next) { continue }
                let c = [(0, 0), (1, 0), (1, 1), (0, 1)].map { u, v -> UInt32 in
                    var p = block; p[axis] += side; p[(axis + 1) % 3] += u; p[(axis + 2) % 3] += v
                    if let i = index[p] { return i }
                    index[p] = UInt32(points.count)
                    points.append(SIMD3<Float>(p) * cell + origin)
                    return index[p]!
                }
                let q = side == 1 ? c : c.reversed()
                triangles += [SIMD3(q[0], q[1], q[2]), SIMD3(q[0], q[2], q[3])]
                colors += [paint(count), paint(count)]
                count += 1
            } }
        }
    }

    static func box(_ size: SIMD3<Float>, _ n: Int = 1, paint: (Int) -> UInt8 = { _ in 0 }) -> Mesh {
        var mesh = Mesh(), all = Set<SIMD3<Int>>()
        for x in 0..<n { for y in 0..<n { for z in 0..<n { all.insert(SIMD3(x, y, z)) } } }
        mesh.add(all, cell: size / Float(n), paint: paint)
        return mesh
    }
}

private let hello = ["#...#.####.#....#....####",
                     "#...#.#....#....#....#..#",
                     "#####.###..#....#....#..#",
                     "#...#.#....#....#....#..#",
                     "#...#.####.####.####.####"]

final class BambuEngineTests: XCTestCase {
    /// Set TEST_RUNNER_BAMBU_TEST_FOLDER for xcodebuild to keep the projects in a folder of the Mac, for slicing them there.
    private let folder = ProcessInfo.processInfo.environment["BAMBU_TEST_FOLDER"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory.appendingPathComponent("BambuEngineTests", isDirectory: true)

    @discardableResult
    private func save(_ mesh: Mesh, _ colors: [String], _ printer: String, _ nozzle: String = "0.4", material: BambuEngine.Material = .pla, supports: Bool = false, as name: String, pictures: BambuPictures = .init()) async throws -> (URL, [String]) {
        let url = folder.appendingPathComponent(name + ".3mf")
        let warnings = try await BambuEngine.saveProject(points: mesh.points, triangles: mesh.triangles, triangleColors: mesh.colors, colors: colors,
                                                         printer: printer, nozzle: nozzle, material: material, supports: supports, name: name, pictures: pictures, to: url)
        return (url, warnings)
    }

    private func failure(_ mesh: Mesh, _ colors: [String], _ printer: String, pictures: BambuPictures = .init(), line: UInt = #line) async -> BambuEngineError? {
        let name = "fails-\(line)"
        do { try await save(mesh, colors, printer, as: name, pictures: pictures); XCTFail("saved", line: line) }
        catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + ".3mf").path), "left a file behind", line: line)
            return error as? BambuEngineError
        }
        return nil
    }

    /// Reads one file out of a 3MF without the engine.
    private func entry(_ name: String, in url: URL) throws -> Data? {
        let d = [UInt8](try Data(contentsOf: url))
        func n(_ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(d[at + $1]) << (8 * $1) } }
        let end = try XCTUnwrap(stride(from: d.count - 22, through: 0, by: -1).first { n($0, 4) == 0x06054b50 })
        var at = n(end + 16, 4)
        while n(at, 4) == 0x02014b50 {
            let size = n(at + 20, 4), length = n(at + 28, 2), local = n(at + 42, 4)
            if String(decoding: d[(at + 46)..<(at + 46 + length)], as: UTF8.self) == name {
                let start = local + 30 + n(local + 26, 2) + n(local + 28, 2), raw = Data(d[start..<(start + size)])
                return n(at + 10, 2) == 0 ? raw : try (raw as NSData).decompressed(using: .zlib) as Data
            }
            at += 46 + length + n(at + 30, 2) + n(at + 32, 2)
        }
        return nil
    }

    private func settings(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(entry("Metadata/project_settings.config", in: url))) as? [String: Any])
    }

    private func paint(_ url: URL) throws -> [String] {
        let xml = String(decoding: try XCTUnwrap(entry("3D/Objects/object_1.model", in: url)), as: UTF8.self)
        return xml.components(separatedBy: "<triangle ").dropFirst().map {
            let parts = $0.prefix { $0 != ">" }.components(separatedBy: "paint_color=\"")
            return parts.count == 2 ? parts[1].components(separatedBy: "\"")[0] : ""
        }
    }

    /// Red above, blue below.
    private func png(_ size: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: size, height: size / 2))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: size / 2, width: size, height: size / 2))
        let data = NSMutableData(), out = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(out, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(out))
        return data as Data
    }

    private func pixel(_ png: Data, x: Int, y: Int) throws -> [UInt8] {
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil)), 0, nil))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return bytes
    }

    func testOneColorCube() async throws {
        let (url, warnings) = try await save(.box([20, 20, 20]), ["#00AE42"], "P1S", as: "cube")
        XCTAssertEqual(warnings, [])
        let s = try settings(url)
        XCTAssertEqual(s["printer_settings_id"] as? String, "Bambu Lab P1S 0.4 nozzle")
        XCTAssertEqual(s["filament_colour"] as? [String], ["#00AE42"])
        XCTAssertEqual(try paint(url), Array(repeating: "", count: 12))
    }

    /// The sizes, times and plate were checked against Bambu Studio's own command line on December 25, 2026.
    func testSlicing() async throws {
        let mesh = mushroom { UInt8($0 % 2) }, url = folder.appendingPathComponent("sliced.gcode.3mf")
        func slice(_ supports: Bool) async throws -> SlicedPrint {
            try await BambuEngine.slice(points: mesh.points, triangles: mesh.triangles, triangleColors: mesh.colors, colors: ["#FFFFFF", "#000000"], printer: "P1S", supports: supports, name: "mushroom", to: url)
        }
        let without = try await slice(false)
        XCTAssertTrue(without.needsSupports)
        let with = try await slice(true)
        XCTAssertFalse(with.needsSupports)
        XCTAssertGreaterThan(with.grams, without.grams)
        XCTAssertGreaterThan(with.time, 600)
        let code = String(decoding: try XCTUnwrap(entry("Metadata/plate_1.gcode", in: url)), as: UTF8.self)
        XCTAssertTrue(code.contains("; printer_model = Bambu Lab P1S\n"))
        XCTAssertTrue(code.contains("; curr_bed_type = Textured PEI Plate\n"))
        XCTAssertTrue(code.contains("M190 S55"))
        XCTAssertTrue(code.contains("; FEATURE: Prime tower"), "Two colors need a purge tower")
        let info = String(decoding: try XCTUnwrap(entry("Metadata/slice_info.config", in: url)), as: UTF8.self)
        XCTAssertTrue(info.contains("tray_info_idx=\"GFA00\" type=\"PLA\" color=\"#FFFFFF\""))
        for name in ["plate_1", "top_1", "pick_1"] { XCTAssertNotNil(try entry("Metadata/\(name).png", in: url)) }
    }

    func testSlicingPETG() async throws {
        let mesh = mushroom { UInt8($0 % 2) }, url = folder.appendingPathComponent("petg.gcode.3mf")
        func slice(_ material: BambuEngine.Material) async throws -> String {
            _ = try await BambuEngine.slice(points: mesh.points, triangles: mesh.triangles, triangleColors: mesh.colors, colors: ["#FFFFFF", "#000000"], printer: "P1S", material: material, supports: true, name: "mushroom", to: url)
            return String(decoding: try XCTUnwrap(entry("Metadata/plate_1.gcode", in: url)), as: UTF8.self)
        }
        let code = try await slice(.petg)
        XCTAssertTrue(code.contains("; curr_bed_type = Textured PEI Plate\n"))
        XCTAssertTrue(code.contains("; filament_settings_id = \"Generic PETG\";\"Generic PETG\"\n"))
        XCTAssertTrue(code.contains("M190 S70"))
        XCTAssertFalse(code.contains("M190 S55"))
        XCTAssertTrue(code.contains("S255"))
        let info = String(decoding: try XCTUnwrap(entry("Metadata/slice_info.config", in: url)), as: UTF8.self)
        XCTAssertTrue(info.contains("tray_info_idx=\"GFG99\" type=\"PETG\" color=\"#FFFFFF\""))
        let after = try await slice(.pla)
        XCTAssertTrue(after.contains("M190 S55"), "PETG doesn't stay on for the next print")
        XCTAssertFalse(after.contains("M190 S70"))
    }

    func testPETGForEveryPrinterAndNozzle() async throws {
        let mesh = Mesh.box([20, 20, 20]) { UInt8($0 % 3) }
        for printer in BambuEngine.printers { for nozzle in BambuEngine.nozzles {
            let (url, warnings) = try await save(mesh, ["#FFFFFF", "#000000", "#C12E1F"], printer, nozzle, material: .petg, as: "petg \(printer) \(nozzle)")
            let s = try settings(url), name = "\(printer) \(nozzle)"
            XCTAssertEqual(s["printer_settings_id"] as? String, "Bambu Lab \(name) nozzle")
            XCTAssertEqual(s["filament_type"] as? [String], ["PETG", "PETG", "PETG"], name)
            XCTAssertEqual(s["filament_ids"] as? [String], ["GFG99", "GFG99", "GFG99"], name)
            XCTAssertTrue(["70", "80"].contains((s["textured_plate_temp"] as? [String])?.first), name)
            XCTAssertEqual(warnings, [])
        } }
    }

    func testStoppingTheSlicer() async throws {
        let mesh = mushroom(cap: 18), url = folder.appendingPathComponent("stopped.gcode.3mf")
        let task = Task { try await BambuEngine.slice(points: mesh.points, triangles: mesh.triangles, triangleColors: mesh.colors, colors: ["#FFFFFF"], printer: "P1S", supports: true, to: url) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        do { _ = try await task.value; XCTFail("Not stopped") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testPaintedModelWithPictures() async throws {
        let colors = ["#E16E0E", "#B68D72", "#5B241D", "#AE3133", "#E6C30F"], codes = ["4", "8", "0C", "1C", "2C"]
        let mesh = Mesh.box([60, 40, 50], 30) { UInt8($0 / 7 % 5) }, picture = try png(512)
        let (url, warnings) = try await save(mesh, colors, "H2C", as: "painted", pictures: .init(plate: picture, plateWithoutLight: picture, top: picture, pick: picture))
        XCTAssertEqual(warnings, [])
        let s = try settings(url)
        XCTAssertEqual(s["filament_colour"] as? [String], colors)
        XCTAssertEqual(s["extruder_nozzle_stats"] as? [String], ["Standard#1", "Standard#6"])
        XCTAssertEqual((s["flush_volumes_matrix"] as? [String])?.count, 50)
        XCTAssertEqual(try paint(url), mesh.colors.map { codes[Int($0)] })
        for name in ["plate_1", "plate_1_small", "plate_no_light_1", "top_1", "pick_1"] {
            let saved = try XCTUnwrap(entry("Metadata/\(name).png", in: url), name)
            XCTAssertEqual(try pixel(saved, x: 5, y: 5), [255, 0, 0, 255], name)
            XCTAssertEqual(try pixel(saved, x: 5, y: 120), name == "plate_1_small" ? [0, 0, 255, 255] : [255, 0, 0, 255], name)
        }
        XCTAssertEqual(try pixel(XCTUnwrap(entry("Metadata/plate_1.png", in: url)), x: 5, y: 500), [0, 0, 255, 255])
    }

    func testEveryPrinterAndNozzle() async throws {
        let mesh = Mesh.box([20, 20, 20]) { UInt8($0 % 3) }
        for printer in BambuEngine.printers { for nozzle in BambuEngine.nozzles {
            let (url, warnings) = try await save(mesh, ["#FFFFFF", "#000000", "#C12E1F"], printer, nozzle, as: "all \(printer) \(nozzle)")
            XCTAssertEqual(try settings(url)["printer_settings_id"] as? String, "Bambu Lab \(printer) \(nozzle) nozzle")
            XCTAssertEqual(warnings, [])
        } }
    }

    /// Raised letters that reach 0.4 mm into the body, as closed surfaces of their own in the same mesh.
    func testRaisedText() async throws {
        var cells: [(Int, Int)] = []
        for (row, line) in hello.enumerated() { for (column, c) in line.enumerated() where c == "#" { cells.append((column, hello.count - 1 - row)) } }
        var top = Mesh.box([50, 24, 4])
        top.add(Set(cells.map { SIMD3($0.0, $0.1, 0) }), cell: [1.6, 1.6, 1.4], at: [5, 8, 3.6]) { _ in 1 }       // z 3.6 to 5.0
        var front = Mesh.box([50, 20, 24])
        front.add(Set(cells.map { SIMD3($0.0, 0, $0.1) }), cell: [1.6, 1.4, 1.6], at: [5, -1, 8]) { _ in 1 }       // y -1.0 to 0.4
        for (mesh, name) in [(top, "text on top"), (front, "text in front")] {
            let (url, warnings) = try await save(mesh, ["#FFFFFF", "#C12E1F"], "P1S", as: name)
            XCTAssertEqual(warnings, [])
            XCTAssertEqual(try paint(url), mesh.colors.map { $0 == 0 ? "4" : "8" })
        }
    }

    func testWrongPrinterName() async {
        let error = await failure(.box([20, 20, 20]), ["#FFFFFF"], "Z9")
        XCTAssertEqual(error, .unknownPrinter("There are no settings for a Bambu Lab Z9 with a 0.4 mm nozzle."))
    }

    func testTooBig() async {
        let error = await failure(.box([20, 20, 200]), ["#FFFFFF"], "A1 mini")
        XCTAssertEqual(error, .tooBig("This doesn't fit: the model is 20 x 20 x 200 mm, the printer has room for 180 x 180 x 180 mm."))
    }

    func testBadInput() async throws {
        let cube = Mesh.box([20, 20, 20])
        var short = cube; short.colors.removeLast()
        var missing = cube; missing.triangles[0].x = 99
        var number = cube; number.points[0].x = .nan
        var color = cube; color.colors[0] = 1
        for (mesh, colors) in [(short, ["#FFFFFF"]), (missing, ["#FFFFFF"]), (number, ["#FFFFFF"]), (color, ["#FFFFFF"]), (Mesh(), ["#FFFFFF"]), (cube, ["white"]), (cube, []),
                               (cube, Array(repeating: "#FFFFFF", count: 17))] {
            guard case .badInput(let text)? = await failure(mesh, colors, "P1S") else { XCTFail("wrong error"); continue }
            XCTAssertFalse(text.isEmpty)
        }
        guard case .badInput? = await failure(cube, ["#FFFFFF"], "P1S", pictures: .init(plate: Data("no picture".utf8))) else { return XCTFail("wrong error") }
        guard case .badInput? = await failure(cube, ["#FFFFFF"], "P1S", pictures: .init(top: try png(16))) else { return XCTFail("wrong error") }
    }

    func testWarnings() async throws {
        var open = Mesh.box([20, 20, 20]); open.triangles.removeLast(); open.colors.removeLast()
        let (_, warnings) = try await save(open, ["#FFFFFF", "#000000"], "P1S", as: "open")
        XCTAssertEqual(warnings, ["The model's surface isn't closed (3 open edges). Bambu Studio may offer to repair it.", "Color 2 (#000000) isn't used on the model."])
        let (_, full) = try await save(.box([175, 175, 20]) { UInt8($0 % 2) }, ["#FFFFFF", "#000000"], "A1 mini", as: "full plate")
        XCTAssertEqual(full, ["The model leaves little room for the purge tower. Check in Bambu Studio that they don't touch."])
    }

    func testCallsAtTheSameTime() async throws {
        let mesh = Mesh.box([20, 20, 20], 10) { UInt8($0 % 2) }
        try await withThrowingTaskGroup(of: URL.self) { group in
            for i in 0..<6 { group.addTask { try await self.save(mesh, ["#FFFFFF", "#000000"], BambuEngine.printers[i], as: "same time \(i)").0 } }
            for try await url in group { XCTAssertEqual(try paint(url).count, mesh.triangles.count) }
        }
    }

    func testReplacesAFileWithAnAccentInItsName() async throws {
        try await save(.box([20, 20, 20]), ["#FFFFFF"], "P1S", as: "été")
        let (url, _) = try await save(.box([20, 20, 20]), ["#000000"], "P1S", as: "été")
        XCTAssertEqual(try settings(url)["filament_colour"] as? [String], ["#000000"])
    }

    /// A narrow stem with a wide cap, so that most of the cap hangs in the air.
    private func mushroom(cap: Int = 6, stem: Int = 10, paint: (Int) -> UInt8 = { _ in 0 }) -> Mesh {
        var mesh = Mesh(), all = Set<SIMD3<Int>>()
        for z in 0...stem { for x in 0..<cap { for y in 0..<cap where z == stem || ((cap / 2 - 1)...(cap / 2)).contains(x) && ((cap / 2 - 1)...(cap / 2)).contains(y) { all.insert(SIMD3(x, y, z)) } } }
        mesh.add(all, cell: [10, 10, 4], paint: paint)
        return mesh
    }

    /// Where the middle of the model stands on the plate.
    private func place(_ url: URL) throws -> SIMD2<Double> {
        let xml = String(decoding: try XCTUnwrap(entry("3D/3dmodel.model", in: url)), as: UTF8.self)
        let item = try XCTUnwrap(xml.components(separatedBy: "<item ").last?.components(separatedBy: "transform=\"").last?.components(separatedBy: "\"").first)
        let n = item.split(separator: " ").compactMap { Double($0) }
        XCTAssertEqual(n.count, 12)
        return [n[9], n[10]]
    }

    func testSupportsDoNotStayOnForTheNextProject() async throws {
        for printer in ["P1S", "H2D"] {
            let mesh = mushroom { UInt8($0 % 2) }, colors = ["#FFFFFF", "#000000"]
            let before = try settings(await save(mesh, colors, printer, as: "supports before \(printer)").0)
            let on = try settings(await save(mesh, colors, printer, supports: true, as: "supports on \(printer)").0)
            let after = try settings(await save(mesh, colors, printer, as: "supports after \(printer)").0)
            XCTAssertEqual(before["enable_support"] as? String, "0")
            XCTAssertNil(before["different_settings_to_system"])
            XCTAssertEqual(on["enable_support"] as? String, "1")
            XCTAssertEqual(on["support_type"] as? String, "tree(auto)")
            // One entry for the print profile, one per filament, one for the printer. The profile's own type is tree(auto) already.
            XCTAssertEqual(on["different_settings_to_system"] as? [String], ["enable_support", "", "", ""])
            XCTAssertEqual(after as NSDictionary, before as NSDictionary)
            let changed = Set(on.keys).union(before.keys).filter { (on[$0] as? NSObject) != (before[$0] as? NSObject) }
            XCTAssertEqual(changed, ["enable_support", "different_settings_to_system"])
        }
    }

    func testSupportsForEveryPrinterAndNozzle() async throws {
        let mesh = Mesh.box([20, 20, 20])
        for printer in BambuEngine.printers { for nozzle in BambuEngine.nozzles {
            let (url, warnings) = try await save(mesh, ["#FFFFFF"], printer, nozzle, supports: true, as: "supports \(printer) \(nozzle)")
            let s = try settings(url)
            XCTAssertEqual(s["enable_support"] as? String, "1")
            XCTAssertEqual(s["support_type"] as? String, "tree(auto)")
            XCTAssertEqual(s["different_settings_to_system"] as? [String], ["enable_support", "", ""])
            XCTAssertEqual(warnings, [])
        } }
    }

    /// Supports stand up to a few centimeters outside a tall model, so it keeps 5 mm and a tenth of its height more from the purge tower.
    func testSupportsKeepAwayFromThePurgeTower() async throws {
        let mesh = mushroom(cap: 18) { UInt8($0 % 2) }, colors = ["#FFFFFF", "#000000"]   // 180 x 180 x 44 mm
        let (off, _) = try await save(mesh, colors, "P1S", as: "room off")
        let (on, warnings) = try await save(mesh, colors, "P1S", supports: true, as: "room on")
        XCTAssertEqual(warnings, [])
        for key in ["wipe_tower_x", "wipe_tower_y"] { XCTAssertEqual(try settings(on)[key] as? [String], try settings(off)[key] as? [String]) }
        let a = try place(off), b = try place(on)
        XCTAssertLessThan(a.y, 128)
        XCTAssertEqual(a.x, b.x, accuracy: 0.01)
        XCTAssertEqual(a.y - b.y, 9.4, accuracy: 0.01)
    }

    func testWarnsWhenSupportsHaveLittleRoom() async throws {
        let wide = mushroom(cap: 25)   // 250 mm on a plate of 256 mm
        let (_, off) = try await save(wide, ["#FFFFFF"], "P1S", as: "wide off")
        XCTAssertEqual(off, [])
        let (url, on) = try await save(wide, ["#FFFFFF"], "P1S", supports: true, as: "wide on")
        XCTAssertEqual(on, ["There is little room for supports around the model. Check in Bambu Studio that they stay on the plate."])
        XCTAssertEqual(try place(url), [128, 128])
        let tight = mushroom(cap: 20, stem: 20) { UInt8($0 % 2) }
        let (_, both) = try await save(tight, ["#FFFFFF", "#000000"], "P1S", supports: true, as: "tight on")
        XCTAssertEqual(both, ["There is little room for supports around the model. Check in Bambu Studio that they stay on the plate and don't touch the purge tower."])
        let (_, full) = try await save(.box([175, 175, 20]) { UInt8($0 % 2) }, ["#FFFFFF", "#000000"], "A1 mini", supports: true, as: "full plate supports")
        XCTAssertEqual(full, ["The model leaves little room for the purge tower. Check in Bambu Studio that they don't touch."])
    }
}
