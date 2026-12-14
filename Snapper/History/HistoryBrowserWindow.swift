import AppKit
import SwiftUI

final class HistoryBrowserWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let historyManager: HistoryManager

    init(historyManager: HistoryManager) {
        self.historyManager = historyManager
    }

    func show() {
        if let existingWindow = window {
            existingWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = HistoryBrowserView(historyManager: historyManager)
        let hostingController = NSHostingController(rootView: view)

        let newWindow = NSWindow(contentViewController: hostingController)
        newWindow.title = "Capture History"
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self
        newWindow.setContentSize(NSSize(width: 800, height: 600))
        newWindow.minSize = NSSize(width: 600, height: 400)
        newWindow.center()
        newWindow.setFrameAutosaveName("CaptureHistory")
        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.window = newWindow
    }

    func windowWillClose(_ notification: Notification) {
        // Release the browser and its history observer. A closed window should
        // not refetch the whole library on each capture and OCR completion.
        window = nil
    }
}
