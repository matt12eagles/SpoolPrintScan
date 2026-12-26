import FilamentCore
import SwiftUI

/// The object from above, with the person at the bottom. Dark parts have been photographed.
/// The outer ring is from low down, the inner one from high up.
struct ViewDial: View {
    var views: ViewMap

    var body: some View {
        Canvas { context, size in
            let middle = CGPoint(x: size.width / 2, y: size.height / 2), full = min(size.width, size.height) / 2 - 12
            for level in ViewMap.Level.allCases {
                let seen = views.lap(level).seen, radius = full * (1 - 0.3 * CGFloat(level.rawValue)), unit = 2 * Double.pi / Double(seen.count)
                for (part, done) in seen.enumerated() {
                    // Angle 0 of the drawing is to the right, and grows clockwise. The person stands at the bottom.
                    let place = Double.pi / 2 - (Double(part) * unit - views.angle)
                    var arc = Path()
                    arc.addArc(center: middle, radius: radius, startAngle: .radians(place - unit * 0.42), endAngle: .radians(place + unit * 0.42), clockwise: false)
                    context.stroke(arc, with: .color(done ? Theme.ink : Theme.ink.opacity(0.18)), lineWidth: full * 0.2)
                }
            }
            let you = CGRect(x: middle.x - 5, y: size.height - 11, width: 10, height: 10)
            context.fill(Path(ellipseIn: you), with: .color(Color(red: 0, green: 0.45, blue: 1)))
        }
        .background(.regularMaterial, in: Circle())
        .accessibilityElement()
        .accessibilityLabel("Photographed so far")
        .accessibilityValue("\(Int(views.lap(.low).share * 100))% from low down, \(Int(views.lap(.middle).share * 100))% from the middle, \(Int(views.lap(.high).share * 100))% from above")
    }
}
