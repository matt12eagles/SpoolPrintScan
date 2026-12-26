import Foundation

public enum ColorDistance {
    /// How different two colors look, by CIEDE2000. Under about 6 they are hard to tell apart on a print.
    public static func between(_ first: String, _ second: String) -> Double {
        let (l1, a1, b1) = lab(first), (l2, a2, b2) = lab(second)
        func rad(_ degrees: Double) -> Double { degrees * .pi / 180 }
        let meanC = (hypot(a1, b1) + hypot(a2, b2)) / 2
        let g = 0.5 * (1 - (pow(meanC, 7) / (pow(meanC, 7) + pow(25, 7))).squareRoot())
        let p1 = a1 * (1 + g), p2 = a2 * (1 + g)
        let c1 = hypot(p1, b1), c2 = hypot(p2, b2)
        func hue(_ a: Double, _ b: Double) -> Double {
            guard a != 0 || b != 0 else { return 0 }
            let degrees = atan2(b, a) * 180 / .pi
            return degrees < 0 ? degrees + 360 : degrees
        }
        let h1 = hue(p1, b1), h2 = hue(p2, b2)
        var dh = c1 * c2 == 0 ? 0 : h2 - h1
        if dh > 180 { dh -= 360 } else if dh < -180 { dh += 360 }
        let dL = l2 - l1, dC = c2 - c1, dH = 2 * (c1 * c2).squareRoot() * sin(rad(dh / 2))
        let l = (l1 + l2) / 2, c = (c1 + c2) / 2
        var h = h1 + h2
        if c1 * c2 != 0 { h = abs(h1 - h2) <= 180 ? h / 2 : h < 360 ? (h + 360) / 2 : (h - 360) / 2 }
        let t1 = 1 - 0.17 * cos(rad(h - 30)) + 0.24 * cos(rad(2 * h))
        let t = t1 + 0.32 * cos(rad(3 * h + 6)) - 0.20 * cos(rad(4 * h - 63))
        let sL = 1 + 0.015 * pow(l - 50, 2) / (20 + pow(l - 50, 2)).squareRoot()
        let sC = 1 + 0.045 * c, sH = 1 + 0.015 * c * t
        let twist = -2 * (pow(c, 7) / (pow(c, 7) + pow(25, 7))).squareRoot() * sin(rad(60 * exp(-pow((h - 275) / 25, 2))))
        let x = dL / sL, y = dC / sC, z = dH / sH
        return (x * x + y * y + z * z + twist * y * z).squareRoot()
    }

    static func lab(_ hex: String) -> (Double, Double, Double) {
        let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")).prefix(6), radix: 16) ?? 0
        return lab(red: UInt8(value >> 16 & 255), green: UInt8(value >> 8 & 255), blue: UInt8(value & 255))
    }

    static func lab(red: UInt8, green: UInt8, blue: UInt8) -> (Double, Double, Double) {
        let rgb = [red, green, blue].map { value -> Double in
            let part = Double(value) / 255
            return part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
        }
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let x = f((0.4124564 * rgb[0] + 0.3575761 * rgb[1] + 0.1804375 * rgb[2]) / 0.95047)
        let y = f(0.2126729 * rgb[0] + 0.7151522 * rgb[1] + 0.0721750 * rgb[2])
        let z = f((0.0193339 * rgb[0] + 0.1191920 * rgb[1] + 0.9503041 * rgb[2]) / 1.08883)
        return (116 * y - 16, 500 * (x - y), 200 * (y - z))
    }
}
