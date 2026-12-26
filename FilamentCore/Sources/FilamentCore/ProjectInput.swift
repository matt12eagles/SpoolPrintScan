import Foundation

/// A model the way a Bambu Studio project needs it: one mesh standing on the plate, and which roll each triangle prints in.
public struct ProjectInput: Equatable, Sendable {
    public enum Problem: Error, Equatable { case empty, tooManyColors(Int) }
    /// The most rolls a project can use.
    public static let mostRolls = 16

    public var name: String
    /// In millimeters, with the lowest point at 0.
    public var points: [SIMD3<Float>]
    public var triangles: [SIMD3<UInt32>]
    /// One entry per triangle: an index into `rolls`.
    public var colors: [UInt8]
    public var rolls: [Paint.Roll]

    public init(name: String, parts: [ModelPart]) throws {
        self.name = name
        points = []
        triangles = []
        colors = []
        rolls = []
        for part in parts where !part.mesh.triangles.isEmpty {
            let paint = part.paint?.joined, own = part.rolls
            var place: [Int] = []
            for roll in own {
                // The same roll can be used by several parts.
                if let at = rolls.firstIndex(where: { $0.hex.uppercased() == roll.hex.uppercased() && $0.colorName == roll.colorName }) { place.append(at) }
                else { place.append(rolls.count); rolls.append(roll) }
            }
            guard rolls.count <= Self.mostRolls else { throw Problem.tooManyColors(rolls.count) }
            let start = UInt32(points.count)
            points += part.mesh.points
            triangles += part.mesh.triangles.map { $0 &+ SIMD3(repeating: start) }
            for index in part.mesh.triangles.indices {
                let area = paint.map { index < $0.areas.count ? Int($0.areas[index]) : 0 } ?? 0
                colors.append(UInt8(place[min(area, place.count - 1)]))
            }
        }
        guard !triangles.isEmpty else { throw Problem.empty }
        let low = points.reduce(Float.infinity) { min($0, $1.z) }
        for at in points.indices { points[at].z -= low }
    }

    public var size: SIMD3<Float> { Mesh(points: points).bounds?.size ?? .zero }
}
