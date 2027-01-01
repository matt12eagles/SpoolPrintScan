import FilamentCore
import SwiftUI

struct EditView: View {
    @State var edit: ModelEdit
    /// The scan this is the first model of. Its photos can still make a better one.
    var scan: ScanLibrary.Scan?
    @State private var improving: ScanLibrary.Scan?
    @State private var improved = false
    /// Marks a spot from the start, only for the automated screenshots.
    var sampleSpot: Int?
    var sampleRepair: ModelEdit.Repair?
    var showsSampleDoubt = false
    var startsTurning = false
    /// Starts by showing this many print colors.
    var sampleColors: Int?
    @Environment(Store.self) private var store
    @AppStorage("printer") private var printer = ""
    @State private var result: ModelEdit.Result?
    @State private var modelColor: Filament?
    @State private var textColor: Filament?
    @State private var showsScannedColors = true
    /// How many colors a scan prints in, and the parts of its surface that get them.
    @State private var colorCount = 0
    @State private var areas: ColorAreas?
    /// Goes up when the areas change.
    @State private var areaVersion = 0
    @State private var painted: Painted?
    @State private var cost: SwapCost?
    @State private var coloring = false
    /// The turns and the number of colors that `areas` was made for.
    @State private var foundFor: [Int] = []
    /// Rolls the person picked, by area.
    @State private var picks: [Int: Filament] = [:]
    @State private var openArea: Int?
    @State private var savedWishes = false
    /// A triangle of the painted model, in the patch the person tapped.
    @State private var patch: Int?
    /// The areas before each patch was given another color.
    @State private var areasBefore: [ColorAreas] = []
    /// Every tap on the model colors it.
    @State private var painting = false
    private enum Reach: String, CaseIterable { case surface = "Surface", spot = "Spot", piece = "Whole piece" }
    @State private var reach = Reach.surface
    @State private var bend: Float = 12
    @State private var spotSize: Float = 0
    @State private var brushRoll: Filament?
    @State private var paintNote: String?
    @State private var strokes = 0
    @State private var takesPhoto = false
    private struct Painted: Sendable { var mesh: Mesh, areas: [UInt8] }
    /// The model's shape is being worked out.
    @State private var smoothing = false
    @State private var mending = false
    @State private var mendSize: Float = 0
    @State private var mendNote: String?
    /// The triangle in the middle of the area to fix.
    @State private var spot: Int?
    @State private var showsBefore = false
    @State private var mends = 0
    @State private var measuring = false
    @State private var showsDoubt = false
    @State private var side = 2
    @State private var measured = ""
    private static let sides = ["Width", "Depth", "Height"]
    private var length: Float? {
        guard let value = Float(measured.replacingOccurrences(of: ",", with: ".")), value >= 1, value <= 1000 else { return nil }
        return value
    }

    /// Tools for the whole shape. One is open at a time.
    private enum Tool: String { case mirror, base, round, holes }
    @State private var tool: Tool?
    @State private var good = Side.left
    private enum Side: String, CaseIterable { case left, right, front, back }
    @State private var middle: Float = 0.5
    private var goodAxis: Int { good == .left || good == .right ? 0 : 1 }
    private var goodIsLow: Bool { good == .left || good == .front }
    @State private var cut: Float = 1
    @State private var hasHoles = false
    /// The model barely touches the plate, and this much off the bottom fixes it.
    @State private var baseCut: (touching: Float, cut: Float)?
    @State private var repairNote: String?
    @FocusState private var typing: Bool

    private static let basics = ["10101", "10100", "10200", "10603", "10400"].compactMap { ColorCatalog.bambu.entry(code: $0)?.filament }

    /// One entry per color on the shelf, or a few common ones while the shelf is empty.
    private var colors: [Filament] { Self.colors(on: store) }

    /// Only the ones in the printer, when the person asked for that.
    static func colors(on store: Store) -> [Filament] { store.usesLoadedOnly ? store.loadedPlain : allColors(on: store) }

    private static func allColors(on store: Store) -> [Filament] {
        let owned = store.ledger.shelf.map(\.filament)
        let all = (loaded(on: store) + owned.filter { $0.hexes.count == 1 }).reduce(into: [Filament]()) { all, next in if !all.contains(where: { $0.key == next.key }) { all.append(next) } }
        return all.isEmpty ? basics : all
    }

    /// The rolls of one color that are in the printer.
    static func loaded(on store: Store) -> [Filament] { store.loadedPlain }

    private var model: Filament { modelColor ?? areaRolls.first?.filament ?? colors[0] }
    /// Starts as the color that stands out most from the model.
    private var ink: Filament {
        textColor ?? colors.max { ColorDistance.between($0.hexes[0], model.hexes[0]) < ColorDistance.between($1.hexes[0], model.hexes[0]) }!
    }

    /// The roll for each area: the one picked, or the closest on the shelf.
    private var areaRolls: [(filament: Filament, isClose: Bool)] {
        guard let areas else { return [] }
        return areas.rolls(from: colors, loaded: Self.loaded(on: store)).enumerated().map { index, best in picks[index].map { ($0, true) } ?? best }
    }

    /// The model in the colors it prints in. A dent is fixed on the plain shape.
    private var parts: [ModelPart] {
        let rolls = areaRolls
        guard let painted, rolls.count > 1, var first = plainParts.first, painted.areas.allSatisfy({ Int($0) < rolls.count }) else { return plainParts }
        first.mesh = painted.mesh
        first.paint = Paint(areas: painted.areas, rolls: rolls.map { Paint.Roll(colorName: $0.filament.color, hex: $0.filament.hexes[0]) })
        return [first] + plainParts.dropFirst()
    }

    private var shownParts: [ModelPart] {
        if showsBefore { return partsBefore }
        // A base stays level, so it is left out until the turn is done.
        if turning { return Array((showsScannedColors ? plainParts : parts).prefix(1)) }
        if showsDoubt { return partsWithDoubt }
        return mending || showsScannedColors ? plainParts : parts
    }

    /// The picture shows the model in its print colors.
    private var showsPaint: Bool { !showsBefore && !showsDoubt && !mending && !showsScannedColors && !coloring && parts.first?.paint != nil }

    private var plainParts: [ModelPart] {
        guard let result else { return [] }
        var parts = [ModelPart(name: "Model", mesh: result.model, colorName: model.color, hex: model.hexes[0])]
        if let base = result.base { parts.append(ModelPart(name: "Base", mesh: base, colorName: model.color, hex: model.hexes[0])) }
        if let text = result.text { parts.append(ModelPart(name: "Text", mesh: text, colorName: ink.color, hex: ink.hexes[0])) }
        return parts
    }

    /// Everything that changes the shape. The shape is rebuilt a moment after the last change.
    private struct Shape: Equatable {
        var turns: Int, areas: Int, smoothing: Int, scale: Float, text: String, placement: ModelEdit.Placement, height: Float, across: Float, up: Float
    }
    @State private var turns = 0
    /// Taps lay a side flat, and the build plate shows.
    @State private var turning = false
    private enum Way: Int, CaseIterable { case spin = 2, forward = 0, sideways = 1 }
    @State private var way = Way.spin
    @State private var degrees: Float = 0
    /// The slider was let go, and the turned model is on its way.
    @State private var settling = false
    /// It stands on an edge or a point.
    @State private var tilted = false
    @State private var asksAboutTilt = false
    @State private var goesToPrint = false
    private var shape: Shape { Shape(turns: turns, areas: areaVersion, smoothing: edit.smoothing, scale: edit.scale, text: edit.text, placement: edit.placement, height: edit.textHeight, across: edit.textAcross, up: edit.textUp) }

    var body: some View {
        let size = edit.size
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let scan, scan.canImprove {
                    Panel {
                        Text("Does the scan look off?").font(.headline)
                        Text("Improve works on spikes, dents and missing sides by building the model again from your photos. It takes a while, and your changes here start over.").note()
                        Button("Improve") { improving = scan }.buttonStyle(WideButton(onPanel: true))
                    }
                }
                // A model that was just turned needs another side down, not a cut.
                if let baseCut, !turning, !tilted {
                    Panel {
                        Text("This could come loose while printing").font(.headline)
                        Text("The bottom is a little rounded, so only about \(Int(baseCut.touching.rounded())) mm² touches the plate. Cutting \(baseCut.cut.formatted(.number.precision(.fractionLength(1)))) mm off the bottom makes it stand flat.").note()
                        Button("Flatten the base") { repair(.flatBase(baseCut.cut), "The base is flat now.") }.buttonStyle(WideButton(filled: true)).disabled(smoothing)
                    }
                }
                if edit.original.colors.isEmpty { fromPhoto; tapToPaint }
                if edit.hasColors { RollSource(); printColors }
                Panel {
                    HStack {
                        Text("Width: \(Int(size.x.rounded())) mm").font(.headline)
                        Spacer()
                        Text("\(Int(size.y.rounded())) deep, \(Int(size.z.rounded())) tall").note()
                    }
                    Slider(value: Binding(get: { min(256, max(5, size.x)) }, set: { edit.setWidth($0.rounded()) }), in: 5...256) { Text("Width") }
                    if let room = Printer.room(of: printer) { if !Printer.fits(size, on: printer) { Text("Too large for the \(printer), which prints up to \(Int(room.x)) × \(Int(room.y)) × \(Int(room.z)) mm.").note() } }
                    else if max(size.x, size.y, size.z) > 256 { Text("Larger than the 256 mm that many Bambu Lab printers can print.").note() }
                    if measuring {
                        Text("Measure one side of the real object and type it in. The whole model is resized to match, which corrects a scan that is slightly too small or too large.").note()
                        Picker("Which side", selection: $side) { ForEach(0..<3, id: \.self) { Text(Self.sides[$0]).tag($0) } }.pickerStyle(.segmented)
                        HStack(spacing: 10) {
                            TextField("\(Self.sides[side]) in mm", text: $measured).keyboardType(.decimalPad).focused($typing)
                                .padding(12).background(Theme.background, in: RoundedRectangle(cornerRadius: 10))
                            Button("Set") {
                                guard let length else { return }
                                edit.setSize(axis: side, length)
                                typing = false
                                measuring = false
                                measured = ""
                            }.buttonStyle(WideButton(filled: true)).frame(width: 96).disabled(length == nil)
                        }
                    } else {
                        Button("Match a real measurement") { measuring = true }.buttonStyle(WideButton(onPanel: true))
                    }
                }
                turner
                Panel {
                    HStack {
                        Text("Smooth the surface").font(.headline)
                        Spacer()
                        if smoothing { ProgressView() }
                    }
                    Picker("Smooth the surface", selection: Binding(get: { edit.smoothing }, set: smooth)) {
                        Text("Off").tag(0)
                        Text("A little").tag(1)
                        Text("More").tag(2)
                        Text("Most").tag(3)
                    }.pickerStyle(.segmented).disabled(smoothing)
                    Text("Evens out a rough scan. It also softens small details and sharp edges.").note()
                    if edit.knowsDoubt {
                        Toggle("Show weak areas", isOn: $showsDoubt)
                        if showsDoubt { Text("Red is where the builds disagreed, so dents and mistakes are most likely there. Compare those spots with the real object, and fix them with Fix a dent.").note() }
                    }
                }
                Panel {
                    Toggle(isOn: Binding(get: { mending }, set: { mending = $0; if $0 { painting = false; turning = false } })) { Text("Fix a dent").font(.headline) }
                    if mending {
                        Text(mendNote ?? (spot == nil ? "Press on the middle of the dent in the picture and drag outward until the blue area covers it. To turn the model, drag beside it." : "The blue area will be reshaped to follow the curve around it. Drag again to change it.")).note()
                        if spot != nil { slider("\(Int(mendSize)) mm across", $mendSize, 4...widest, step: 1) }
                        Button("Fix") { fix() }.buttonStyle(WideButton(filled: true)).disabled(smoothing || spot == nil)
                    }
                }
                repairs
                Panel {
                    Text("Text").font(.headline)
                    TextField("Name or message", text: $edit.text).focused($typing).submitLabel(.done).padding(12).background(Theme.background, in: RoundedRectangle(cornerRadius: 10))
                    if !edit.text.trimmingCharacters(in: .whitespaces).isEmpty {
                        Picker("Where the text goes", selection: $edit.placement) {
                            Text("On a base").tag(ModelEdit.Placement.base)
                            Text("On top").tag(ModelEdit.Placement.top)
                            Text("In front").tag(ModelEdit.Placement.front)
                        }.pickerStyle(.segmented)
                        slider("Letter height: \(Int(edit.textHeight)) mm", $edit.textHeight, 4...40, step: 1)
                        if edit.placement != .base {
                            slider("Left and right", $edit.textAcross, -1...1, step: 0.05)
                            slider(edit.placement == .top ? "Front and back" : "Up and down", $edit.textUp, -1...1, step: 0.05)
                        }
                        if result?.textOverhangs == true { Text("Some letters hang over the edge. Make them smaller or put them on a base.").font(.subheadline.weight(.semibold)) }
                    }
                }
                if !edit.hasColors { if !painting { RollSource() }; swatches("Model color: \(model.color)", chosen: model) { modelColor = $0 } }
                if result?.text != nil { swatches("Text color: \(ink.color)", chosen: ink) { textColor = $0 } }
            }
            .padding(20)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            ModelPreview(parts: shownParts, showsScannedColors: showsScannedColors || mending || showsDoubt && edit.knowsDoubt,
                         spot: mending && !showsBefore ? spot.map { ModelPreview.Spot(triangle: $0, width: mendSize) } : nil,
                         picked: mending && !smoothing ? { picked in
                             showsBefore = false
                             mendNote = nil
                             spot = picked.triangle
                             if let width = picked.width { mendSize = min(widest, width) }
                         } : nil,
                         tapped: tapAction,
                         plate: mending || painting || showsBefore ? nil : Printer.room(of: printer).map { SIMD2($0.x, $0.y) } ?? SIMD2(256, 256),
                         turning: turning,
                         lean: turning ? ModelPreview.Lean(axis: way.rawValue, degrees: degrees) : nil,
                         turned: canTurn ? { turn in settling = true; change { $0.turnByHand(turn) } } : nil).frame(height: turning ? 360 : 260).background(Color(hex: "#D5DCDF"))
                .overlay { if result == nil { ProgressView() } }
                .overlay(alignment: .top) {
                    if let label = showsBefore ? "Before the fix" : mending && spot != nil ? "\(Int(mendSize)) mm across" : edit.lastShape != nil ? "After the fix" : nil {
                        Text(label).font(.headline).padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: Capsule()).padding(.top, 6)
                    }
                }
                .overlay(alignment: .bottom) {
                    if tilted, !settling, !mending, !painting {
                        HStack {
                            Text("Barely touches the plate").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44).background(.regularMaterial, in: Capsule())
                            Spacer()
                            pill("Snap to the plate") { snap() }.disabled(smoothing)
                        }.padding(10)
                    }
                    else if painting {
                        if edit.isPainted, edit.canUndoMend { HStack { Spacer(); pill("Undo") { undoStroke() }.disabled(smoothing) }.padding(10) }
                    }
                    else if showsPaint, let patch { patchBar(patch) }
                    else if showsPaint, !areasBefore.isEmpty { HStack { Spacer(); pill("Undo the last patch") { change(to: areasBefore.removeLast()) } }.padding(10) }
                    else if edit.canUndoMend {
                        HStack {
                            if edit.lastShape != nil { pill(showsBefore ? "Show after" : "Show before") { showsBefore.toggle() } }
                            Spacer()
                            pill("Undo the last fix") { mendNote = nil; repairNote = nil; spot = nil; showsBefore = false; if edit.isPainted { undoStroke() } else { reshape { $0.undoMend() } } }.disabled(smoothing)
                        }.padding(10)
                    }
                }
                .sensoryFeedback(.success, trigger: mends)
                .sensoryFeedback(.selection, trigger: strokes)
                .accessibilityLabel("Preview of \(edit.name)")
        }
        .safeAreaInset(edge: .bottom) {
            if !typing {
                Button("Get it to the printer") { if tilted { asksAboutTilt = true } else { goesToPrint = true } }.buttonStyle(WideButton(filled: true)).disabled(result == nil || coloring || settling || painted == nil && (areas?.colors.count ?? 0) > 1)
                    .padding(.horizontal, 20).padding(.vertical, 12).background(Theme.background)
            }
        }
        .navigationDestination(isPresented: $goesToPrint) { PrintView(name: edit.name, parts: parts, credit: edit.credit, isScan: !edit.original.colors.isEmpty, text: edit.text) }
        .confirmationDialog("This model barely touches the plate", isPresented: $asksAboutTilt, titleVisibility: .visible) {
            Button("Snap to the plate") { snap() }
            Button("Print it like this") { goesToPrint = true }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It stands on an edge or a few points, so it could come loose or need many supports.") }
        // The better model opens after the cover is gone, because that closes this page.
        .fullScreenCover(item: $improving, onDismiss: { if improved, let scan { store.openScan(scan, improved: true) } }) { scan in
            ImproveView(scan: scan) { improved = $0; improving = nil }
        }
        .onAppear { if let sampleSpot { mending = true; spot = sampleSpot } }
        .onAppear { if startsTurning { turning = true } }
        .onAppear { if showsSampleDoubt { showsDoubt = true } }
        .onAppear { if let sampleRepair { repair(sampleRepair, "The model is round now.") } }
        .onChange(of: store.usesLoadedOnly) { _, only in
            guard only else { return }
            // Colors picked earlier that aren't in the printer make way for ones that are.
            let keys = Set(store.loadedPlain.map(\.key))
            picks = picks.filter { keys.contains($0.value.key) }
            if let color = modelColor, !keys.contains(color.key) { modelColor = nil }
            if let color = brushRoll, !keys.contains(color.key) { brushRoll = nil }
            if let color = textColor, !keys.contains(color.key) { textColor = nil }
        }
        .onAppear { if mendSize == 0 { mendSize = max(4, (max(edit.size.x, edit.size.y) * 0.3).rounded()) } }
        .background(Theme.background)
        .foregroundStyle(Theme.ink)
        .navigationTitle(edit.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if edit.fileColors != nil { showsScannedColors = false } }
        .onAppear { if sampleColors != nil { showsScannedColors = false; openArea = 1 } }
        .onChange(of: areaVersion) { if sampleColors == 6, areaVersion == 1 { Task { try? await Task.sleep(for: .seconds(1)); patch = 0 } } }
        .task { await store.refreshRolls() }
        .task(id: [turns, colorCount]) { await findAreas() }
        .task(id: CostInput(version: areaVersion, triangles: painted?.mesh.triangles.count ?? 0, scale: edit.scale, rolls: parts.flatMap(\.rolls))) {
            // After the resized model is ready.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let parts = parts
            cost = await Task.detached(priority: .utility) { SwapCost(parts) }.value
        }
        .task(id: shape) {
            if result != nil { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let edit = edit, areas = areas
            let (next, colored, tips) = await Task.detached(priority: .userInitiated) { () -> (ModelEdit.Result, Painted?, Bool) in
                let text = edit.text.trimmingCharacters(in: .whitespaces)
                let next = edit.assembled(letters: text.isEmpty ? nil : TextMesh.make(text))
                return (next, Self.paint(next.model, with: areas), edit.isTilted)
            }.value
            if !Task.isCancelled { result = next; painted = colored; tilted = tips; if settling, !smoothing { settling = false; degrees = 0 } }
        }
    }

    private func pill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44).background(.regularMaterial, in: Capsule())
    }

    private static func time(_ hours: Double) -> String {
        if hours < 1.5 { return "\(max(5, Int((hours * 12).rounded()) * 5)) minutes" }
        return hours < 36 ? "\(Int(hours.rounded())) hours" : "\((hours / 24).formatted(.number.precision(.fractionLength(0...1)))) days"
    }

    /// The rolls and areas that decide how often the printer swaps.
    private struct CostInput: Equatable { var version: Int, triangles: Int, scale: Float, rolls: [Paint.Roll] }

    /// Nil for one color, or while the areas belong to another shape.
    nonisolated private static func paint(_ model: Mesh?, with areas: ColorAreas?) -> Painted? {
        guard let model, let areas, areas.colors.count > 1 else { return nil }
        return areas.painted(model).map { Painted(mesh: $0.mesh, areas: $0.areas) }
    }

    /// Sorts the model's colors into areas, away from the main thread.
    private func findAreas() async {
        let mesh = edit.original, scale = edit.scale, file = edit.fileColors
        // Every color was undone.
        guard edit.hasColors else { areas = nil; painted = nil; colorCount = 0; foundFor = []; coloring = false; return }
        guard foundFor != [turns, colorCount] else { coloring = false; return }
        coloring = true
        // Waits for the last of several quick taps.
        if areas != nil { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return }
        let wanted = colorCount > 0 ? colorCount : sampleColors
        let model = result?.model
        let (count, found, colored) = await Task.detached(priority: .userInitiated) { () -> (Int, ColorAreas?, Painted?) in
            if let file {
                let found = ColorAreas(file, on: mesh, count: wanted ?? ColorAreas.most)
                return (wanted ?? found?.colors.count ?? 1, found, Self.paint(model, with: found))
            }
            let count = wanted ?? ColorAreas.suggestedCount(for: mesh)
            let found = ColorAreas(of: mesh, count: count, smallest: 8 / (scale * scale))
            return (count, found, Self.paint(model, with: found))
        }.value
        guard !Task.isCancelled else { return }
        // A picked roll stays with its area only while the areas stay the same.
        if found?.colors != areas?.colors { picks = [:]; savedWishes = false; if sampleColors == nil { openArea = nil } }
        areas = found
        painted = colored
        patch = nil
        areasBefore = []
        areaVersion += 1
        colorCount = count
        foundFor = [turns, count]
        coloring = false
    }

    /// What a tap on the model does.
    private var tapAction: ((Int, SIMD3<Float>) -> Void)? {
        if turning { return canTurn ? { lay($0, at: $1) } : nil }
        if painting { return canPaint ? { stroke($0, at: $1) } : nil }
        return showsPaint ? { triangle, _ in patch = triangle } : nil
    }

    // MARK: Turning

    private var turner: some View {
        Panel {
            Toggle(isOn: $turning) { Text("Turn and lay flat").font(.headline) }
            Text(turning ? "Drag the model to turn it any way. Tap a side to lay that side on the plate. Drag beside the model to look around." : "Turn the model any way with your finger, or tap a side to lay it on the build plate.").note()
            if turning {
                Button("Snap to the plate") { snap() }.buttonStyle(WideButton(filled: true)).disabled(!canTurn)
                Text("Finds the side with the most plate contact, so it holds better and needs fewer supports.").note()
                if edit.isTurned { Button("Back to how it was") { change { $0.turnBack() } }.buttonStyle(WideButton(onPanel: true)).disabled(!canTurn) }
                DisclosureGroup("Turn by an exact angle") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Which way to turn", selection: $way) {
                            Text("Spin").tag(Way.spin)
                            Text("Forward").tag(Way.forward)
                            Text("Sideways").tag(Way.sideways)
                        }.pickerStyle(.segmented)
                        Text("\(Int(degrees))°").font(.subheadline.weight(.medium)).monospacedDigit()
                        Slider(value: $degrees, in: -180...180, step: 5) { Text("Degrees") } onEditingChanged: { dragging in if !dragging { turnBySlider() } }
                    }.disabled(!canTurn).padding(.top, 10)
                }.font(.subheadline.weight(.medium))
            } else {
                HStack {
                    Button("Tip over") { change { $0.tipForward() } }.buttonStyle(WideButton(onPanel: true)).disabled(smoothing)
                    Button("Turn") { change { $0.spin() } }.buttonStyle(WideButton(onPanel: true)).disabled(smoothing)
                }
            }
        }
        .onChange(of: turning) { _, on in
            degrees = 0
            settling = false
            guard on else { return }
            mending = false; painting = false; patch = nil; showsBefore = false; showsDoubt = false
        }
    }

    private func change(_ turn: @escaping @Sendable (inout ModelEdit) -> Void) {
        forgetSpot()
        reshape(turn)
    }

    private var canTurn: Bool { turning && !smoothing && !settling && result != nil }

    private func snap() {
        settling = true
        strokes += 1
        change { $0.snapToPlate() }
    }

    private func turnBySlider() {
        guard degrees != 0, canTurn else { degrees = 0; return }
        settling = true
        let turn = Turn(axis: way.rawValue, degrees: degrees)
        change { $0.turn(turn) }
    }

    /// The slider's angle is not part of the model yet, but it is always back at 0 when a tap counts.
    private func lay(_ triangle: Int, at place: SIMD3<Float>) {
        guard let mesh = shownParts.first?.mesh, let side = mesh.facing(triangle, near: place) else { return }
        change { $0.layFlat(side) }
        strokes += 1
    }

    // MARK: Tap to paint

    private var ready: Bool { result != nil && !smoothing && !coloring }
    private var canPaint: Bool { ready && !showsBefore && !showsDoubt }
    /// Starts as the color that stands out most from the model.
    private var brush: Filament {
        brushRoll ?? colors.max { ColorDistance.between($0.hexes[0], model.hexes[0]) < ColorDistance.between($1.hexes[0], model.hexes[0]) }!
    }

    private var fromPhoto: some View {
        Panel {
            Text("Color it from a photo").font(.headline)
            Text(edit.photos.isEmpty ? "Choose a picture of the finished model, and the app puts its colors on this one." : "The app takes the colors from one of the maker’s photos and puts them on the model.").note()
            Button("Choose a photo") { painting = false; mending = false; takesPhoto = true }.buttonStyle(WideButton(filled: !edit.hasColors, onPanel: edit.hasColors)).disabled(!ready)
        }
        .sheet(isPresented: $takesPhoto) {
            PhotoColorView(name: edit.name, mesh: edit.original, photos: edit.photos) { colors in
                showsScannedColors = false; showsBefore = false; showsDoubt = false
                repaint(keepsRolls: false) { $0.paint(with: colors) }
            }
        }
    }

    private var tapToPaint: some View {
        Panel {
            Toggle(isOn: $painting) { Text("Tap to paint").font(.headline) }
            if painting {
                Text(paintNote ?? "Pick a roll, then tap the part of the model it should color. Drag to turn the model.").note()
                RollSource()
                Text("Paint with \(brush.color)").font(.subheadline.weight(.medium))
                strip(chosen: brush) { brushRoll = $0 }
                Picker("What a tap colors", selection: $reach) { ForEach(Reach.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                switch reach {
                case .surface:
                    slider("Spreads over bends up to \(Int(bend))°", $bend, 2...80, step: 1)
                    Text("Colors the surface you tap, up to its edges. If too much gets colored, undo and move the slider left. On scans, Spot often works better.").note()
                case .spot:
                    slider("\(spotSize.formatted(.number.precision(.fractionLength(0...1)))) mm across", $spotSize, 1...widest, step: 0.5)
                    Text("Colors a round spot, such as an eye or a button.").note()
                case .piece: Text("Colors everything that is connected to where you tap. Works well for models made of loose parts.").note()
                }
            } else { Text("Give parts of this model their own color, so a one-color model prints in several.").note() }
        }
        .onChange(of: painting) { _, on in
            paintNote = nil
            guard on else { return }
            mending = false; turning = false; patch = nil; showsBefore = false; showsDoubt = false; showsScannedColors = false
            if spotSize == 0 { spotSize = max(3, (max(edit.size.x, edit.size.y, edit.size.z) * 0.1).rounded()) }
        }
    }

    /// The colors the model shows now, with the rolls picked for them.
    private var shownColors: FileColors {
        let rolls = areaRolls
        if let areas, !areas.faces.isEmpty, rolls.count == areas.colors.count { return FileColors(hexes: rolls.map { $0.filament.hexes[0] }, faces: areas.faces) }
        return FileColors(hexes: [model.hexes[0]], faces: [])
    }

    private func stroke(_ triangle: Int, at place: SIMD3<Float>) {
        let hex = brush.hexes[0], now = shownColors
        let wanted: PaintReach = switch reach {
        case .surface: .surface(bend: bend)
        case .spot: .spot(radius: spotSize / 2)
        case .piece: .piece
        }
        guard now.hexes.contains(hex) || Set(now.faces).count < ColorAreas.most else { paintNote = "A print can have \(ColorAreas.most) colors at most."; return }
        repaint { $0.paint(triangle, at: place, wanted, hex: hex, now: now) }
    }

    private func undoStroke() { repaint { $0.undoMend(); return true } }

    /// Changes the painting and shows it at once, without a moment in plain color.
    private func repaint(keepsRolls: Bool = true, _ change: @escaping @Sendable (inout ModelEdit) -> Bool) {
        smoothing = true
        paintNote = nil
        let before = edit, used = keepsRolls ? areaRolls.map(\.filament) + [model, brush] : []
        Task {
            let (after, worked, found, next, colored) = await Task.detached(priority: .userInitiated) { () -> (ModelEdit, Bool, ColorAreas?, ModelEdit.Result, Painted?) in
                var edit = before
                let worked = change(&edit), found = edit.fileColors.flatMap { ColorAreas($0, on: edit.original, count: ColorAreas.most) }
                let text = edit.text.trimmingCharacters(in: .whitespaces)
                let next = edit.assembled(letters: text.isEmpty ? nil : TextMesh.make(text))
                return (edit, worked, found, next, Self.paint(next.model, with: found))
            }.value
            smoothing = false
            guard worked else { paintNote = "That part already has this color."; return }
            var kept = after
            kept.scale = edit.scale; kept.text = edit.text; kept.placement = edit.placement
            kept.textHeight = edit.textHeight; kept.textAcross = edit.textAcross; kept.textUp = edit.textUp
            edit = kept
            // The rolls are part of the painting from here on.
            picks = Dictionary(uniqueKeysWithValues: (found?.colors ?? []).enumerated().compactMap { index, color in used.first { $0.hexes[0] == color.hex }.map { (index, $0) } })
            areasBefore = []; patch = nil; openArea = nil; savedWishes = false; modelColor = found == nil ? modelColor : nil
            areas = found; result = next; painted = colored
            colorCount = found?.colors.count ?? 0
            turns += 1
            foundFor = [turns, colorCount]
            areaVersion += 1
            strokes += 1
        }
    }

    /// Offers the print's other colors for one patch.
    private func patchBar(_ triangle: Int) -> some View {
        let rolls = areaRolls, now = painted.flatMap { $0.areas.indices.contains(triangle) ? Int($0.areas[triangle]) : nil }
        return VStack(spacing: 6) {
            HStack {
                Text("Change this patch to").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Cancel") { patch = nil }.font(.subheadline.weight(.semibold)).frame(minHeight: 32)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    // Areas that share a roll look the same, so one of them is enough.
                    ForEach(rolls.indices.filter { index in index == now || !rolls.indices.contains { ($0 < index || $0 == now) && rolls[$0].filament.key == rolls[index].filament.key } }, id: \.self) { index in
                        Button { recolor(triangle, as: index) } label: {
                            Circle().fill(Color(hex: rolls[index].filament.hexes[0])).frame(width: 36, height: 36)
                                .overlay(Circle().strokeBorder(Theme.ink.opacity(0.15))).padding(4)
                                .overlay(Circle().stroke(index == now ? Theme.ink : .clear, lineWidth: 2))
                        }
                        .accessibilityLabel(rolls[index].filament.color)
                        .accessibilityAddTraits(index == now ? .isSelected : [])
                    }
                }.padding(1)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(10)
    }

    private func recolor(_ triangle: Int, as next: Int) {
        patch = nil
        guard let painted, let old = areas, painted.areas.indices.contains(triangle) else { return }
        var new = old
        guard new.repaint(patchAt: painted.mesh.triangles[triangle], painted: painted.areas[triangle], as: UInt8(next), on: edit.original) else { return }
        areasBefore.append(old)
        change(to: new)
    }

    private func change(to new: ColorAreas) {
        areas = new
        painted = Self.paint(result?.model, with: new)
        areaVersion += 1
    }

    private var printColors: some View {
        let rolls = areaRolls, found = areas?.colors ?? []
        let missing = areas.map { areas in areas.better(than: Self.allColors(on: store)).enumerated().compactMap { picks[$0.offset] == nil ? $0.element : nil } } ?? []
        let used = Set(parts.flatMap(\.rolls)).count
        return Panel {
            HStack {
                Text("Print colors").font(.headline)
                Spacer()
                if coloring { ProgressView() }
            }
            if edit.fileColors != nil { Text(edit.isPainted ? "The colors you painted. Tap one to pick another roll." : "These colors came with the file, each matched to your closest roll. Tap one to pick another roll.").note() }
            else {
                Picker("Colors shown", selection: $showsScannedColors) {
                    Text("As scanned").tag(true)
                    Text("As printed").tag(false)
                }.pickerStyle(.segmented)
            }
            Stepper(value: Binding(get: { max(1, colorCount) }, set: { colorCount = $0; showsScannedColors = false }), in: 1...ColorAreas.most) {
                Text(colorCount == 1 ? "1 color" : "\(max(1, colorCount)) colors")
            }
            if !coloring, found.count < colorCount { Text(edit.fileColors != nil ? "\(edit.isPainted ? "This model" : "This file") has only \(found.count == 1 ? "1 color" : "\(found.count) colors")." : "This scan has only \(found.count == 1 ? "1 color" : "\(found.count) colors") that differ enough to print apart.").note() }
            ForEach(Array(zip(found, rolls).enumerated()), id: \.offset) { index, item in if item.0.share > 0 { areaRow(index, item.0, item.1) } }
            if found.count > 1 { Text("If a patch has the wrong color, tap it in the picture.").note() }
            if let cost, cost.swaps > 0 {
                Text("Adds about \(Self.time(cost.hours)) and roughly \(max(5, Int((cost.grams / 10).rounded()) * 10)) g of wasted filament to the print, compared with one color.").font(.subheadline.weight(.semibold))
                Text("The printer swaps filament about \(cost.swaps.formatted()) times and flushes out the old color each time. A smaller model or fewer colors help. This is an estimate for a P1S.").note()
            }
            if used > 1, let painted = parts.first, painted.paint != nil {
                NavigationLink("Split into pieces to glue") {
                    PiecesView(name: edit.name, part: painted, hasText: result?.text != nil, credit: edit.credit)
                }.buttonStyle(WideButton(onPanel: true)).disabled(coloring)
                Text("Prints one piece per color, one roll at a time. No swaps, hardly any waste, and no AMS needed.").note()
            }
            if used > 4 { Text("This print uses \(used) rolls. One AMS holds 4, so it needs a second AMS or fewer colors.").note() }
            if !missing.isEmpty {
                Button(savedWishes ? "Added to Buy next" : "Add closer colors to Buy next") {
                    store.rememberScan(edit.name, wanted: missing)
                    savedWishes = true
                }.buttonStyle(WideButton(onPanel: true)).disabled(savedWishes)
            }
        }
    }

    private func areaRow(_ index: Int, _ color: PhotoColor, _ roll: (filament: Filament, isClose: Bool)) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { openArea = openArea == index ? nil : index } label: {
                HStack(spacing: 10) {
                    Circle().fill(Color(hex: color.hex)).frame(width: 30, height: 30)
                    Image(systemName: "arrow.right").font(.footnote.weight(.bold)).accessibilityHidden(true)
                    Circle().fill(Color(hex: roll.filament.hexes[0])).frame(width: 30, height: 30).overlay(Circle().strokeBorder(Theme.ink.opacity(0.15)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(roll.filament.color).font(.subheadline.weight(.semibold))
                        Text(areaNote(index, color, roll.isClose) + slotNote(roll.filament)).note().multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.footnote.weight(.bold)).rotationEffect(.degrees(openArea == index ? 180 : 0)).accessibilityHidden(true)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the rolls you can use for this area")
            if openArea == index { strip(chosen: roll.filament) { picks[index] = $0; showsScannedColors = false } }
        }
    }

    private func slotNote(_ roll: Filament) -> String {
        store.loadedFilaments.first { $0.filament.key == roll.key }.map { $0.slot.unit == nil ? ". On the spool holder" : ". Loaded in \($0.slot.name)" } ?? ""
    }

    private func areaNote(_ index: Int, _ color: PhotoColor, _ isClose: Bool) -> String {
        let share = color.share < 0.01 ? "Under 1% of the surface" : "\(Int((color.share * 100).rounded()))% of the surface"
        return isClose ? share : "\(share). Your closest roll, but not a good match."
    }

    private var repairs: some View {
        Panel {
            Text("Repair the shape").font(.headline)
            Text(repairNote ?? "Choose a repair. You can compare it with the shape before, and undo it.").note()
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                toggle("Copy a good side", .mirror)
                toggle("Flatten the base", .base)
                toggle("Make it round", .round)
                toggle("Fill holes", .holes)
            }
            switch tool {
            case .mirror:
                Text("For things that are the same on both sides. The side you pick replaces the other one. The app looks for the middle, and you can move it.").note()
                Picker("Good side", selection: $good) { ForEach(Side.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }.pickerStyle(.segmented)
                slider("Middle line: \(Int((middle * 100).rounded()))% across", $middle, 0.2...0.8, step: 0.01)
                    .task(id: "\(good.rawValue) \(turns) \(mends) \(edit.original.triangles.count)") {
                        let edit = edit, axis = goodAxis, low = goodIsLow
                        let found = await Task.detached(priority: .userInitiated) { edit.middle(axis: axis, keepingLow: low) }.value
                        if !Task.isCancelled { middle = found ?? 0.5 }
                    }
                Button("Copy the \(good.rawValue) side") {
                    repair(.mirror(axis: goodAxis, keepingLow: goodIsLow, middle: middle), "The \(good.rawValue) side was copied over.")
                }.buttonStyle(WideButton(filled: true)).disabled(smoothing)
            case .base:
                Text("Cuts a thin slice off the bottom, so the print stands flat and sticks to the plate.").note()
                slider("Cut \(cut.formatted(.number.precision(.fractionLength(1)))) mm", $cut, 0.2...max(1, edit.size.z * 0.2), step: 0.1)
                Button("Flatten") { repair(.flatBase(cut), "The base is flat now.") }.buttonStyle(WideButton(filled: true)).disabled(smoothing)
            case .round:
                Text("Only for plain, smooth things standing upright, such as a bottle or cup. It spins the outline into a new shape, so patterns, raised details and handles are removed.").note()
                Button("Make it round") { repair(.makeRound, "The model is round now.") }.buttonStyle(WideButton(filled: true)).disabled(smoothing)
            case .holes:
                Text(hasHoles ? "This model has holes in its surface, which can confuse a printer." : "This model has no holes. Scans have theirs filled when they’re built.").note()
                if hasHoles { Button("Fill them") { repair(.fillHoles, "The holes are filled.") }.buttonStyle(WideButton(filled: true)).disabled(smoothing) }
            case nil: EmptyView()
            }
        }
        .task(id: turns) {
            let edit = edit
            hasHoles = await Task.detached(priority: .utility) { edit.hasHoles }.value
            baseCut = await Task.detached(priority: .utility) { edit.baseCut }.value
        }
    }

    private func toggle(_ title: String, _ value: Tool) -> some View {
        Button(title) { tool = tool == value ? nil : value; repairNote = nil }.buttonStyle(WideButton(filled: tool == value, onPanel: true))
            .accessibilityAddTraits(tool == value ? .isSelected : [])
    }

    private func repair(_ repair: ModelEdit.Repair, _ done: String) {
        smoothing = true
        forgetSpot()
        let before = edit
        Task {
            let (after, worked) = await Task.detached(priority: .userInitiated) { () -> (ModelEdit, Bool) in
                var edit = before
                let worked = edit.apply(repair)
                return (edit, worked)
            }.value
            take(after)
            if worked { mends += 1 }
            repairNote = worked ? done : repair == .makeRound ? "This model isn’t round enough. Stand it upright with Tip over and try again." : "That repair didn’t work on this model."
        }
    }

    private func smooth(_ level: Int) { reshape { $0.smooth(level) } }

    /// The widest area that can be fixed at once.
    private var widest: Float { max(20, (max(edit.size.x, edit.size.y, edit.size.z) * 0.6).rounded()) }

    private var partsBefore: [ModelPart] {
        guard var first = plainParts.first, let shape = edit.lastShape else { return plainParts }
        first.mesh = shape.scaled(by: edit.scale).moved(by: SIMD3(0, 0, first.mesh.bounds?.low.z ?? 0))
        return [first] + plainParts.dropFirst()
    }

    private var partsWithDoubt: [ModelPart] {
        guard var first = plainParts.first, let marked = edit.markingDoubt(on: first.mesh) else { return plainParts }
        first.mesh = marked
        return [first] + plainParts.dropFirst()
    }

    private func forgetSpot() { spot = nil; showsBefore = false; mendNote = nil }

    private func fix() {
        guard let triangle = spot else { return }
        let radius = mendSize / 2
        smoothing = true
        let before = edit
        Task {
            let (after, moved) = await Task.detached(priority: .userInitiated) { () -> (ModelEdit, Float?) in
                var edit = before
                let distance = edit.mend(triangle: triangle, radius: radius)
                return (edit, distance)
            }.value
            take(after)
            if let moved {
                spot = nil
                mendNote = "Fixed. The surface moved by up to \(moved.formatted(.number.precision(.fractionLength(1)))) mm."
                mends += 1
            } else { mendNote = "That spot couldn’t be fixed. Try a smaller area or another spot." }
        }
    }

    /// Changes the shape away from the main thread, because a large model takes a moment.
    private func reshape(_ change: @escaping @Sendable (inout ModelEdit) -> Void) {
        smoothing = true
        showsBefore = false
        let before = edit
        Task { take(await Task.detached(priority: .userInitiated) { var edit = before; change(&edit); return edit }.value) }
    }

    /// Uses a new shape, and keeps the text and size, which may have changed in the meantime.
    private func take(_ after: ModelEdit) {
        var next = after
        next.scale = edit.scale; next.text = edit.text; next.placement = edit.placement
        next.textHeight = edit.textHeight; next.textAcross = edit.textAcross; next.textUp = edit.textUp
        edit = next
        turns += 1
        smoothing = false
    }

    private func slider(_ title: String, _ value: Binding<Float>, _ range: ClosedRange<Float>, step: Float) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.medium))
            Slider(value: value, in: range, step: step) { Text(title) }
        }
    }

    private func swatches(_ title: String, chosen: Filament, choose: @escaping (Filament) -> Void) -> some View {
        Panel {
            Text(title).font(.headline)
            strip(chosen: chosen, choose: choose)
        }
    }

    private func strip(chosen: Filament, choose: @escaping (Filament) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(colors, id: \.key) { color in
                    Button { choose(color) } label: {
                        Circle().fill(Color(hex: color.hexes[0])).frame(width: 34, height: 34)
                            .overlay(Circle().strokeBorder(Theme.ink.opacity(0.15)))
                            .padding(4)
                            .overlay(Circle().stroke(color.key == chosen.key ? Theme.ink : .clear, lineWidth: 2))
                            .padding(2)
                    }
                    .accessibilityLabel("\(color.color), \(color.fullLine)")
                    .accessibilityAddTraits(color.key == chosen.key ? .isSelected : [])
                }
            }
        }
    }
}
