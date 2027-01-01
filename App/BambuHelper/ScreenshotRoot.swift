#if DEBUG
import BambuEngine
import FilamentCore
import SwiftUI

/// Opens the screen named in START_SCREEN, so the automated build can photograph screens that need taps to reach.
struct ScreenshotRoot: View {
    @Environment(Store.self) private var store

    /// A rounded shape, so text has a curve to follow.
    private static var sample: ModelEdit {
        if var mesh = dinosaur { mesh.colors = []; return texted(ModelEdit(name: "Dinosaur", mesh: mesh)) }
        let rings = 24, sides = 48
        var shape = Mesh()
        for ring in 0...rings {
            let height = Float(ring) / Float(rings), radius = 14 + 12 * sin(height * .pi)
            for side in 0..<sides {
                let angle = Float(side) / Float(sides) * 2 * .pi
                shape.points.append(SIMD3(radius * cos(angle), radius * sin(angle), height * 60))
            }
        }
        for ring in 0..<rings {
            for side in 0..<sides {
                let a = UInt32(ring * sides + side), b = UInt32(ring * sides + (side + 1) % sides), up = UInt32(sides)
                shape.triangles += [SIMD3(a, b, b + up), SIMD3(a, b + up, a + up)]
            }
        }
        shape = shape.closingHoles()
        return texted(ModelEdit(name: "Sample", mesh: shape))
    }

    private static func texted(_ edit: ModelEdit) -> ModelEdit {
        var edit = edit
        edit.text = "Hello"
        edit.placement = ModelEdit.Placement(rawValue: ProcessInfo.processInfo.environment["START_SCREEN"] ?? "") ?? .base
        if edit.placement == .front { edit.textHeight = 5 }
        return edit
    }

    /// The model in SAMPLE_MODEL, as Art/sample.py writes it.
    private static let dinosaur: Mesh? = {
        guard let file = ProcessInfo.processInfo.environment["SAMPLE_MODEL"], let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
        var mesh = Mesh()
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ")
            if words[0] == "v" {
                let p = words[1...3].compactMap { Float($0) }, c = words[4...6].compactMap { UInt8($0) }
                mesh.points.append(SIMD3(p[0], p[1], p[2])); mesh.colors.append(SIMD3(c[0], c[1], c[2]))
            } else {
                let t = words[1...3].compactMap { UInt32($0) }
                mesh.triangles.append(SIMD3(t[0], t[1], t[2]))
            }
        }
        return mesh
    }()

    /// The scan in SAMPLE_SCAN, as the app saves improved and sharpened ones.
    private static let scan: Mesh? = ProcessInfo.processInfo.environment["SAMPLE_SCAN"].flatMap { try? Data(contentsOf: URL(filePath: $0)) }
        .flatMap { try? PropertyListDecoder().decode(BlendedScan.self, from: $0) }?.mesh

    /// What slicing the sample really gave, in seconds and grams, from SAMPLE_PRINT ("5520 31.4").
    private static var slice: SlicedPrint {
        let facts = (ProcessInfo.processInfo.environment["SAMPLE_PRINT"] ?? "").split(separator: " ").compactMap { Double($0) }
        return SlicedPrint(time: facts.count == 2 ? facts[0] : 5_520, grams: facts.count == 2 ? facts[1] : 31.4, layers: 300, needsSupports: false, warnings: [])
    }

    private static var dinosaurName: String { dinosaur == nil ? "Sample" : "Dinosaur" }

    private static var twoColors: [ModelPart] {
        if let dinosaur, let areas = ColorAreas(of: dinosaur, count: 3), let painted = areas.painted(dinosaur) {
            let known = [("Cyan", "#0086D6"), ("Yellow", "#F4EE2A"), ("Black", "#000000")]
            let rolls = areas.colors.map { found in
                let roll = known.min { ColorDistance.between($0.1, found.hex) < ColorDistance.between($1.1, found.hex) }!
                return Paint.Roll(colorName: roll.0, hex: roll.1)
            }
            return [ModelPart(name: "Dinosaur", mesh: painted.mesh, colorName: rolls[0].colorName, hex: rolls[0].hex, paint: Paint(areas: painted.areas, rolls: rolls))]
        }
        var top = sample.original
        for at in top.points.indices { top.points[at] = top.points[at] * 0.4 + SIMD3(0, 0, 58) }
        return [ModelPart(name: "Model", mesh: sample.original, colorName: "Black", hex: "#000000"), ModelPart(name: "Text", mesh: top, colorName: "Orange", hex: "#FF6A13")]
    }

    /// Stands in for a scan: rough, red with a white band.
    private static var painted: ModelEdit {
        if let scan { return ModelEdit(name: "Salt shaker", mesh: scan) }
        var mesh = sample.original
        for at in mesh.points.indices { mesh.points[at] *= at % 2 == 0 ? 1.02 : 0.98 }
        mesh.colors = mesh.points.map { (20...36).contains($0.z) ? SIMD3(255, 255, 255) : SIMD3(0xC1, 0x2E, 0x1F) }
        return ModelEdit(name: "Sample scan", mesh: mesh)
    }

    /// Stands in for a scan of a painted figure, with shade and specks.
    private static var colorful: ModelEdit {
        if let dinosaur { return ModelEdit(name: "Dinosaur", mesh: dinosaur) }
        var mesh = sample.original
        mesh.colors = mesh.points.enumerated().map { at, p in
            func near(_ q: SIMD3<Float>, _ reach: Float) -> Bool { ((p - q) * (p - q)).sum() < reach * reach }
            var color = p.z > 50 ? SIMD3<Float>(40, 90, 190) : SIMD3(235, 110, 20)
            if near(SIMD3(2, -26, 26), 14) { color = SIMD3(245, 225, 120) }
            if near(SIMD3(8, -20, 44), 4) { color = SIMD3(25, 22, 24) }
            if at % 61 == 0 { color = SIMD3(120, 120, 130) }
            return SIMD3<UInt8>(clamping: SIMD3<Int>(color * (0.75 + 0.25 * p.z / 60)))
        }
        return ModelEdit(name: "Sample figure", mesh: mesh)
    }

    /// Most of a level lap and the start of a higher one.
    private static var walked: ViewMap {
        var map = ViewMap()
        for degrees in 0..<250 { let a = Float(degrees) * .pi / 180; map.add(offset: SIMD3(sin(a), 0, cos(a))) }
        for degrees in 0..<90 { let a = Float(degrees) * .pi / 180; map.add(offset: SIMD3(sin(a), 0.5, cos(a))) }
        return map
    }

    private static var sampleScan: ScanLibrary.Scan {
        let folder = URL.temporaryDirectory.appending(path: "2026-01-01-12-00-00 Sample")
        try? FileManager.default.createDirectory(at: folder.appending(path: "Checkpoints"), withIntermediateDirectories: true)
        return ScanLibrary.Scan(folder: folder)
    }

    var body: some View {
        switch ProcessInfo.processInfo.environment["START_SCREEN"] {
        case "roll": NavigationStack { RollView(id: "bambu:10101") }
        case "mystery": NavigationStack { RollView(id: store.ledger.onTheWay.first { $0.filament.color.isEmpty }?.id ?? "") }
        case "addroll": AddRollView()
        case "addmailbox": AddMailboxView(provider: .gmail)
        case "search": NavigationStack { SearchView(subject: "dragon") }
        case "ideas": NavigationStack { IdeaListView() }
        case "searchkey": NavigationStack { SearchView() }
        case "addkey": ThingiverseKeyView {}
        case "thing": NavigationStack { ThingView(found: Thingiverse.sampleFound, match: PhotoMatch(look: Thingiverse.sampleFound.look, filaments: store.ledger.shelf.map(\.filament))) }
        case "idea": NavigationStack { IdeaView(match: Ideas.matches(for: store.ledger.shelf.map(\.filament))[0]) }
        case "almost": NavigationStack { IdeaView(match: Ideas.matches(for: store.ledger.shelf.map(\.filament)).first { !$0.missing.isEmpty }!) }
        case "edit", "top", "front": NavigationStack { EditView(edit: Self.sample) }
        case "turning": NavigationStack { EditView(edit: Self.sample, startsTurning: true) }
        case "scanned": NavigationStack { EditView(edit: Self.painted) }
        case "colors3": NavigationStack { EditView(edit: Self.colorful, sampleColors: 3) }
        case "colors6": NavigationStack { EditView(edit: Self.colorful, sampleColors: 6) }
        case "pieces":
            let edit = Self.colorful, areas = ColorAreas(of: edit.original, count: 4)!, painted = areas.painted(edit.original)!
            NavigationStack { PiecesView(name: "Sample figure", part: ModelPart(name: "Model", mesh: painted.mesh, colorName: "Orange", hex: "#FF6A13", paint: Paint(areas: painted.areas, rolls: areas.colors.enumerated().map { Paint.Roll(colorName: "Color \($0.offset + 1)", hex: $0.element.hex) })), detail: 60) }
        case "dent": NavigationStack { EditView(edit: Self.painted, sampleSpot: 2 * (12 * 48 + 34)) }
        case "round": NavigationStack { EditView(edit: Self.painted, sampleRepair: .makeRound) }
        case "weak": NavigationStack {
            EditView(edit: ModelEdit(name: "Sample scan", mesh: Self.sample.original, doubt: Self.sample.original.points.map { max(0, 1.5 - (($0 - SIMD3(-4, -26, 38)) * ($0 - SIMD3(-4, -26, 38))).sum().squareRoot() / 10) }), showsSampleDoubt: true)
        }
        case "dial": ViewDial(views: Self.walked).frame(width: 208, height: 208)
        case "printer": NavigationStack { PrintView(name: "Sample", parts: [ModelPart(name: "Model", mesh: Self.sample.original, colorName: "Cyan", hex: "#0086D6")]) }
        case "sendpetg": NavigationStack { SendView(name: "Sample", parts: Self.twoColors, material: .petg) }
        case "sentpetg": NavigationStack { SendView(name: "Dinosaur", parts: Self.twoColors, sender: PrintSender(stage: .sent(.init(file: "Dinosaur.gcode.3mf", print: Self.slice, material: .petg)))) }
        case "newscan": NavigationStack { EditView(edit: Self.painted, scan: Self.sampleScan) }
        case "send": NavigationStack { SendView(name: Self.dinosaurName, parts: Self.twoColors) }
        case "slicing": NavigationStack { SendView(name: "Sample", parts: Self.twoColors, sender: PrintSender(stage: .slicing(42, .petg, supports: true))) }
        case "sent": NavigationStack { SendView(name: "Dinosaur", parts: Self.twoColors, sender: PrintSender(stage: .sent(.init(file: "Dinosaur.gcode.3mf", print: Self.slice, addedSupports: true)))) }
        case "slicetest": SliceTestView(parts: Self.twoColors)
        case "addprinter": PrinterSetupView {}
        case "upload": NavigationStack { UploadView(model: UploadModel(name: "Sample shaker", size: SIMD3(52, 52, 60), colors: ["Cyan", "Jade White"], isScan: true, text: "Hello & co"), isOwn: true) }
        case "about": AboutView()
        case "phones": NavigationStack { PhonesView() }
        case "scan": ScanIntroView { _, _ in }
        case "addicloud": AddMailboxView(provider: .icloud)
        case "review": ReviewView(review: ScanReview(ledger: store.ledger, added: store.ledger.purchases, scanned: [], failures: []))
        default: RootView()
        }
    }
}

/// Really slices a model on the phone and shows how that went.
private struct SliceTestView: View {
    let parts: [ModelPart]
    @State private var result = "Slicing"

    var body: some View {
        Screen(title: "Slicing test") { Text(result) }
            .task {
                let file = URL.documentsDirectory.appending(path: "slicetest.gcode.3mf"), clock = ContinuousClock(), start = clock.now
                do {
                    let made = try await ProjectMaker.slice("Slicing test", parts, printer: "P1S", material: .petg, supports: true, to: file) { _ in }
                    let size = (try? Data(contentsOf: file).count) ?? 0
                    result = "Done in \((clock.now - start).formatted()): \(Int(made.time)) seconds, \(made.grams) grams, \(made.layers) layers, \(size) bytes"
                } catch { result = "Failed: \(error.localizedDescription)" }
                try? Data(result.utf8).write(to: .documentsDirectory.appending(path: "slicetest.txt"))
            }
    }
}

extension Thingiverse {
    /// Made-up models with drawn photos, only for the automated screenshots.
    static let sample: Thingiverse? = ["search", "thing"].contains(ProcessInfo.processInfo.environment["START_SCREEN"] ?? "") || ProcessInfo.processInfo.environment["START_TAB"] == "print" ? Thingiverse(key: "sample") { request in
        let url = request.url!, path = url.path()
        if url.host() == "photos.example", let index = Int(url.lastPathComponent) { return (drawing(index), 200) }
        if path.hasSuffix("/files") { return (Data(#"[{"id": 1, "name": "dragon_body.stl", "size": 8400000, "download_url": "https://photos.example/a"}, {"id": 2, "name": "dragon_wings.stl", "size": 2100000, "download_url": "https://photos.example/b"}]"#.utf8), 200) }
        if path.hasPrefix("/things") { return (Data(#"{"license": "Creative Commons - Attribution", "allows_derivatives": true}"#.utf8), 200) }
        let hits = pictures.indices.map { #"{"id": \#($0), "name": "Sample \#(path.hasPrefix("/search") ? "dragon" : "model") \#($0 + 1)", "creator": {"name": "samplemaker"}, "preview_image": "https://photos.example/\#($0)"}"# }
        guard path.hasPrefix("/search") else { return (Data("[\(hits.joined(separator: ","))]".utf8), 200) }
        return (Data(#"{"hits": [\#(hits.joined(separator: ","))]}"#.utf8), 200)
    } : nil

    static let sampleFound = FoundThing(thing: Thing(id: 0, name: "Sample dragon 1", maker: "samplemaker", page: URL(string: "https://www.thingiverse.com")!, photo: nil),
                                        photo: UIImage(data: drawing(0)), look: PhotoLook(colors: [PhotoColor(hex: "#C12E1F", share: 0.6), PhotoColor(hex: "#F7E6DE", share: 0.4)]))

    private static let pictures: [(body: UIColor, trim: UIColor, wall: UIColor)] = [
        (.init(red: 0.76, green: 0.18, blue: 0.12, alpha: 1), .white, .init(white: 0.8, alpha: 1)),
        (.init(red: 0, green: 0.68, blue: 0.26, alpha: 1), .black, .init(red: 0.8, green: 0.7, blue: 0.55, alpha: 1)),
        (.init(red: 0.93, green: 0, blue: 0.55, alpha: 1), .white, .init(white: 0.75, alpha: 1)),
        (.init(red: 0, green: 0.52, blue: 0.84, alpha: 1), .init(red: 0, green: 0.52, blue: 0.84, alpha: 1), .init(white: 0.9, alpha: 1)),
    ]

    private static func drawing(_ index: Int) -> Data {
        let picture = pictures[index % pictures.count], format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 640, height: 480), format: format).pngData { context in
            picture.wall.setFill(); context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
            picture.body.setFill(); UIBezierPath(ovalIn: CGRect(x: 170, y: 110, width: 300, height: 290)).fill()
            picture.trim.setFill(); UIBezierPath(ovalIn: CGRect(x: 250, y: 190, width: 150, height: 150)).fill()
        }
    }
}
#endif
