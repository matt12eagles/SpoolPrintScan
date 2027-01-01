import BambuEngine
import FilamentCore
import Foundation

private extension PrintMaterial {
    var engine: BambuEngine.Material { self == .petg ? .petg : .pla }
}

/// Makes Bambu Studio projects on this iPhone.
enum ProjectMaker {
    struct Made { var file: URL; var warnings: [String]; var time: Duration }

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Slices for the printer, which gets a finished print instead of a project.
    static func slice(_ name: String, _ parts: [ModelPart], printer: String, material: PrintMaterial, supports: Bool, to file: URL, progress: @escaping @Sendable (Int) -> Void) async throws -> SlicedPrint {
        let input = try await prepare(name, parts)
        return try await BambuEngine.slice(points: input.points, triangles: input.triangles, triangleColors: input.colors, colors: input.rolls.map(\.hex),
                                           printer: printer, nozzle: "0.4", material: material.engine, supports: supports, name: name, to: file, progress: progress)
    }

    private static func prepare(_ name: String, _ parts: [ModelPart]) async throws -> ProjectInput {
        do { return try await Task.detached(priority: .userInitiated) { try ProjectInput(name: name, parts: parts) }.value }
        catch ProjectInput.Problem.tooManyColors { throw Failure(message: "A project can use up to \(ProjectInput.mostRolls) colors. Choose fewer print colors.") }
        catch { throw Failure(message: "There is no model to save.") }
    }

    /// Bambu Studio's own engine saves the file. It runs outside the main thread and makes one project at a time.
    static func make(_ name: String, _ parts: [ModelPart], printer: String, material: PrintMaterial, supports: Bool) async throws -> Made {
        let input = try await prepare(name, parts)
        let folder = URL.temporaryDirectory.appending(path: "Project")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        // MakerWorld only takes a lowercase ending.
        let file = folder.appending(path: "\(clean.isEmpty ? "Model" : clean) project.3mf")
        let clock = ContinuousClock(), start = clock.now
        let warnings = try await BambuEngine.saveProject(points: input.points, triangles: input.triangles, triangleColors: input.colors, colors: input.rolls.map(\.hex),
                                                         printer: printer, nozzle: "0.4", material: material.engine, supports: supports, name: name, to: file)
        return Made(file: file, warnings: warnings, time: clock.now - start)
    }
}
