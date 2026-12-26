import AppKit

/// A page in Safari with a file field as large as the window, as upload forms
/// have. Its title says what it was given, read the way a site would.
final class UploadPage {
    private let window: Element
    private let safari: NSRunningApplication

    init(folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let page = folder.appendingPathComponent("upload.html")
        try Data("""
        <!doctype html><meta charset="utf-8"><title>Upload page</title>
        <style>html, body { margin: 0; height: 100% } input { width: 100%; height: 100%; background: #fff }</style>
        <input type="file" onchange="read(this.files)">
        <script>
        async function read(files) {
          try {
            const file = files[0], picture = await createImageBitmap(file)
            document.title = ['Got', files.length, file.name, file.type, picture.width, picture.height].join('|')
          } catch (error) { document.title = 'Got|' + files.length + '|' + error }
        }
        </script>
        """.utf8).write(to: page)
        try Shell.run("/usr/bin/open", ["-a", "Safari", page.path])
        var found: (Element, NSRunningApplication)?
        try waitFor("Safari to show the upload page", timeout: 40) {
            guard let safari = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first,
                  let window = Self.window(of: safari) else { return false }
            found = (window, safari)
            return true
        }
        (window, safari) = found!
        var corner = CGPoint(x: 60, y: 60), size = CGSize(width: 640, height: 440)
        AXUIElementSetAttributeValue(window.ref, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &corner)!)
        AXUIElementSetAttributeValue(window.ref, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
        try waitFor("the Safari window to move") { self.window.frame.origin == corner && self.window.frame.width <= 700 }
    }

    /// Below the toolbar.
    var middle: CGPoint { CGPoint(x: window.frame.midX.rounded(), y: (window.frame.midY + 60).rounded()) }

    /// Name, type, width and height of the file the page could read.
    func wait() throws -> [String] {
        var title = ""
        try waitFor("the page to get a file", timeout: 10) {
            title = self.window.title
            return title.contains("Got|")
        }
        let parts = title[title.range(of: "Got|")!.lowerBound...].split(separator: "|").map(String.init)
        try expect(parts.count >= 6 && parts[1] == "1", "The upload field got “\(title)”")
        return Array(parts[2...5])
    }

    func close() { safari.forceTerminate() }

    private static func window(of safari: NSRunningApplication) -> Element? {
        Element(AXUIElementCreateApplication(safari.processIdentifier)).children.first {
            $0.role == kAXWindowRole && $0.title.contains("Upload page")
        }
    }
}
