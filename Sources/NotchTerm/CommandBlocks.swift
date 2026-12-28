import AppKit
import SwiftTerm

/// Un comando con il suo output, come lo delimitano i segni OSC 133 della shell.
/// Le righe sono indici nel buffer (scrollback compreso); valgono finché non arriva altro output.
struct CommandBlock: Equatable {
    /// Prima riga del prompt.
    var promptRow: Int
    /// Prima riga di output, se il comando ne ha prodotto.
    var outputRow: Int?
    /// Riga dopo l'ultima del blocco.
    var endRow: Int
    /// Numero di riga che non cambia quando lo scrollback scorre: identifica il blocco.
    var id: Int
}

/// Esito di un blocco terminato.
struct BlockStatus: Equatable {
    var command: String
    var exitCode: Int
    var duration: TimeInterval
}

/// Terminale con accesso ai segni dei prompt. SwiftTerm li conserva ma non li espone
/// dalla vista: il suo `Terminal` si raggiunge per riflessione e, se un giorno non si
/// trovasse più, i blocchi risultano semplicemente assenti.
final class BlockTerminalView: LocalProcessTerminalView {
    /// Contenuto o scorrimento cambiati (chiamato sul thread principale).
    var onContentChange: (() -> Void)?

    private lazy var core: Terminal? = {
        var mirror: Mirror? = Mirror(reflecting: self)
        while let m = mirror {
            if let child = m.children.first(where: { $0.label == "terminal" }) {
                if let t = child.value as? Terminal { return t }
                if let t = Mirror(reflecting: child.value).children.first?.value as? Terminal { return t }
            }
            mirror = m.superclassMirror
        }
        return nil
    }()

    var hasBlockSupport: Bool { core != nil }

    override func scrolled(source: TerminalView, position: Double) {
        super.scrolled(source: source, position: position)
        onContentChange?()
    }

    /// Tutti i blocchi del buffer normale, dal più vecchio. L'ultimo è il prompt in attesa.
    /// Vuoto nei programmi a tutto schermo e senza integrazione della shell.
    func commandBlocks() -> [CommandBlock] {
        guard let core else { return [] }
        return core.terminalLock.withLock {
            guard !core.isCurrentBufferAlternate else { return [] }
            var prompts: [Int] = []
            var total = 0
            while core.bufferLine(atRow: total) != nil {
                if core.semanticPromptMarks(at: total).contains(where: { $0.kind == .initial }) { prompts.append(total) }
                total += 1
            }
            let trimmed = core.buffer.totalLinesTrimmed
            let cols = core.cols
            func isOutput(_ row: Int) -> Bool {
                (0..<cols).contains { core.semanticContent(at: Position(col: $0, row: row)) == .output }
            }
            return prompts.enumerated().map { i, start in
                let end = i + 1 < prompts.count ? prompts[i + 1] : total
                return CommandBlock(promptRow: start, outputRow: (start..<end).first(where: isOutput),
                                    endRow: end, id: trimmed + start)
            }
        }
    }

    var viewportColumns: Int { core?.cols ?? 0 }

    #if DEBUG
    func debugRows() -> [String] {
        guard let core else { return [] }
        return core.terminalLock.withLock {
            (0..<14).map { r in
                "\(r): kind=\(core.semanticRowKind(at: r).map { "\($0)" } ?? "-") marks=\(core.semanticPromptMarks(at: r).count) c0=\(core.semanticContent(at: Position(col: 0, row: r)).map { "\($0)" } ?? "-")"
            }
        }
    }
    #endif

    /// Righe visibili: prima riga (indice nel buffer) e quante sono.
    var viewport: (top: Int, rows: Int, isBottom: Bool) {
        guard let core else { return (0, 0, true) }
        return core.terminalLock.withLock {
            let top = core.buffer.yDisp, rows = core.rows
            return (top, rows, core.bufferLine(atRow: top + rows) == nil)
        }
    }

    /// Testo delle righe, unendo quelle andate a capo per la larghezza.
    func text(rows: Range<Int>) -> String {
        guard let core, !rows.isEmpty else { return "" }
        let trimmed = core.terminalLock.withLock { core.buffer.totalLinesTrimmed }
        let region = TerminalContentRegion.rows((rows.lowerBound + trimmed)..<(rows.upperBound + trimmed))
        guard let snap = terminalContentSnapshot(region: region) else { return "" }
        return Self.join(snap.rows.map { ($0.text, $0.isWrapped) })
    }

    static func join(_ rows: [(text: String, wrapped: Bool)]) -> String {
        var lines: [String] = []
        for r in rows {
            if r.wrapped, !lines.isEmpty { lines[lines.count - 1] += r.text } else { lines.append(r.text) }
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    func output(of block: CommandBlock) -> String {
        guard let start = block.outputRow else { return "" }
        return text(rows: start..<block.endRow)
    }

    /// Prompt e comando digitato.
    func input(of block: CommandBlock) -> String {
        text(rows: block.promptRow..<(block.outputRow ?? block.endRow))
    }
}

/// Barrette a sinistra del terminale, una per blocco: verde riuscito, rosso fallito, grigio
/// in attesa o senza esito. Un clic seleziona il blocco e apre il suo menu.
@MainActor
final class BlockGutterView: NSView {
    struct Item: Equatable {
        var id: Int
        /// Righe dentro la finestra visibile.
        var rows: Range<Int>
        var color: NSColor
        var selected: Bool
        var tip: String
    }

    var items: [Item] = [] { didSet { if items != oldValue { needsDisplay = true; updateTips() } } }
    var rowHeight: CGFloat = 16
    var onClick: ((Int, NSEvent) -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func rect(_ item: Item) -> NSRect {
        NSRect(x: 0, y: CGFloat(item.rows.lowerBound) * rowHeight + 2, width: bounds.width,
               height: CGFloat(item.rows.count) * rowHeight - 4)
    }

    override func draw(_ dirtyRect: NSRect) {
        for item in items {
            let r = rect(item)
            let w: CGFloat = item.selected ? 4 : 2.5
            item.color.withAlphaComponent(item.selected ? 1 : 0.6).setFill()
            NSBezierPath(roundedRect: NSRect(x: r.midX - w / 2, y: r.minY, width: w, height: r.height),
                         xRadius: w / 2, yRadius: w / 2).fill()
        }
    }

    private func updateTips() {
        removeAllToolTips()
        for item in items where !item.tip.isEmpty { addToolTip(rect(item), owner: item.tip as NSString, userData: nil) }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let item = items.first(where: { rect($0).insetBy(dx: 0, dy: -2).contains(p) }) { onClick?(item.id, event) }
    }
}

/// Velo sopra al blocco selezionato (non intercetta i clic).
final class BlockHighlightView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Voce di menu con la sua azione.
final class BlockMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func runAction() { run() }
}
