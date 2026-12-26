/// Bambu Lab printers a person can choose from.
public enum Printer {
    /// Where the printer keeps files that arrive over Wi-Fi.
    public enum Storage: String, Sendable { case card = "microSD card", stick = "USB stick" }
    /// How a person gets to the access code on the printer's own screen.
    public enum Screen: Sendable { case arrows, touch, small }

    private struct Model { var name: String, prefix: String, storage: Storage, screen: Screen, room: SIMD3<Float> }

    /// The start of the serial number is from Bambu Studio 2.9 (resources/printers), the room from its printer profiles.
    /// All port 990 reaches is a card or stick: printers with storage of their own don't show it there.
    private static let models: [Model] = [
        .init(name: "A1", prefix: "039", storage: .card, screen: .small, room: SIMD3(256, 256, 256)),
        .init(name: "A1 mini", prefix: "030", storage: .card, screen: .small, room: SIMD3(180, 180, 180)),
        .init(name: "A2L", prefix: "26A", storage: .card, screen: .small, room: SIMD3(330, 320, 325)),
        .init(name: "H2C", prefix: "31B", storage: .stick, screen: .touch, room: SIMD3(330, 320, 325)),
        .init(name: "H2D", prefix: "094", storage: .stick, screen: .touch, room: SIMD3(350, 320, 325)),
        .init(name: "H2D Pro", prefix: "239", storage: .stick, screen: .touch, room: SIMD3(350, 320, 325)),
        .init(name: "H2S", prefix: "093", storage: .stick, screen: .touch, room: SIMD3(340, 320, 340)),
        .init(name: "H3C", prefix: "32X", storage: .stick, screen: .touch, room: SIMD3(330, 320, 325)),
        .init(name: "P1P", prefix: "01S", storage: .card, screen: .arrows, room: SIMD3(256, 256, 250)),
        .init(name: "P1S", prefix: "01P", storage: .card, screen: .arrows, room: SIMD3(256, 256, 250)),
        .init(name: "P2S", prefix: "22E", storage: .stick, screen: .touch, room: SIMD3(256, 256, 256)),
        .init(name: "P3C", prefix: "331", storage: .stick, screen: .touch, room: SIMD3(256, 256, 260)),
        .init(name: "X1", prefix: "00W", storage: .card, screen: .touch, room: SIMD3(256, 256, 250)),
        .init(name: "X1 Carbon", prefix: "00M", storage: .card, screen: .touch, room: SIMD3(256, 256, 250)),
        .init(name: "X1E", prefix: "03W", storage: .card, screen: .touch, room: SIMD3(256, 256, 250)),
        .init(name: "X2D", prefix: "20P", storage: .stick, screen: .touch, room: SIMD3(256, 256, 261)),
    ]

    public static let all = models.map(\.name)

    /// Printers that a person has printed on with this app. The rest follow Bambu Studio, but nobody has tried them.
    public static let confirmed: Set<String> = ["P1S"]

    public static func model(serial: String) -> String? { models.first { serial.hasPrefix($0.prefix) }?.name }
    public static func storage(of name: String) -> Storage? { models.first { $0.name == name }?.storage }
    public static func screen(of name: String) -> Screen? { models.first { $0.name == name }?.screen }
    /// Width, depth and height it can print, in millimeters.
    public static func room(of name: String) -> SIMD3<Float>? { models.first { $0.name == name }?.room }

    /// Whether a model of this size fits. True while the printer isn't known.
    public static func fits(_ size: SIMD3<Float>, on name: String) -> Bool {
        guard let room = room(of: name) else { return true }
        return size.x <= room.x && size.y <= room.y && size.z <= room.z
    }

    /// Other programs report that some of the A1 series can't encrypt the file itself.
    static func mayNeedPlainFiles(serial: String) -> Bool { ["039", "030", "26A"].contains { serial.hasPrefix($0) } }
}
