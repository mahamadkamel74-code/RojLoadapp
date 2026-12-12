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

    static func topController() -> UIViewController? {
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


/// Shares a real file (not just a link) with the system share sheet.
/// "Open in" apps such as LiveContainer or SideStore appear in it and receive the file itself.
enum FileShare {
    static func present(_ url: URL) {
        guard let top = DocPicker.topController() else { return }
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let pop = vc.popoverPresentationController {      // needed on iPad
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        top.present(vc, animated: true)
    }
}
