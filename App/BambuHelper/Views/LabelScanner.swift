import FilamentCore
import SwiftUI
import VisionKit

/// Reads the 5-digit color code on a Bambu Lab label.
struct LabelScanner: UIViewControllerRepresentable {
    var found: (String) -> Void

    @MainActor static var isAvailable: Bool { DataScannerViewController.isSupported }

    func makeCoordinator() -> Coordinator { Coordinator(found) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.text()], qualityLevel: .accurate, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private var found: ((String) -> Void)?
        init(_ found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) { look(items) }
        func dataScanner(_ scanner: DataScannerViewController, didUpdate items: [RecognizedItem], allItems: [RecognizedItem]) { look(items) }

        private func look(_ items: [RecognizedItem]) {
            for case .text(let text) in items {
                for word in text.transcript.split(whereSeparator: { !$0.isNumber }) where word.count == 5 && ColorCatalog.bambu.entry(code: String(word)) != nil {
                    found?(String(word))
                    found = nil
                    return
                }
            }
        }
    }
}
