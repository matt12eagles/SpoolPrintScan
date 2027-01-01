import Foundation

/// A model with the changes made to it. The original stays untouched, so every change can be undone.
public struct ModelEdit: Sendable {
    public enum Placement: String, CaseIterable, Sendable { case base, top, front }

    public var name: String
    /// The model, its maker and its license, when it came from Thingiverse. Those may not be uploaded to other model sites.
    public var credit: String?
    /// The maker's pictures of the model, to take colors from.
    public var photos: [URL] = []
    /// Resting on the plate, at its original size.
    public private(set) var original: Mesh
    private var rough: Mesh
    /// The shape before each mend, newest last.
    private var before: [Mesh] = []
    /// The colors that came with the file, for the triangles of `original`.
    public private(set) var fileColors: FileColors?
    private var colorsBefore: [FileColors?] = []
    /// The person painted the model, instead of it coming with colors.
    public private(set) var isPainted = false
    /// The model as it was before the latest mend, for comparing. Turning or smoothing the model clears it.
    public private(set) var lastShape: Mesh?
    /// From 0 to 3.
    public private(set) var smoothing = 0
    public var scale: Float = 1
    public var text = ""
    public var placement = Placement.base
    /// Letter height in millimeters.
    public var textHeight: Float = 8
    /// From -1, the left or bottom edge, to 1.
    public var textAcross: Float = 0
    public var textUp: Float = 0

    public static let raise: Float = 1.2
    static let baseThickness: Float = 3
    /// How far parts reach into each other, so they print as one piece.
    static let overlap: Float = 0.4

    /// How unsure each point of the model is, in millimeters, for a scan that was built several times.
    private var doubt: [Float] = []

    /// The model with its least certain areas in red. Nil when that isn't known, also after a repair that changes the points themselves.
    public func markingDoubt(on mesh: Mesh) -> Mesh? {
        guard !doubt.isEmpty, doubt.count == mesh.points.count else { return nil }
        // The most uncertain fifth, but nothing that the builds nearly agree on.
        let sorted = doubt.sorted(), start = max(0.25, sorted[sorted.count * 7 / 10]), full = max(start + 0.25, sorted[sorted.count * 9 / 10])
        var result = mesh
        result.colors = doubt.map { value in
            let share = min(1, max(0, (value - start) / (full - start)))
            let color = SIMD3<Float>(214, 220, 223) * (1 - share) + SIMD3<Float>(225, 40, 20) * share
            return SIMD3<UInt8>(clamping: SIMD3<Int>(color))
        }
        return result
    }
    public var knowsDoubt: Bool { !doubt.isEmpty && doubt.count == original.points.count }

    public init(name: String, mesh: Mesh, doubt: [Float] = [], colors: FileColors? = nil) {
        self.name = name
        fileColors = colors?.faces.count == mesh.triangles.count ? colors : nil
        self.doubt = doubt
        rough = mesh.onPlate()
        original = rough
        textHeight = min(20, max(4, (size.x / 6).rounded()))
    }

    /// The model has colors of its own, scanned or from its file.
    public var hasColors: Bool { !original.colors.isEmpty || fileColors != nil }

    /// The unchanged model in the rolls closest to its file's colors, or in one roll when it has none.
    public func parts(from rolls: [Filament], loaded: [Filament] = [], plain: Filament) -> [ModelPart] {
        var part = ModelPart(name: "Model", mesh: original, colorName: plain.color, hex: plain.hexes[0])
        if let fileColors, let areas = ColorAreas(fileColors, on: original, count: ColorAreas.most) {
            let found = areas.rolls(from: rolls, loaded: loaded).map { Paint.Roll(colorName: $0.filament.color, hex: $0.filament.hexes[0]) }
            if found.count == areas.colors.count, let first = found.first {
                part.colorName = first.colorName
                part.hex = first.hex
                part.paint = Paint(areas: areas.faces, rolls: found)
            }
        }
        return [part]
    }

    /// Width, depth and height in millimeters.
    public var size: SIMD3<Float> { (original.bounds?.size ?? .zero) * scale }

    public mutating func setWidth(_ millimeters: Float) {
        guard let width = original.bounds?.size.x, width > 0 else { return }
        scale = millimeters / width
    }

    /// Resizes the whole model so one side has its real length. `axis` is 0 for the width, 1 for the depth and 2 for the height.
    public mutating func setSize(axis: Int, _ millimeters: Float) {
        guard let now = original.bounds?.size[axis], now > 0, millimeters > 0, millimeters.isFinite else { return }
        scale = millimeters / now
    }

    /// Takes a moment for a large model.
    public mutating func smooth(_ level: Int) {
        smoothing = min(3, max(0, level))
        original = rough.smoothed(rounds: [0, 6, 20, 60][smoothing]).onPlate()
    }

    /// Mends a dent at one of the model's triangles. The radius is in millimeters at the current size.
    /// Returns how far the surface moved at most, in millimeters, or nil when that spot can't be mended.
    public mutating func mend(triangle: Int, radius: Float) -> Float? {
        guard let mended = rough.repaired(around: triangle, radius: radius / scale) else { return nil }
        let moved = zip(rough.points, mended.points).map { a, b in ((a - b) * (a - b)).sum() }.max() ?? 0
        replace(with: mended)
        return moved.squareRoot() * scale
    }

    /// `unmoved` is the new shape where the old one was, before it was set on the plate again. Colors are found by place.
    private mutating func replace(with shape: Mesh, before unmoved: Mesh? = nil) {
        before.append(rough)
        colorsBefore.append(fileColors)
        fileColors = fileColors?.moved(from: rough, to: unmoved ?? shape)
        lastShape = original
        if before.count > 10 { before.removeFirst(); colorsBefore.removeFirst() }
        rough = shape
        smooth(smoothing)
    }

    /// Gives the whole model new colors, one per triangle of `original`. Undone like a tap.
    public mutating func paint(with colors: FileColors) -> Bool {
        guard colors.faces.count == original.triangles.count, colors.hexes.count > 1, colors.faces.allSatisfy({ Int($0) < colors.hexes.count }) else { return false }
        before.append(rough)
        colorsBefore.append(fileColors)
        if before.count > 10 { before.removeFirst(); colorsBefore.removeFirst() }
        fileColors = colors
        lastShape = nil
        isPainted = true
        return true
    }

    /// Colors the model from a tap on one of its triangles, at a point given at the current size. `now` holds the colors it shows,
    /// one per triangle, or a single color for a plain model. Returns false when nothing changes or there would be too many colors.
    public mutating func paint(_ triangle: Int, at point: SIMD3<Float>, _ reach: PaintReach, hex: String, now: FileColors) -> Bool {
        guard original.triangles.indices.contains(triangle), scale > 0 else { return false }
        var hexes = now.hexes, faces = now.faces.count == original.triangles.count ? now.faces : [UInt8](repeating: 0, count: original.triangles.count)
        guard !hexes.isEmpty, hexes.contains(hex) || Set(faces).count < ColorAreas.most else { return false }
        var shown = original, start = triangle, place = SIMD3<Float>.zero, wanted = reach, nextRough = rough
        if case .spot(let radius) = reach {
            place = point / scale
            wanted = .spot(radius: radius / scale)
            let fine = original.refined(around: place, radius: radius / scale)
            if !fine.middles.isEmpty {
                shown = fine.mesh
                faces = fine.origin.map { faces[$0] }
                // The shape before smoothing gets the same cuts.
                for pair in fine.middles {
                    nextRough.points.append((nextRough.points[Int(pair.x)] + nextRough.points[Int(pair.y)]) / 2)
                    if !nextRough.colors.isEmpty { nextRough.colors.append(nextRough.colors[Int(pair.x)]) }
                }
                nextRough.triangles = shown.triangles
                // The piece of the tapped triangle that lies under the finger.
                func away(_ face: Int) -> Float {
                    let t = shown.triangles[face]
                    return FileColors.gap(place, shown.points[Int(t.x)], shown.points[Int(t.y)], shown.points[Int(t.z)])
                }
                start = fine.origin.indices.filter { fine.origin[$0] == triangle }.min { away($0) < away($1) } ?? triangle
            }
        }
        let area: UInt8
        if let known = hexes.firstIndex(of: hex) { area = UInt8(known) } else { area = UInt8(hexes.count); hexes.append(hex) }
        var changed = false
        for face in shown.reached(from: start, wanted, at: place) where faces[face] != area { faces[face] = area; changed = true }
        guard changed else { return false }
        // Colors that were painted over are dropped.
        let used = Set(faces).sorted(), order = Dictionary(uniqueKeysWithValues: used.enumerated().map { ($1, UInt8($0)) })
        before.append(rough)
        colorsBefore.append(fileColors)
        if before.count > 10 { before.removeFirst(); colorsBefore.removeFirst() }
        fileColors = FileColors(hexes: used.map { hexes[Int($0)] }, faces: faces.map { order[$0]! })
        rough = nextRough
        original = shown
        lastShape = nil
        isPainted = true
        return true
    }

    public enum Repair: Equatable, Sendable {
        /// Copies one side onto the other. The middle is from 0 to 1 across the model.
        case mirror(axis: Int, keepingLow: Bool, middle: Float)
        /// Cuts this many millimeters off the bottom, at the current size.
        case flatBase(Float)
        case fillHoles
        case makeRound
    }

    /// The area that touches the plate and how many millimeters to cut off for a good hold, both at the current size. Nil when the model stands well.
    public var baseCut: (touching: Float, cut: Float)? { original.scaled(by: scale).onPlate().baseCut() }

    /// Where the middle of the model is, from 0 to 1, going by its good side. Nil when no middle fits.
    public func middle(axis: Int, keepingLow: Bool) -> Float? { rough.middleLine(axis: axis, keepingLow: keepingLow) }

    public var hasHoles: Bool { !rough.isClosed }

    /// Returns false when the repair can't be done, and then changes nothing. `undoMend` takes it back.
    public mutating func apply(_ repair: Repair) -> Bool {
        let next: Mesh? = switch repair {
        case .mirror(let axis, let low, let middle): rough.mirrored(axis: axis, keepingLow: low, at: middle)
        case .flatBase(let height): rough.flatBase(cutting: height / scale)
        case .fillHoles: rough.closingHoles()
        case .makeRound: rough.madeRound()
        }
        guard let next, !next.triangles.isEmpty else { return false }
        replace(with: next.onPlate(), before: next)
        return true
    }

    public var canUndoMend: Bool { !before.isEmpty }

    public mutating func undoMend() {
        guard let last = before.popLast() else { return }
        fileColors = colorsBefore.popLast() ?? nil
        if fileColors == nil { isPainted = false }
        rough = last
        lastShape = nil
        smooth(smoothing)
    }

    public mutating func tipForward() { turn(Turn(axis: 0, degrees: 90)) }
    public mutating func spin() { turn(Turn(axis: 2, degrees: 90)) }

    /// How far the model is turned from the way it came.
    private var turned = Turn.none
    public var isTurned: Bool { !turned.isNone }

    /// Turns the model and sets it on the plate again.
    public mutating func turn(_ turn: Turn) {
        lastShape = nil
        original = original.turned(by: turn).onPlate()
        rough = rough.turned(by: turn).onPlate()
        before = before.map { $0.turned(by: turn).onPlate() }
        turned = turned.then(turn)
    }

    /// A finger is never exact, so a model that is almost flat lies down.
    public mutating func turnByHand(_ turn: Turn) {
        self.turn(turn)
        let rest = original.laying(SIMD3(0, 0, -1))
        if rest.degrees < 8 { self.turn(rest) }
    }

    /// Lays the model on the side with the most plate contact. A layer's height still counts as touching.
    public mutating func snapToPlate() { turn(original.steadiest(near: 0.2 / scale)) }

    /// The person turned it onto an edge or a few points, where it could fall over while printing.
    public var isTilted: Bool {
        guard isTurned else { return false }
        if original.laying(SIMD3(0, 0, -1)).degrees > 2 { return true }
        // Any shape can lean on three points, so it also needs some contact, unless no side has much more.
        let near = 0.2 / scale, contact = original.footing(after: .none, near: near).contact
        guard contact * scale * scale < 40 else { return false }
        return contact < original.footing(after: original.steadiest(near: near), near: near).contact / 2
    }

    /// Lays the side that faces this way on the plate.
    public mutating func layFlat(_ side: SIMD3<Float>) { turn(original.laying(side)) }

    /// The way it came.
    public mutating func turnBack() { turn(turned.back) }

    public struct Result: Sendable {
        public var model: Mesh
        public var base: Mesh?
        public var text: Mesh?
        /// Some of the letters have no model behind them.
        public var textOverhangs = false
    }

    /// Puts the pieces together. `letters` is the text as a solid lying flat, facing up, at any size.
    public func assembled(letters: Mesh?) -> Result {
        let model = original.scaled(by: scale)
        guard let letters, let raw = letters.bounds, raw.size.y > 0, raw.size.z > 0, let body = model.bounds else { return Result(model: model) }
        let factor = textHeight / raw.size.y
        let width = raw.size.x * factor

        /// The letters at `center`, reaching from `bottom` to `top`.
        func placed(_ center: SIMD2<Float>, _ bottom: Float, _ top: Float) -> Mesh {
            letters.turned { p in
                let q = p - raw.center
                return SIMD3(center.x + q.x * factor, center.y + q.y * factor, bottom + (p.z - raw.low.z) / raw.size.z * (top - bottom))
            }
        }

        if placement == .base {
            let margin: Float = 4, plate = Self.baseThickness
            let half = max(body.size.x, width) / 2 + margin
            let front = body.low.y - textHeight - margin * 2
            let base = Mesh.box(SIMD3(-half, front, 0), SIMD3(half, body.high.y + margin, plate))
            let text = placed(SIMD2(0, front + margin + textHeight / 2), plate - Self.overlap, plate + Self.raise)
            return Result(model: model.moved(by: SIMD3(0, 0, plate - Self.overlap)), base: base, text: text)
        }

        // Work with the chosen side facing up, then turn the letters back.
        let front = placement == .front
        let facing = front ? model.turned { SIMD3($0.x, $0.z, -$0.y) } : model
        let side = facing.bounds!
        let center = SIMD2(
            side.center.x + textAcross * max(0, side.size.x - width) / 2,
            side.center.y + textUp * max(0, side.size.y - textHeight) / 2
        )
        let surface = facing.surface(under: center, SIMD2(width, textHeight))
        let low = surface.low ?? side.high.z, high = surface.high ?? side.high.z
        var text = placed(center, max(low - Self.overlap, side.low.z), high + Self.raise)
        if front { text = text.turned { SIMD3($0.x, -$0.z, $0.y) } }
        return Result(model: model, text: text, textOverhangs: surface.misses)
    }
}

extension Mesh {
    /// The lowest and highest points of the upper surface inside a rectangle, sampled on a grid.
    func surface(under center: SIMD2<Float>, _ size: SIMD2<Float>) -> (low: Float?, high: Float?, misses: Bool) {
        let columns = 40, rows = 12
        var heights = [Float](repeating: -.infinity, count: columns * rows)
        let step = SIMD2(size.x / Float(columns), size.y / Float(rows))
        let corner = center - size / 2 + step / 2
        for t in triangles {
            let a = points[Int(t.x)], b = points[Int(t.y)], c = points[Int(t.z)]
            let area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)
            // Triangles facing down or seen edge-on are never the upper surface.
            guard area > 0 else { continue }
            func cells(_ low: Float, _ high: Float, _ start: Float, _ step: Float, _ count: Int) -> ClosedRange<Int>? {
                let first = max(0, ((low - start) / step).rounded(.up)), last = min(Float(count - 1), ((high - start) / step).rounded(.down))
                return first <= last ? Int(first)...Int(last) : nil
            }
            guard let across = cells(min(a.x, b.x, c.x), max(a.x, b.x, c.x), corner.x, step.x, columns),
                  let down = cells(min(a.y, b.y, c.y), max(a.y, b.y, c.y), corner.y, step.y, rows) else { continue }
            for row in down {
                for column in across {
                    let x = corner.x + Float(column) * step.x, y = corner.y + Float(row) * step.y
                    let v = ((x - a.x) * (c.y - a.y) - (c.x - a.x) * (y - a.y)) / area
                    let w = ((b.x - a.x) * (y - a.y) - (x - a.x) * (b.y - a.y)) / area
                    guard v >= 0, w >= 0, v + w <= 1 else { continue }
                    let z = a.z + v * (b.z - a.z) + w * (c.z - a.z)
                    heights[row * columns + column] = max(heights[row * columns + column], z)
                }
            }
        }
        let hits = heights.filter(\.isFinite)
        return (hits.min(), hits.max(), hits.count < heights.count)
    }
}
