import Foundation

/// How much of the way around an object has been photographed.
public struct LapCoverage: Equatable, Sendable {
    static let parts = 36
    /// Each part is 10 degrees, starting at angle 0.
    public private(set) var seen = [Bool](repeating: false, count: parts)

    public init() {}

    /// `angle` is the camera's direction from the object, in radians. A photo covers about 15 degrees to each side.
    public mutating func add(angle: Double) {
        guard angle.isFinite else { return }
        let middle = angle / (2 * .pi) * Double(Self.parts)
        for part in Int((middle - 1.5).rounded(.up))...Int((middle + 1.5).rounded(.down)) {
            seen[((part % Self.parts) + Self.parts) % Self.parts] = true
        }
    }

    /// From 0 to 1.
    public var share: Double { Double(seen.filter { $0 }.count) / Double(Self.parts) }
    public var isAllAround: Bool { share >= 0.9 }
}

/// The part of a scan that no photo in the finished model shows. A photo can be taken and still not be used.
public struct BlindSpot: Equatable, Sendable {
    /// The widest gap between neighboring photos on the way around the object, in degrees.
    public let gap: Double
    public let used: Int
    public let taken: Int

    /// `offsets` run from the object's middle to the camera of each photo that was used, with y pointing up.
    public init(offsets: [SIMD3<Float>], taken: Int) {
        let angles = offsets.filter { $0.x.isFinite && $0.z.isFinite && ($0.x != 0 || $0.z != 0) }.map { Double(atan2($0.x, $0.z)) * 180 / .pi }.sorted()
        used = offsets.count
        self.taken = max(taken, used)
        guard let first = angles.first, let last = angles.last else { gap = 360; return }
        gap = zip(angles, angles.dropFirst()).map { $1 - $0 }.reduce(first + 360 - last, max)
    }

    /// Too wide to guess the side in between. In tests, good scans had gaps of 46 degrees at most, and a can with a gap of 181 grew a large spike there.
    public var isWide: Bool { gap > 90 }
    /// Whether building again can help: there are photos to win back.
    public var isWorthAnotherBuild: Bool { used < taken && isWide || Double(taken - used) >= Double(taken) / 4 }
    public func isBetter(than other: BlindSpot) -> Bool { gap < other.gap - 5 || gap < other.gap + 5 && used > other.used }
}

/// Every side an object was photographed from, at three heights, to show what is still missing.
public struct ViewMap: Equatable, Sendable {
    public enum Level: Int, CaseIterable, Sendable { case low, middle, high }

    private var laps = [LapCoverage](repeating: LapCoverage(), count: 3)
    /// Where the latest photo was taken, in radians. It grows as the person steps to their right.
    public private(set) var angle = 0.0
    public private(set) var level = Level.middle

    public init() {}

    /// `offset` runs from the object's middle to the camera, with y pointing up.
    public mutating func add(offset: SIMD3<Float>) {
        let flat = (offset.x * offset.x + offset.z * offset.z).squareRoot()
        guard flat.isFinite, offset.y.isFinite, flat > 0 || offset.y != 0 else { return }
        angle = Double(atan2(offset.x, offset.z))
        let up = atan2(offset.y, flat) * 180 / .pi
        level = up < 15 ? .low : up < 40 ? .middle : .high
        laps[level.rawValue].add(angle: angle)
    }

    public func lap(_ level: Level) -> LapCoverage { laps[level.rawValue] }

    /// How far to walk to the nearest gap at the current height, in degrees. Positive is to the person's right, nil when there is no gap.
    public var nextGap: Int? {
        let seen = lap(level).seen, here = Int((angle / (2 * .pi) * Double(seen.count)).rounded())
        for step in 1...seen.count / 2 {
            for way in [step, -step] where !seen[((here + way) % seen.count + seen.count) % seen.count] { return way * 360 / seen.count }
        }
        return nil
    }
}
