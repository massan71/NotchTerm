import AppKit

/// Zona trascinabile per ridimensionare il pannello: il bordo inferiore cambia
/// l'altezza, gli angoli in basso anche la larghezza (il pannello resta centrato,
/// quindi si allarga da entrambi i lati).
@MainActor
final class ResizeHandleView: NSView {
    enum Edge { case bottom, bottomLeft, bottomRight }

    let edge: Edge
    /// Durante il trascinamento: variazione di larghezza e altezza rispetto all'inizio.
    var onDrag: ((CGSize) -> Void)?
    var onBegin: (() -> Void)?
    var onEnd: (() -> Void)?
    /// Doppio clic: torna alla misura predefinita.
    var onReset: (() -> Void)?

    private var start: NSPoint?

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var cursor: NSCursor {
        if #available(macOS 15.0, *) {
            switch edge {
            case .bottom: return .frameResize(position: .bottom, directions: .all)
            case .bottomLeft: return .frameResize(position: .bottomLeft, directions: .all)
            case .bottomRight: return .frameResize(position: .bottomRight, directions: .all)
            }
        }
        return edge == .bottom ? .resizeUpDown : .crosshair
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onReset?()
            return
        }
        start = NSEvent.mouseLocation
        onBegin?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = NSEvent.mouseLocation
        let dx = p.x - start.x
        // Il bordo inferiore scende quando il mouse scende (y dello schermo diminuisce).
        let dh = start.y - p.y
        let dw: CGFloat
        switch edge {
        case .bottom: dw = 0
        case .bottomRight: dw = 2 * dx      // centrato: si allarga da entrambi i lati
        case .bottomLeft: dw = -2 * dx
        }
        onDrag?(CGSize(width: dw, height: dh))
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        onEnd?()
    }
}
