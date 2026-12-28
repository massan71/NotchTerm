import AppKit

/// Finestra macOS standard per il terminale staccato: barra del titolo con i semafori
/// (chiudi, riduci, ingrandisci), angoli e ombra di sistema, ridimensionamento dai bordi
/// e schermo intero. Il contenuto occupa anche la barra del titolo, dove stanno le schede.
@MainActor
final class TerminalWindow: NSWindow, NSWindowDelegate {
    var keyHandler: ((NSEvent) -> Bool)?
    var mouseHandler: ((NSEvent) -> Bool)?
    /// Il pulsante rosso nasconde il terminale invece di distruggerlo.
    var onCloseRequest: (() -> Void)?
    /// La finestra ha cambiato misura (il contenuto va ridisposto).
    var onResize: (() -> Void)?

    static let autosaveName = "NotchTermWindow"

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 800, height: 420),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        title = "NotchTerm"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        minSize = NSSize(width: 360, height: 180)
        collectionBehavior = [.managed, .fullScreenPrimary]
        tabbingMode = .disallowed
        animationBehavior = .documentWindow
        delegate = self
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Le scorciatoie si intercettano prima che arrivino al terminale, come nel pannello.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keyHandler?(event) == true { return }
        if event.type == .leftMouseDown, mouseHandler?(event) == true { return }
        super.sendEvent(event)
    }

    /// Altezza della barra del titolo (dove stanno semafori e schede).
    var titlebarHeight: CGFloat {
        max(28, frame.height - contentLayoutRect.height)
    }

    /// Bordo destro dei semafori, nelle coordinate della finestra.
    var trafficLightsMaxX: CGFloat {
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        return buttons.compactMap { standardWindowButton($0) }
            .map { $0.convert($0.bounds, to: nil).maxX }.max() ?? 70
    }

    /// Posizione e misura iniziali, se non ce n'è una salvata dall'ultima volta.
    func placeIfNeeded(defaultSize: NSSize, on screen: NSScreen) {
        if setFrameUsingName(Self.autosaveName) {
            setFrameAutosaveName(Self.autosaveName)
            return
        }
        let vf = screen.visibleFrame
        let size = NSSize(width: min(defaultSize.width, vf.width), height: min(defaultSize.height, vf.height))
        setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.maxY - 60 - size.height,
                        width: size.width, height: size.height), display: false)
        setFrameAutosaveName(Self.autosaveName)
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onCloseRequest?()
        return false
    }

    func windowDidResize(_ notification: Notification) { onResize?() }
    func windowDidEnterFullScreen(_ notification: Notification) { onResize?() }
    func windowDidExitFullScreen(_ notification: Notification) { onResize?() }
}
