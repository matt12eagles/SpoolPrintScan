import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum ThreeMF {
    // MARK: Writing

    /// One object made of all parts, using the colors of the 3MF standard. A part with areas in several colors names the color of each triangle.
    public static func write(_ parts: [ModelPart], title: String) -> Data {
        // Bambu Studio asks for a filament per color here, so each roll is listed once.
        var rolls: [Paint.Roll] = []
        for roll in parts.flatMap(\.rolls) where !rolls.contains(roll) { rolls.append(roll) }
        var model = """
        <?xml version="1.0" encoding="UTF-8"?>
        <model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" xmlns:m="http://schemas.microsoft.com/3dmanufacturing/material/2015/02">
        <metadata name="Title">\(escaped(title))</metadata>
        <resources>

        """
        // Only the first kind keeps the names of the colors, and only the second is read for single triangles by every Bambu Studio that reads colors.
        if parts.allSatisfy({ $0.paint == nil }) {
            model += "<basematerials id=\"1\">\n" + rolls.map { "<base name=\"\(escaped($0.colorName))\" displaycolor=\"\(color($0.hex))\"/>\n" }.joined() + "</basematerials>\n"
        } else {
            model += "<m:colorgroup id=\"1\">\n" + rolls.map { "<m:color color=\"\(color($0.hex))\"/>\n" }.joined() + "</m:colorgroup>\n"
        }
        for (index, part) in parts.enumerated() {
            let paint = part.paint?.joined, places = part.rolls.map { rolls.firstIndex(of: $0)! }
            let main = rolls.firstIndex(of: Paint.Roll(colorName: part.colorName, hex: part.hex)) ?? places[0]
            model += "<object id=\"\(index + 2)\" type=\"model\" name=\"\(escaped(part.name))\" pid=\"1\" pindex=\"\(main)\"><mesh><vertices>\n"
            for p in part.mesh.points { model += "<vertex x=\"\(p.x)\" y=\"\(p.y)\" z=\"\(p.z)\"/>\n" }
            model += "</vertices><triangles>\n"
            for (at, t) in part.mesh.triangles.enumerated() {
                let own = paint.map { places[Int($0.areas[at])] }.map { " pid=\"1\" p1=\"\($0)\" p2=\"\($0)\" p3=\"\($0)\"" } ?? ""
                model += "<triangle v1=\"\(t.x)\" v2=\"\(t.y)\" v3=\"\(t.z)\"\(own)/>\n"
            }
            model += "</triangles></mesh></object>\n"
        }
        let whole = parts.count + 2
        model += "<object id=\"\(whole)\" type=\"model\" name=\"\(escaped(title))\"><components>\n"
        for index in parts.indices { model += "<component objectid=\"\(index + 2)\"/>\n" }
        model += "</components></object>\n</resources>\n<build><item objectid=\"\(whole)\"/></build>\n</model>\n"
        return Zip.write([
            ("[Content_Types].xml", Data(#"<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>"#.utf8)),
            ("_rels/.rels", Data(#"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>"#.utf8)),
            ("3D/3dmodel.model", Data(model.utf8)),
        ])
    }

    private static func color(_ hex: String) -> String { "#" + hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")).prefix(6).uppercased() }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: Reading

    /// The shape of everything on the plate, as one mesh.
    public static func read(_ data: Data) throws -> Mesh { try load(data).mesh }

    /// The plates that have something on them, when a Bambu Studio project has several. Otherwise empty.
    public static func plates(in data: Data) throws -> [(number: Int, name: String)] {
        let used = try settings(in: data).plates.filter { !$0.objects.isEmpty }
        return used.count > 1 ? used.map { ($0.number, $0.name.isEmpty ? "Plate \($0.number)" : "Plate \($0.number): \($0.name)") } : []
    }

    private static func path(_ name: String) -> String { "/" + name.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }

    private static func settings(in data: Data) throws -> BambuSettings {
        let names = ["metadata/model_settings.config", "metadata/project_settings.config"]
        let files = try Zip.read(data) { names.contains($0.lowercased()) }
        let found = names.map { name in files.first { $0.key.lowercased() == name }?.value }
        return BambuSettings(model: found[0], project: found[1])
    }

    /// The shape of everything on the plate, as one mesh, and the colors when there are several: painted in Bambu Studio, set per part,
    /// or written the way of the 3MF standard. Bambu Studio keeps parts in separate files inside the 3MF.
    /// `plate` is a number from `plates(in:)`. Without it, everything in the file is loaded.
    public static func load(_ data: Data, plate: Int? = nil) throws -> (mesh: Mesh, colors: FileColors?) {
        let bambu = try settings(in: data)
        var models: [String: ModelReader] = [:]
        // Large projects keep each object in its own file, so only the needed ones are read.
        func model(_ path: String) throws -> ModelReader? {
            if let known = models[path] { return known }
            guard let content = try Zip.read(data, where: { Self.path($0) == path }).first?.value else { return nil }
            let reader = ModelReader()
            let parser = XMLParser(data: content)
            parser.delegate = reader
            guard parser.parse(), !reader.failed else { throw ModelFileError.unreadable }
            models[path] = reader
            return reader
        }
        var main = "/3D/3dmodel.model"
        if try model(main) == nil {
            var others: [String] = []
            _ = try Zip.read(data) { if $0.lowercased().hasSuffix(".model") { others.append(Self.path($0)) }; return false }
            guard let found = try others.first(where: { try model($0)?.items.isEmpty == false }) else { throw ModelFileError.unreadable }
            main = found
        }
        guard let root = try model(main) else { throw ModelFileError.unreadable }
        var items = root.items
        if let plate {
            guard let wanted = bambu.plates.first(where: { $0.number == plate }) else { throw ModelFileError.empty }
            // A copy of an object is told by how many came before it.
            var copies: [String: Int] = [:]
            items = items.filter { item in
                let copy = copies[item.object, default: 0]
                copies[item.object] = copy + 1
                return wanted.objects.contains(.init(object: item.object, copy: copy))
            }
        }
        var result = Mesh(), colors: [String] = []
        func add(_ item: ModelReader.Reference, in file: String, _ outer: [Transform], depth: Int, _ set: BambuSettings.Object?, roll: Int) throws {
            let file = item.path ?? file
            guard depth < 16, let object = try model(file)?.objects[item.object] else { throw ModelFileError.unreadable }
            let chain = [item.transform] + outer
            if !object.mesh.triangles.isEmpty {
                var mesh = object.mesh, own: [String]
                if bambu.hexes.isEmpty { own = object.colors.isEmpty ? Array(repeating: object.color ?? "#FFFFFF", count: mesh.triangles.count) : object.colors }
                else {
                    var rolls = Array(repeating: 0, count: mesh.triangles.count)
                    if !object.paint.isEmpty { (mesh, rolls) = PaintCode.cut(mesh, object.paint) }
                    own = rolls.map { bambu.hexes[min(max(1, $0 == 0 ? roll : $0), bambu.hexes.count) - 1] }
                }
                mesh = mesh.turned { point in chain.reduce(point) { $1.apply($0) } }
                if chain.filter(\.mirrors).count % 2 == 1 { mesh.triangles = mesh.triangles.map { SIMD3($0.x, $0.z, $0.y) } }
                result.append(mesh)
                colors += own
                guard result.triangles.count < 20_000_000 else { throw ModelFileError.tooLarge }
            }
            for part in object.components {
                let known = set?.parts[part.object]
                // Helpers that only change settings, block supports or cut holes don't print.
                if known?.isModel == false { continue }
                try add(part, in: file, chain, depth: depth + 1, nil, roll: known?.roll ?? roll)
            }
        }
        for item in items {
            let set = bambu.objects[item.object]
            try add(item, in: main, [], depth: 0, set, roll: set?.roll ?? 1)
        }
        guard !result.triangles.isEmpty else { throw ModelFileError.empty }
        return (result.scaled(by: root.unit), FileColors(colors))
    }

    struct Transform {
        /// Three rows for x, y and z, then the move.
        var rows: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1), .zero]

        init() {}
        init?(_ text: String) {
            let n = text.split(whereSeparator: \.isWhitespace).compactMap { Float($0) }
            guard n.count == 12, n.allSatisfy(\.isFinite) else { return nil }
            rows = (0..<4).map { SIMD3(n[$0 * 3], n[$0 * 3 + 1], n[$0 * 3 + 2]) }
        }

        func apply(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let xy: SIMD3<Float> = rows[0] * p.x + rows[1] * p.y
            return xy + rows[2] * p.z + rows[3]
        }

        var mirrors: Bool {
            let a = rows[0], b = rows[1], c = rows[2]
            let first: Float = a.x * (b.y * c.z - b.z * c.y)
            let second: Float = a.y * (b.z * c.x - b.x * c.z)
            let third: Float = a.z * (b.x * c.y - b.y * c.x)
            return first + second + third < 0
        }
    }

    private final class ModelReader: NSObject, XMLParserDelegate {
        struct Reference { var object: String; var path: String?; var transform: Transform }
        struct Object {
            var mesh = Mesh()
            var components: [Reference] = []
            /// Bambu Studio's painting, by triangle.
            var paint: [Int: String] = [:]
            /// The standard's color of the object, and one for each triangle once any has its own.
            var color: String?
            var colors: [String] = []
        }

        var objects: [String: Object] = [:]
        var items: [Reference] = []
        var unit: Float = 1
        var failed = false
        private var id = ""
        private var current = Object()
        /// The standard's lists of colors, by their ID.
        private var lists: [String: [String]] = [:]
        private var list = ""
        private var objectList: String?

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch element.split(separator: ":").last.map(String.init) ?? element {
            case "vertex":
                guard let x = attributes["x"].flatMap(Float.init), let y = attributes["y"].flatMap(Float.init), let z = attributes["z"].flatMap(Float.init), x.isFinite, y.isFinite, z.isFinite else { return stop(parser) }
                current.mesh.points.append(SIMD3(x, y, z))
            case "triangle":
                let count = UInt32(current.mesh.points.count)
                guard let a = attributes["v1"].flatMap(UInt32.init), let b = attributes["v2"].flatMap(UInt32.init), let c = attributes["v3"].flatMap(UInt32.init), max(a, b, c) < count else { return stop(parser) }
                current.mesh.triangles.append(SIMD3(a, b, c))
                if let code = attributes["paint_color"], !code.isEmpty { current.paint[current.mesh.triangles.count - 1] = code }
                let own = attributes["p1"].flatMap { color(attributes["pid"] ?? objectList, $0) }
                if own != nil || !current.colors.isEmpty {
                    let plain = current.color ?? "#FFFFFF"
                    while current.colors.count < current.mesh.triangles.count - 1 { current.colors.append(plain) }
                    current.colors.append(own ?? plain)
                }
            case "basematerials", "colorgroup":
                list = attributes["id"] ?? ""
                lists[list] = []
            case "base", "color":
                if let hex = attributes["displaycolor"] ?? attributes["color"] { lists[list]?.append(FileColors.hex(hex) ?? "#FFFFFF") }
            case "object":
                id = attributes["id"] ?? ""
                current = Object()
                objectList = attributes["pid"]
                current.color = color(objectList, attributes["pindex"] ?? "0")
            case "component": reference(attributes, parser).map { current.components.append($0) }
            case "item": reference(attributes, parser).map { items.append($0) }
            case "model":
                unit = ["micron": 0.001, "centimeter": 10, "inch": 25.4, "foot": 304.8, "meter": 1000][attributes["unit"] ?? ""] ?? 1
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if element.split(separator: ":").last == "object" { objects[id] = current }
        }

        private func color(_ list: String?, _ index: String) -> String? {
            guard let colors = list.flatMap({ lists[$0] }), let at = Int(index), colors.indices.contains(at) else { return nil }
            return colors[at]
        }

        private func reference(_ attributes: [String: String], _ parser: XMLParser) -> Reference? {
            guard let object = attributes["objectid"], let transform = attributes["transform"].map(Transform.init) ?? Transform() else { stop(parser); return nil }
            return Reference(object: object, path: attributes.first { $0.key.hasSuffix(":path") }?.value, transform: transform)
        }

        private func stop(_ parser: XMLParser) { failed = true; parser.abortParsing() }
    }
}
