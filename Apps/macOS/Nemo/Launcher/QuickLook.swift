import AppKit
import Quartz

/// Data source for the shared Quick Look panel while the launcher drives it.
@MainActor
final class QuickLookController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private(set) var url: URL?

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    func toggle(_ url: URL, over window: NSWindow) {
        if isVisible, self.url == url {
            close()
            return
        }
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        if panel.isVisible {
            panel.reloadData()
        } else {
            // orderFront keeps the launcher key so typing and arrow keys keep working.
            panel.orderFront(nil)
        }
    }

    /// Follows the launcher selection while the preview is open.
    func update(_ url: URL?) {
        guard isVisible else { return }
        guard let url else { close(); return }
        guard url != self.url else { return }
        self.url = url
        QLPreviewPanel.shared().reloadData()
    }

    func close() {
        if isVisible { QLPreviewPanel.shared().orderOut(nil) }
        url = nil
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { url == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { url as NSURL? }
    }
}
