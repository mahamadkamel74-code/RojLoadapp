import UIKit
import UniformTypeIdentifiers

/// Opens the system file picker straight from UIKit.
/// More reliable than SwiftUI's .fileImporter inside sheets, and it hands back a private copy of the file.
final class DocPicker: NSObject, UIDocumentPickerDelegate {
    private static var current: DocPicker?
    private let onPick: (URL) -> Void
    private init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

    static func present(_ onPick: @escaping (URL) -> Void) {
        let p = DocPicker(onPick: onPick)
        current = p
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        vc.allowsMultipleSelection = false
        vc.delegate = p
        topController()?.present(vc, animated: true)
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene?.windows.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let u = urls.first { onPick(u) }
        DocPicker.current = nil
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { DocPicker.current = nil }
}
