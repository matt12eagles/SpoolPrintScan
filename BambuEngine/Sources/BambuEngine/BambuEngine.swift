import BambuEngineCore
import CoreGraphics
import Foundation
import ImageIO

/// The pictures Bambu Studio keeps for a plate, as PNG files; it uses 512 x 512 pixels. All are optional.
public struct BambuPictures: Sendable {
    /// Also the project's cover.
    public var plate: Data?
    public var plateWithoutLight: Data?
    /// Seen from above. `top` and `pick` only work together.
    public var top: Data?
    /// Seen from above, with each object in a flat color of its own.
    public var pick: Data?

    public init(plate: Data? = nil, plateWithoutLight: Data? = nil, top: Data? = nil, pick: Data? = nil) {
        self.plate = plate
        self.plateWithoutLight = plateWithoutLight
        self.top = top
        self.pick = pick
    }
}

/// The text in each case is readable English and is also the `localizedDescription`.
public enum BambuEngineError: LocalizedError, Equatable, Sendable {
    case badInput(String)
    case unknownPrinter(String)
    case tooBig(String)
    case couldNotSave(String)
    case engine(String)
    /// The model can't be printed like this.
    case cannotPrint(String)

    public var errorDescription: String? {
        switch self {
        case .badInput(let text), .unknownPrinter(let text), .tooBig(let text), .couldNotSave(let text), .engine(let text), .cannotPrint(let text): return text
        }
    }
}

/// What the slicer found out about a print.
public struct SlicedPrint: Equatable, Sendable {
    public var time: TimeInterval
    public var grams: Double
    public var layers: Int
    /// Parts hang in mid-air, and supports were off.
    public var needsSupports: Bool
    public var warnings: [String]

    public init(time: TimeInterval, grams: Double, layers: Int, needsSupports: Bool, warnings: [String]) {
        self.time = time
        self.grams = grams
        self.layers = layers
        self.needsSupports = needsSupports
        self.warnings = warnings
    }
}

public enum BambuEngine {
    /// What the model is printed in. All colors of a print are the same material.
    public enum Material: String, CaseIterable, Sendable {
        /// Bambu PLA Basic, each printer's own default.
        case pla = "PLA"
        /// Bambu Studio's Generic PETG, which is slow enough for any brand.
        case petg = "PETG"
    }

    /// The printers whose profiles are in this package, each with every size in `nozzles`.
    public static let printers = ["A1", "A1 mini", "A2L", "H2C", "H2D", "H2D Pro", "H2S", "H3C", "P1P", "P1S", "P2S", "P3C", "X1", "X1 Carbon", "X1E", "X2D"]
    public static let nozzles = ["0.2", "0.4", "0.6", "0.8"]

    /// Saves a Bambu Studio project (.3mf) with one filament per color.
    ///
    /// Works away from the main thread, one project at a time; more calls wait their turn. A save that has
    /// started runs to its end even if the task is cancelled. Nothing is sliced.
    /// - Parameters:
    ///   - points: In millimeters with Z up. The model is centered on the plate and set down on it.
    ///   - triangles: Three point numbers each, counterclockwise seen from outside.
    ///   - triangleColors: One number per triangle, counting from 0 in `colors`.
    ///   - colors: 1 to 16 colors as "#RRGGBB".
    ///   - printer: A name from `printers`, such as "P1S".
    ///   - nozzle: A size from `nozzles`.
    ///   - material: Sets the temperatures, fans and speeds, for the textured plate.
    ///   - supports: Turns on Bambu Studio's automatic tree supports for parts that hang in the air. They are made when the
    ///     project is sliced. The model then keeps more distance from the purge tower: 5 mm and a tenth of its height, up to
    ///     25 mm, or less if the plate has no more. Supports of tall models can now and then reach further than that.
    ///   - name: What the model is called inside the project.
    ///   - output: The .3mf file to write. A file that is already there is replaced; its folder is made if needed.
    /// - Returns: Things worth telling the user, one sentence each, in English. Warnings that need slicing, such as parts in mid-air without supports, are not among them.
    /// - Throws: `BambuEngineError`, or `CancellationError` if the task was cancelled before its turn.
    public static func saveProject(points: [SIMD3<Float>], triangles: [SIMD3<UInt32>], triangleColors: [UInt8], colors: [String],
                                   printer: String, nozzle: String = "0.4", material: Material = .pla, supports: Bool = false, name: String = "Model",
                                   pictures: BambuPictures = BambuPictures(), to output: URL) async throws -> [String] {
        try await onEngineThread { _ in
            try run(points, triangles, triangleColors, colors, printer, nozzle, material, supports, name, pictures, output) { input, message, messageSize, notes, notesSize in
                bp_save_project(&input, message, messageSize, notes, notesSize)
            }
        }
    }

    /// Slices a model and saves the file a printer can print: a .gcode.3mf with one filament per color.
    ///
    /// The parameters are those of `saveProject`. The engine draws the file's pictures itself. Stops soon after the task is cancelled.
    /// - Parameter progress: Called with 0 to 100, on another thread.
    public static func slice(points: [SIMD3<Float>], triangles: [SIMD3<UInt32>], triangleColors: [UInt8], colors: [String],
                             printer: String, nozzle: String = "0.4", material: Material = .pla, supports: Bool = false, name: String = "Model", to output: URL,
                             progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> SlicedPrint {
        try await onEngineThread { cancelled in
            let watcher = Watcher(cancelled: cancelled, progress: progress)
            var sliced = bp_sliced()
            let warnings = try run(points, triangles, triangleColors, colors, printer, nozzle, material, supports, name, BambuPictures(), output) { input, message, messageSize, notes, notesSize in
                withExtendedLifetime(watcher) {
                    bp_slice_project(&input, { percent, context in
                        let watcher = Unmanaged<Watcher>.fromOpaque(context!).takeUnretainedValue()
                        watcher.progress(Int(percent))
                        return watcher.cancelled.isSet ? 1 : 0
                    }, Unmanaged.passUnretained(watcher).toOpaque(), &sliced, message, messageSize, notes, notesSize)
                }
            }
            return SlicedPrint(time: sliced.seconds, grams: sliced.grams, layers: Int(sliced.layers), needsSupports: sliced.needs_supports != 0, warnings: warnings)
        }
    }

    private final class Watcher {
        let cancelled: Flag, progress: @Sendable (Int) -> Void
        init(cancelled: Flag, progress: @escaping @Sendable (Int) -> Void) { self.cancelled = cancelled; self.progress = progress }
    }

    private static func onEngineThread<T: Sendable>(_ work: @escaping @Sendable (Flag) throws -> T) async throws -> T {
        let cancelled = Flag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    if cancelled.isSet { return continuation.resume(throwing: CancellationError()) }
                    // The engine gets a thread with a stack as large as in the desktop app; queue threads have little.
                    let done = DispatchSemaphore(value: 0)
                    let thread = Thread {
                        continuation.resume(with: Result { try work(cancelled) })
                        done.signal()
                    }
                    thread.stackSize = 8 << 20
                    thread.qualityOfService = .userInitiated
                    thread.start()
                    done.wait()
                }
            }
        } onCancel: { cancelled.set() }
    }

    private static let queue = DispatchQueue(label: "BambuEngine", qos: .userInitiated)

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    private typealias Call = (inout bp_project, UnsafeMutablePointer<CChar>, Int, UnsafeMutablePointer<CChar>, Int) -> Int32

    private static func run(_ points: [SIMD3<Float>], _ triangles: [SIMD3<UInt32>], _ triangleColors: [UInt8], _ colors: [String],
                             _ printer: String, _ nozzle: String, _ material: Material, _ supports: Bool, _ name: String, _ pictures: BambuPictures,
                             _ output: URL, _ call: Call) throws -> [String] {
        guard triangleColors.count == triangles.count else {
            throw BambuEngineError.badInput("The model has \(triangles.count) triangles but \(triangleColors.count) color numbers.")
        }
        guard output.isFileURL else { throw BambuEngineError.badInput("The project can only be saved to a file.") }
        let images = try [pictures.plate, pictures.plateWithoutLight, pictures.top, pictures.pick].map { try $0.map(Pixels.init(png:)) }
        guard let resources = Bundle.module.url(forResource: "engine", withExtension: nil) else {
            throw BambuEngineError.engine("The printer profiles are missing from the app.")
        }
        let filament = try preset(material, printer, nozzle, resources)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("BambuEngine", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            throw BambuEngineError.couldNotSave("Couldn't make a folder for the project: \(error.localizedDescription)")
        }

        // SIMD3 takes 16 bytes per point; the engine wants the three numbers packed.
        let corners = points.flatMap { [$0.x, $0.y, $0.z] }
        let numbers = triangles.flatMap { [$0.x, $0.y, $0.z] }
        var message = [CChar](repeating: 0, count: 1024), notes = [CChar](repeating: 0, count: 4096)
        let messageSize = message.count, notesSize = notes.count
        let strings = Strings()
        let colorStrings: [UnsafePointer<CChar>?] = colors.map { UnsafePointer(strings.add($0)) }
        func picture(_ i: Int) -> bp_picture {
            guard let image = images[i] else { return bp_picture() }
            return bp_picture(width: UInt32(image.width), height: UInt32(image.height), rgba: image.bytes.assumingMemoryBound(to: UInt8.self))
        }
        let code = withExtendedLifetime((strings, images)) {
            corners.withUnsafeBufferPointer { corners in
                numbers.withUnsafeBufferPointer { numbers in
                    triangleColors.withUnsafeBufferPointer { triangleColors in
                        colorStrings.withUnsafeBufferPointer { colorStrings in
                            var input = bp_project()
                            input.resources_dir = UnsafePointer(strings.add(resources.path))
                            input.work_dir = UnsafePointer(strings.add(work.path))
                            input.output_path = UnsafePointer(strings.add(output.path))
                            input.object_name = UnsafePointer(strings.add(name))
                            input.vertices = corners.baseAddress
                            input.vertex_count = points.count
                            input.triangles = numbers.baseAddress
                            input.triangle_count = triangles.count
                            input.triangle_color = triangleColors.baseAddress
                            input.colors = colorStrings.baseAddress
                            input.color_count = colors.count
                            input.printer = UnsafePointer(strings.add("Bambu Lab " + printer))
                            input.nozzle = UnsafePointer(strings.add(nozzle))
                            if let filament { input.filament = UnsafePointer(strings.add(filament)) }
                            input.plate = picture(0)
                            input.no_light = picture(1)
                            input.top = picture(2)
                            input.pick = picture(3)
                            input.supports = supports ? 1 : 0
                            return call(&input, &message, messageSize, &notes, notesSize)
                        }
                    }
                }
            }
        }
        let text = String(cString: message)
        switch Int(code) {
        case BP_OK: return String(cString: notes).split(separator: "\n").map(String.init)
        case BP_BAD_INPUT: throw BambuEngineError.badInput("The model can't be saved: \(text).")
        case BP_NO_PRESET: throw BambuEngineError.unknownPrinter("There are no settings for a Bambu Lab \(printer) with a \(nozzle) mm nozzle.")
        case BP_TOO_BIG: throw BambuEngineError.tooBig("This doesn't fit: \(text).")
        case BP_CANCELLED: throw CancellationError()
        case BP_CANNOT_PRINT: throw BambuEngineError.cannotPrint("This can't be printed as it is: \(text)")
        case BP_SAVE_FAILED: throw BambuEngineError.couldNotSave("The project file couldn't be written. The iPhone may be out of space.")
        default: throw BambuEngineError.engine("Bambu Studio's engine stopped: \(text)")
        }
    }

    /// The name of Bambu Studio's settings for this material. Nil for the printer's own default.
    private static func preset(_ material: Material, _ printer: String, _ nozzle: String, _ resources: URL) throws -> String? {
        guard material != .pla else { return nil }
        let names = try? JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: resources.appendingPathComponent("filaments.json")))
        guard let name = names?[material.rawValue]?["Bambu Lab \(printer) \(nozzle) nozzle"] else {
            throw BambuEngineError.unknownPrinter("There are no \(material.rawValue) settings for a Bambu Lab \(printer) with a \(nozzle) mm nozzle.")
        }
        return name
    }

    /// A decoded picture: red, green, blue, alpha, one byte each, top row first.
    private final class Pixels {
        let width: Int, height: Int
        let bytes: UnsafeMutableRawPointer

        init(png: Data) throws {
            guard let source = CGImageSourceCreateWithData(png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  (1...4096).contains(image.width), (1...4096).contains(image.height) else {
                throw BambuEngineError.badInput("A preview picture can't be read, or is larger than 4096 pixels.")
            }
            width = image.width
            height = image.height
            bytes = .allocate(byteCount: width * height * 4, alignment: 16)
            bytes.initializeMemory(as: UInt8.self, repeating: 0, count: width * height * 4)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw BambuEngineError.badInput("A preview picture can't be read.")
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            // Core Graphics multiplies the colors by alpha; PNG files don't.
            let p = bytes.assumingMemoryBound(to: UInt8.self)
            for i in stride(from: 0, to: width * height * 4, by: 4) where p[i + 3] != 0 && p[i + 3] != 255 {
                for c in i..<(i + 3) { p[c] = UInt8(min(255, (Int(p[c]) * 255 + Int(p[i + 3]) / 2) / Int(p[i + 3]))) }
            }
        }
        deinit { bytes.deallocate() }
    }

    /// C copies of strings that live until the call is over.
    private final class Strings {
        private var all: [UnsafeMutablePointer<CChar>] = []
        func add(_ text: String) -> UnsafeMutablePointer<CChar> {
            let copy = strdup(text)!
            all.append(copy)
            return copy
        }
        deinit { all.forEach { free($0) } }
    }
}
