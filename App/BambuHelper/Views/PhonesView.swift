import SwiftUI

struct PhonesView: View {
    private static let pro = [18, 17, 16, 15, 14, 13, 12].flatMap { ["iPhone \($0) Pro", "iPhone \($0) Pro Max"] }
    private static let standard = ["iPhone 18", "iPhone Duo", "iPhone 17", "iPhone 17e", "iPhone Air", "iPhone 16", "iPhone 16 Plus", "iPhone 16e", "iPhone 15", "iPhone 15 Plus", "iPhone 14", "iPhone 14 Plus", "iPhone 13", "iPhone 13 mini", "iPhone 12", "iPhone 12 mini", "iPhone 11, 11 Pro or 11 Pro Max", "iPhone XR, XS or XS Max", "iPhone SE, 2nd or 3rd generation"]
    private static let old = "iPhone X, 8 or earlier"
    @State private var phone = "iPhone 17 Pro"

    var body: some View {
        let scans = Self.pro.contains(phone), runs = phone != Self.old
        Screen(title: "Supported iPhones", note: "Scanning an object needs LiDAR, which only Pro models have. Everything else works on any iPhone with iOS 17 or later.") {
            Panel { Text(ScanView.isSupported ? "This iPhone can do everything, including scanning." : "This iPhone can do everything except scanning.").font(.headline) }
            Panel {
                HStack {
                    Text("Check a model").font(.headline)
                    Spacer()
                    Picker("Check a model", selection: $phone) { ForEach(Self.pro + Self.standard + [Self.old], id: \.self) { Text($0) } }.labelsHidden()
                }
                row("Shelf, ideas and mailboxes", runs)
                row("Edit models", runs)
                row("Scan an object", scans)
                if !scans { Text(runs ? "It can still open a scan made on another iPhone." : "It can’t run iOS 17, so the app won’t install.").note() }
            }
            VStack(alignment: .leading, spacing: 6) {
                SectionHeading("Can scan")
                Text("iPhone 12 Pro, 13 Pro, 14 Pro, 15 Pro, 16 Pro, 17 Pro and 18 Pro, and the Pro Max of each.").note()
            }
            VStack(alignment: .leading, spacing: 6) {
                SectionHeading("Can’t scan")
                Text("Every other iPhone, including the standard, mini, Plus, Air, e, SE and Duo models.").note()
            }
        }
    }

    private func row(_ name: String, _ works: Bool) -> some View {
        HStack {
            Text(name)
            Spacer()
            Label(works ? "Works" : "Not supported", systemImage: works ? "checkmark" : "xmark").foregroundStyle(works ? Theme.ink : Theme.quiet)
        }
    }
}
