import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// The colors that came with a model file: one per triangle.
public struct FileColors: Equatable, Sendable {
    public var hexes: [String]
    /// One entry per triangle: an index into `hexes`.
    public var faces: [UInt8]

    public init(hexes: [String], faces: [UInt8]) {
        self.hexes = hexes
        self.faces = faces
    }

    /// Nil when everything has the same color, or there are more colors than a model for printing would have.
    init?(_ faces: [String]) {
        var used = Set(faces)
        var names = faces
        if used.count > 64 {
            // Close shades become one.
            let rough = Dictionary(uniqueKeysWithValues: used.map { ($0, Self.rounded($0)) })
            names = faces.map { rough[$0]! }
            used = Set(names)
        }
        guard used.count > 1, used.count <= 255 else { return nil }
        hexes = used.sorted()
        let place = Dictionary(uniqueKeysWithValues: hexes.enumerated().map { ($1, UInt8($0)) })
        self.faces = names.map { place[$0]! }
    }

    /// "#RRGGBB" from the ways a file may write it. Nil for anything else.
    static func hex(_ text: String) -> String? {
        let digits = text.trimmingCharacters(in: .whitespaces).drop { $0 == "#" }
        guard digits.count == 6 || digits.count == 8, digits.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + digits.prefix(6).uppercased()
    }

    private static func rounded(_ hex: String) -> String {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0
        return "#" + [16, 8, 0].map { String(format: "%02X", ((value >> $0 & 255) + 25) / 51 * 51) }.joined()
    }

    /// The colors for a changed shape: each triangle takes the color of the old surface nearest to its middle.
    func moved(from old: Mesh, to new: Mesh) -> FileColors {
        if old.triangles == new.triangles { return self }
        guard let bounds = old.bounds, !old.triangles.isEmpty else { return self }
        let cells = 48, cell = max(bounds.size.max() / Float(cells), 1e-6)
        func place(_ p: SIMD3<Float>) -> SIMD3<Int> {
            let q = (p - bounds.low) / cell
            return SIMD3((0..<3).map { min(cells, max(0, Int(q[$0]))) })
        }
        var grid: [Int: [Int32]] = [:]
        func key(_ c: SIMD3<Int>) -> Int { (c.x * 64 + c.y) * 64 + c.z }
        for (index, t) in old.triangles.enumerated() {
            let a = old.points[Int(t.x)], b = old.points[Int(t.y)], c = old.points[Int(t.z)]
            let low = place(pointwiseMin(a, pointwiseMin(b, c))), high = place(pointwiseMax(a, pointwiseMax(b, c)))
            for x in low.x...high.x { for y in low.y...high.y { for z in low.z...high.z { grid[key(SIMD3(x, y, z)), default: []].append(Int32(index)) } } }
        }
        let result = new.triangles.map { t -> UInt8 in
            let middle = (new.points[Int(t.x)] + new.points[Int(t.y)] + new.points[Int(t.z)]) / 3, home = place(middle)
            var best = Float.infinity, face = 0
            for ring in 0...cells {
                // Everything closer than this was in the rings before.
                let safe = Float(ring - 1) * cell
                if ring > 0, best <= max(0, safe) * max(0, safe) { break }
                for x in max(0, home.x - ring)...min(cells, home.x + ring) {
                    for y in max(0, home.y - ring)...min(cells, home.y + ring) {
                        let edge = abs(x - home.x) == ring || abs(y - home.y) == ring
                        for z in edge ? Array(max(0, home.z - ring)...min(cells, home.z + ring)) : [home.z - ring, home.z + ring] where z >= 0 && z <= cells {
                            for index in grid[key(SIMD3(x, y, z))] ?? [] {
                                let o = old.triangles[Int(index)]
                                let far = Self.gap(middle, old.points[Int(o.x)], old.points[Int(o.y)], old.points[Int(o.z)])
                                if far < best { best = far; face = Int(index) }
                            }
                        }
                    }
                }
            }
            return faces[face]
        }
        return FileColors(hexes: hexes, faces: result)
    }

    /// The squared distance from a point to a triangle.
    static func gap(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float {
        func dot(_ u: SIMD3<Float>, _ v: SIMD3<Float>) -> Float { (u * v).sum() }
        func line(_ u: SIMD3<Float>, _ v: SIMD3<Float>) -> Float {
            let along = v - u, length = dot(along, along)
            let share = length > 0 ? min(1, max(0, dot(p - u, along) / length)) : 0
            let left = p - u - along * share
            return dot(left, left)
        }
        let u = b - a, v = c - a, w = p - a
        let uu = dot(u, u), uv = dot(u, v), vv = dot(v, v), wu = dot(w, u), wv = dot(w, v), whole = uu * vv - uv * uv
        if whole > 0 {
            let s = (vv * wu - uv * wv) / whole, t = (uu * wv - uv * wu) / whole
            if s >= 0, t >= 0, s + t <= 1 { let left = w - u * s - v * t; return dot(left, left) }
        }
        return min(line(a, b), line(b, c), line(c, a))
    }
}

/// Bambu Studio's color painting. A painted triangle carries a short code: the roll it prints in, or how it is cut into smaller
/// triangles with a code each. Written from the description in Bambu Studio's TriangleSelector.
enum PaintCode {
    /// The mesh cut along the painting, and the number of the roll for each triangle, 0 where nothing is painted.
    /// Neighbors of a cut triangle are cut at the same spots, so the surface stays closed.
    static func cut(_ mesh: Mesh, _ codes: [Int: String]) -> (mesh: Mesh, rolls: [Int]) {
        var result = Mesh(points: mesh.points), leaves: [(SIMD3<UInt32>, Int)] = [], cuts: [UInt64: UInt32] = [:]
        func key(_ a: UInt32, _ b: UInt32) -> UInt64 { UInt64(min(a, b)) << 32 | UInt64(max(a, b)) }
        func middle(_ a: UInt32, _ b: UInt32) -> UInt32 {
            if let id = cuts[key(a, b)] { return id }
            let id = UInt32(result.points.count)
            result.points.append((result.points[Int(a)] + result.points[Int(b)]) / 2)
            cuts[key(a, b)] = id
            return id
        }
        /// Returns false for a code that makes no sense.
        func read(_ t: SIMD3<UInt32>, _ code: inout ArraySlice<Int>, _ depth: Int) -> Bool {
            guard depth < 32, let first = code.popFirst() else { return false }
            let sides = first & 3, side = first >> 2
            guard sides > 0 else {
                guard side == 3 else { leaves.append((t, side)); return true }
                var roll = 3
                while let next = code.popFirst() {
                    roll += next
                    if next < 15 { leaves.append((t, roll)); return true }
                }
                return false
            }
            guard side < 3 else { return false }
            let a = t[side], b = t[(side + 1) % 3], c = t[(side + 2) % 3]
            var children: [SIMD3<UInt32>]
            switch sides {
            case 1:
                let m = middle(b, c)
                children = [SIMD3(a, b, m), SIMD3(m, c, a)]
            case 2:
                let m = middle(a, b), n = middle(c, a)
                children = [SIMD3(a, m, n), SIMD3(m, b, n), SIMD3(b, c, n)]
            default:
                let m = middle(a, b), n = middle(b, c), o = middle(c, a)
                children = [SIMD3(a, m, o), SIMD3(m, b, n), SIMD3(n, c, o), SIMD3(m, n, o)]
            }
            // The file lists them last to first.
            while let child = children.popLast() { guard read(child, &code, depth + 1) else { return false } }
            return true
        }
        for (index, t) in mesh.triangles.enumerated() {
            let start = leaves.count
            guard let text = codes[index] else { leaves.append((t, 0)); continue }
            var code = text.reversed().compactMap(\.hexDigitValue)[...]
            if code.count != text.count || !read(t, &code, 0) {
                leaves.removeSubrange(start...)
                leaves.append((t, 0))
            }
        }
        var rolls: [Int] = []
        func add(_ t: SIMD3<UInt32>, _ roll: Int) {
            for corner in 0..<3 {
                let a = t[corner], b = t[(corner + 1) % 3], c = t[(corner + 2) % 3]
                if let m = cuts[key(a, b)] { add(SIMD3(a, m, c), roll); add(SIMD3(m, b, c), roll); return }
            }
            result.triangles.append(t)
            rolls.append(roll)
        }
        for (t, roll) in leaves { add(t, roll) }
        return (result, rolls)
    }
}

/// What Bambu Studio notes next to the shapes: the color of each roll, and the roll each part prints in.
struct BambuSettings {
    struct Part { var roll: Int?; var isModel = true }
    struct Object { var roll: Int?; var parts: [String: Part] = [:] }
    struct Copy: Hashable { var object: String, copy: Int }
    struct Plate { var number: Int; var name = ""; var objects: Set<Copy> = [] }
    var objects: [String: Object] = [:]
    var plates: [Plate] = []
    /// Roll 1 comes first.
    var hexes: [String] = []

    init(model: Data?, project: Data?) {
        if let project, let all = try? JSONSerialization.jsonObject(with: project) as? [String: Any], let colors = all["filament_colour"] as? [String] {
            hexes = colors.map { FileColors.hex($0) ?? "#FFFFFF" }
        }
        guard let model else { return }
        let reader = Reader(), parser = XMLParser(data: model)
        parser.delegate = reader
        if parser.parse() { objects = reader.objects; plates = reader.plates }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var objects: [String: Object] = [:]
        var plates: [Plate] = []
        private var object: String?, part: String?
        private var onPlate = false, instance: (object: String?, copy: Int)?

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch element {
            case "object":
                object = attributes["id"]
                if let object { objects[object] = Object() }
            case "part":
                part = attributes["id"]
                if let object, let part { objects[object]?.parts[part] = Part(isModel: attributes["subtype"].map { $0 == "normal_part" } ?? true) }
            case "plate":
                onPlate = true
                plates.append(Plate(number: plates.count + 1))
            case "model_instance" where onPlate: instance = (nil, 0)
            case "metadata" where onPlate:
                let value = attributes["value"] ?? ""
                switch attributes["key"] {
                case "plater_id": if let number = Int(value) { plates[plates.count - 1].number = number }
                case "plater_name": plates[plates.count - 1].name = value
                case "object_id": instance?.object = value
                case "instance_id": instance?.copy = Int(value) ?? 0
                default: break
                }
            case "metadata" where attributes["key"] == "extruder":
                guard let object, let roll = attributes["value"].flatMap(Int.init), roll > 0 else { return }
                if let part { objects[object]?.parts[part]?.roll = roll } else { objects[object]?.roll = roll }
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            switch element {
            case "part": part = nil
            case "object": object = nil
            case "plate": onPlate = false
            case "model_instance":
                if let found = instance?.object, let copy = instance?.copy { plates[plates.count - 1].objects.insert(Copy(object: found, copy: copy)) }
                instance = nil
            default: break
            }
        }
    }
}
