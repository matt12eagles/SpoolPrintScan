import CoreML
import FilamentCore
import RealityKit
import SwiftUI

/// Raises a scan's small details with depth read from its photos, and lets the person compare before keeping it.
struct SharpenView: View {
    var scan: ScanLibrary.Scan
    /// True when the person keeps the sharper model.
    var finished: (Bool) -> Void
    @State private var work = DetailWork()
    @State private var showsBefore = false

    var body: some View {
        NavigationStack {
            Screen(title: "Sharpen \(scan.name)", note: "An AI model on this iPhone looks at the scan’s photos for small raised details, such as beads, letters and folds, and brings them back on the model. No photo leaves the iPhone.") {
                switch work.step {
                case .waiting: EmptyView()
                case .building(let progress):
                    Panel {
                        Text("Step 1 of 2: building the scan again").font(.headline)
                        ProgressView(value: progress)
                        Text("This finds out where each photo was taken from. It takes a few minutes. Keep the app open.").note()
                    }
                case .reading(let number, let count):
                    Panel {
                        Text("Step 2 of 2: reading photo \(number) of \(count)").font(.headline)
                        ProgressView(value: Double(number - 1), total: Double(count))
                        Text("Keep the app open.").note()
                    }
                case .shaping: Panel { HStack(spacing: 12) { ProgressView(); Text("Shaping the details") } }
                case .done(let before, let after, let facts):
                    ModelPreview(parts: [ModelPart(name: "Scan", mesh: showsBefore ? before : after, colorName: "Gray", hex: "#B4BBBE")]).frame(height: 360)
                        .background(Color(hex: "#D5DCDF"), in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityLabel(showsBefore ? "The scan before" : "The sharper scan")
                    Picker("Which one to show", selection: $showsBefore) { Text("Before").tag(true); Text("Sharper").tag(false) }.pickerStyle(.segmented)
                    Text("Both are shown in one color, so the shape is easier to compare. Shiny spots in the photos can turn into bumps that aren’t there.").note()
                    Button("Keep the sharper one") { if work.keep(scan) { finished(true) } }.buttonStyle(WideButton(filled: true))
                    Button("Don’t keep it") { finished(false) }.buttonStyle(WideButton())
                    Text(facts).note()
                case .failed(let reason): Text(reason)
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { work.stop(); finished(false) } } }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; work.start(scan) }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; work.stop() }
    }
}

@MainActor @Observable
final class DetailWork {
    enum Step { case waiting, building(Double), reading(Int, Int), shaping, done(before: Mesh, after: Mesh, facts: String), failed(String) }
    private(set) var step = Step.waiting
    private var task: Task<Void, Never>?

    /// About this many photos gave good results in tests.
    nonisolated private static let photos = 21

    func start(_ scan: ScanLibrary.Scan) {
        guard task == nil else { return }
        task = Task { await run(scan) }
    }

    func stop() { task?.cancel() }

    func keep(_ scan: ScanLibrary.Scan) -> Bool {
        guard case .done(_, let after, _) = step else { return false }
        do { try PropertyListEncoder().encode(BlendedScan(mesh: after, doubt: [], builds: 1)).write(to: scan.sharpModel, options: .atomic); return true }
        catch { step = .failed("The sharper model couldn’t be saved. Details: \(error)"); return false }
    }

    /// True when there is a model together with the places of its photos.
    private static func isBuilt(_ model: URL) -> Bool {
        FileManager.default.fileExists(atPath: model.path) && FileManager.default.fileExists(atPath: PhotoPlaces.file(for: model).path)
    }

    /// Builds the scan again to find out where its photos were taken from, without the capture box when that cut a side off.
    private func rebuilt(_ scan: ScanLibrary.Scan) async throws -> URL {
        func build(_ name: String, pastBox: Bool) async throws -> URL {
            let model = scan.folder.appending(path: name)
            guard !Self.isBuilt(model) else { return model }
            step = .building(0)
            #if !targetEnvironment(simulator)
            _ = try await ModelBuilder.build(scan.folder.appending(path: "Images"), repeating: true, detailed: true, pastBox: pastBox, to: model) { [weak self] in self?.step = .building($0) }
            #endif
            return model
        }
        guard !scan.wasCut else { return try await build("detail-whole.usdz", pastBox: true) }
        let file = scan.firstModel, first = try await Task.detached { try Mesh.scan(at: file) }.value
        if #available(iOS 18.0, *), first.isCutOff {
            let model = try await build("detail-whole.usdz", pastBox: true)
            if try await Task.detached(operation: { first.isMended(by: try Mesh.scan(at: model)) }).value { return model }
        }
        return try await build("detail.usdz", pastBox: false)
    }

    private func run(_ scan: ScanLibrary.Scan) async {
        let began = Date()
        do {
            guard let file = DepthReader.file else { throw DepthReader.Problem.missing }
            // Scans from earlier versions of the app were saved without the places of their photos.
            var model = scan.firstModel
            if !Self.isBuilt(model) { model = try await rebuilt(scan) }
            try Task.checkCancellation()
            let built = Date(), places = try PhotoPlaces.read(for: model), names = places.keys.sorted()
            let stride = max(1, Int((Double(names.count) / Double(Self.photos)).rounded())), chosen = Swift.stride(from: 0, to: names.count, by: stride).map { names[$0] }
            guard chosen.count >= 6 else { throw DepthReader.Problem.fewPhotos }
            step = .reading(1, chosen.count)
            let images = scan.folder.appending(path: "Images"), source = model
            let show: @MainActor @Sendable (Step) -> Void = { [weak self] in self?.step = $0 }
            let worker = Task.detached(priority: .userInitiated) { () -> (Mesh, Mesh, Int, Int) in
                let reader = try DepthReader(file)
                guard var sharpener = DetailSharpener(try Mesh.scan(at: source, splits: 2)) else { throw DepthReader.Problem.noColors }
                var peak = DepthReader.memory
                for (at, name) in chosen.enumerated() {
                    try Task.checkCancellation()
                    await show(.reading(at + 1, chosen.count))
                    try autoreleasepool {
                        guard let photo = places[name].flatMap({ ScanPhoto(images.appending(path: name), $0) }) else { return print("Sharpen: \(name) can’t be used") }
                        try sharpener.add(photo) { tile in try autoreleasepool { peak = max(peak, DepthReader.memory); return try reader.depth(tile) } }
                    }
                }
                guard sharpener.used >= 4 else { throw DepthReader.Problem.fewPhotos }
                await show(.shaping)
                let (after, moved) = sharpener.sharpened()
                print("Sharpen: the furthest point moved \(moved.map(abs).max() ?? 0) mm")
                guard DetailSharpener.isBelievable(moved) else { throw DepthReader.Problem.broken }
                return (sharpener.mesh, after, sharpener.used, max(peak, DepthReader.memory))
            }
            let (before, after, used, peak) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            let time = Duration.seconds(Date().timeIntervalSince(built)).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
            let facts = "Read \(used) photos in \(time), with at most \(peak / 1_000_000) MB of memory."
            print("Sharpen: \(facts) Building took \(Int(built.timeIntervalSince(began))) s, heat \(ProcessInfo.processInfo.thermalState.rawValue)")
            step = .done(before: before, after: after, facts: facts)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            step = switch error as? DepthReader.Problem {
            case .missing: .failed("This version of the app came without its depth model.")
            case .fewPhotos: .failed("Too few of this scan’s photos can be used. Your scan is unchanged.")
            case .noColors: .failed("This scan has no colors to line its photos up with. Your scan is unchanged.")
            case .broken: .failed("The sharper model came out broken, so the app threw it away. Your scan is unchanged.")
            default: .failed("The app couldn’t sharpen this scan. Your scan is unchanged. Details: \(error)")
            }
        }
    }
}

/// Guesses how far away things in a picture are, with Depth Anything V2 Small on the iPhone.
struct DepthReader {
    enum Problem: Error { case missing, fewPhotos, noColors, unreadable, broken }
    private let model: MLModel

    /// The model isn't in the repository, so a build can come without it.
    static var file: URL? { Bundle.main.url(forResource: "DepthAnythingV2Small_1064x616_F16", withExtension: "mlmodelc") }

    init(_ file: URL) throws {
        let settings = MLModelConfiguration()
        // Closer to the original and faster than the Neural Engine in tests on a Mac.
        settings.computeUnits = .cpuAndGPU
        model = try MLModel(contentsOf: file, configuration: settings)
    }

    func depth(_ tile: DetailSharpener.Tile) throws -> [Float] {
        let width = DetailSharpener.inputWidth, height = DetailSharpener.inputHeight
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        guard let buffer = made else { throw Problem.unreadable }
        CVPixelBufferLockBaseAddress(buffer, [])
        let row = CVPixelBufferGetBytesPerRow(buffer)
        if let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) {
            tile.rgba.withUnsafeBufferPointer { from in
                for y in 0..<height { for x in 0..<width {
                    let a = (y * width + x) * 4, b = y * row + x * 4
                    base[b] = from[a + 2]; base[b + 1] = from[a + 1]; base[b + 2] = from[a]; base[b + 3] = 255
                } }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let answer = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)]))
        guard let depth = answer.featureValue(for: "disparity")?.multiArrayValue, depth.count == width * height else { throw Problem.unreadable }
        return MLShapedArray<Float>(converting: depth).scalars
    }

    /// The memory the app uses now, in bytes, as iOS counts it.
    static var memory: Int {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
}

/// Where the camera was for each photo of a scan, in the space of the model that was built with it.
struct PhotoPlaces: Codable, Sendable {
    /// As the scan has it: in meters, with y pointing up.
    var place: SIMD3<Float>
    /// The camera's turn, as x, y, z and w.
    var turn: SIMD4<Float>

    static func file(for model: URL) -> URL { model.deletingPathExtension().appendingPathExtension("photos.plist") }
    static func read(for model: URL) throws -> [String: PhotoPlaces] { try PropertyListDecoder().decode([String: PhotoPlaces].self, from: Data(contentsOf: file(for: model))) }
    static func write(_ places: [String: PhotoPlaces], for model: URL) throws { try PropertyListEncoder().encode(places).write(to: file(for: model), options: .atomic) }
}

extension ScanPhoto {
    /// Reads a photo that was taken with the iPhone upright. Its file holds it lying on its side.
    init?(_ url: URL, _ place: PhotoPlaces) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              (facts[kCGImagePropertyOrientation] as? Int ?? 6) == 6,
              let camera = (facts[kCGImagePropertyHEIFDictionary] as? [CFString: Any])?[kIIOMetadata_CameraModelKey] as? [CFString: Any],
              let lens = camera[kIIOCameraModel_Intrinsics] as? [Double], lens.count >= 6,
              let picture = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary), picture.width > picture.height else { return nil }
        let width = picture.height, height = picture.width
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .none
            // A quarter turn clockwise.
            context.translateBy(x: 0, y: CGFloat(height))
            context.rotate(by: -.pi / 2)
            context.draw(picture, in: CGRect(x: 0, y: 0, width: height, height: width))
            return true
        }
        guard drawn else { return nil }
        // Scans have y pointing up, print models z. The camera's axes belong to the picture lying on its side.
        func model(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, -v.z, v.y) }
        let turn = simd_quatf(vector: place.turn).normalized
        self.init(rgba: rgba, width: width, height: height, right: model(turn.act(SIMD3(0, 1, 0))), up: -model(turn.act(SIMD3(1, 0, 0))), back: model(turn.act(SIMD3(0, 0, 1))),
                  place: model(place.place) * 1000, focal: Float(lens[0]), middle: SIMD2(Float(lens[2]), Float(lens[5])))
    }
}
