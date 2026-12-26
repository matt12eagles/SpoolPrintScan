import Foundation

/// One kind of filament: what is printed on the label, without how much of it there is.
public struct Filament: Codable, Hashable, Sendable {
    public var brand: String
    public var material: String
    public var finish: String
    /// Empty when the order email did not name a color.
    public var color: String
    /// Bambu Lab's 5-digit color code.
    public var code: String?
    /// One value per color, so a dual-color roll has two. Empty when unknown.
    public var hexes: [String]

    public init(brand: String, material: String, finish: String = "", color: String, code: String? = nil, hexes: [String] = []) {
        self.brand = brand
        self.material = material
        self.finish = finish
        self.color = color
        self.code = code
        self.hexes = hexes
    }

    /// Identifies the same filament across emails that spell it differently.
    public var key: String {
        if let code { return "bambu:\(code)" }
        return [brand, material, finish, color].map(Filament.normalized).joined(separator: "|")
    }

    public var line: String {
        [material, finish].filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
}

public enum OrderStatus: String, Codable, Sendable, CaseIterable {
    case ordered, shipped, delivered, cancelled

    var rank: Int { OrderStatus.allCases.firstIndex(of: self)! }
}

/// One filament on one order.
public struct Purchase: Codable, Hashable, Identifiable, Sendable {
    public var filament: Filament
    public var quantity: Int
    public var gramsEach: Int
    public var store: String
    /// Nil for rolls added by hand or imported without one.
    public var orderNumber: String?
    public var date: Date
    public var status: OrderStatus

    public init(filament: Filament, quantity: Int, gramsEach: Int = 1000, store: String, orderNumber: String? = nil, date: Date, status: OrderStatus) {
        self.filament = filament
        self.quantity = quantity
        self.gramsEach = gramsEach
        self.store = store
        self.orderNumber = orderNumber
        self.date = date
        self.status = status
    }

    public var id: String {
        "\(store)|\(orderNumber ?? "day:\(Int(date.timeIntervalSince1970 / 86_400))")|\(filament.key)"
    }

    public var needsColor: Bool { filament.color.isEmpty }
}

/// An order line that might be filament, for the person to settle.
public struct OrderQuestion: Codable, Hashable, Identifiable, Sendable {
    public var store: String
    public var orderNumber: String?
    public var date: Date
    public var text: String
    public var id: String { "\(store)|\(orderNumber ?? "\(date.timeIntervalSince1970)")|\(text)" }
}
