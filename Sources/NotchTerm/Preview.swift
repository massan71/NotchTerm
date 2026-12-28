import AppKit
import Carbon.HIToolbox
import QuickLookUI

/// Anteprima di un file (Quick Look) in una finestrella sopra al terminale.
@MainActor
final class PreviewController: NSObject, NSWindowDelegate {
    let window: NotchPanel
    private let preview = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), style: .normal)
    var onClose: (() -> Void)?

    override init() {
        window = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = preview
        window.delegate = self
        window.keyHandler = { [weak self] e in
            let code = Int(e.keyCode)
            guard code == kVK_Escape || code == kVK_Space || (code == kVK_ANSI_W && e.modifierFlags.contains(.command)) else { return false }
            self?.close()
            return true
        }
    }

    var isShowing: Bool { window.isVisible }

    func show(_ url: URL, above host: NSWindow) {
        preview?.previewItem = url as NSURL
        window.title = url.lastPathComponent
        window.level = NSWindow.Level(rawValue: host.level.rawValue + 1)
        if !window.isVisible, let vf = (host.screen ?? NSScreen.main)?.visibleFrame {
            let w = min(760, vf.width * 0.7), h = min(620, vf.height * 0.75)
            window.setFrame(NSRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h), display: true)
        }
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard window.isVisible else { return }
        window.orderOut(nil)
        preview?.previewItem = nil
        onClose?()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        close()
        return false
    }

    // MARK: Percorso sotto il mouse

    /// La parola attorno a `column` che può essere un percorso, senza ":riga:colonna" in coda.
    static func token(in row: String, column: Int) -> String? {
        let c = Array(row)
        guard c.indices.contains(column) else { return nil }
        let stop = Set(" \t\"'`()[]{}<>|;,")
        guard !stop.contains(c[column]) else { return nil }
        var a = column, b = column
        while a > 0, !stop.contains(c[a - 1]) { a -= 1 }
        while b + 1 < c.count, !stop.contains(c[b + 1]) { b += 1 }
        var s = String(c[a...b])
        while let r = s.range(of: #":\d*$"#, options: .regularExpression) { s.removeSubrange(r) }
        while let last = s.last, ".:".contains(last), s.count > 1, s != ".." { s.removeLast() }
        return s.isEmpty ? nil : s
    }

    static func resolve(_ token: String, cwd: String) -> URL? {
        let p = (token as NSString).expandingTildeInPath
        let full = p.hasPrefix("/") ? p : cwd + "/" + p
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &dir) else { return nil }
        return URL(fileURLWithPath: full).standardizedFileURL
    }
}
