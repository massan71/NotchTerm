import AppKit

/// Ricerca dei file per il selettore (⌘O).
enum FileFinder {
    struct Entry: Equatable {
        /// Percorso relativo alla cartella di partenza.
        var path: String
        var isDirectory: Bool
    }

    static let skipped: Set<String> = ["node_modules", ".git", ".build", "DerivedData", "Library", "__pycache__", ".venv"]

    /// Contenuto della cartella, cartelle prima.
    static func list(_ dir: String, hidden: Bool) -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { hidden || !$0.hasPrefix(".") }
            .map { Entry(path: $0, isDirectory: isDirectory(dir + "/" + $0)) }
            .sorted { a, b in
                a.isDirectory != b.isDirectory ? a.isDirectory
                    : a.path.localizedStandardCompare(b.path) == .orderedAscending
            }
    }

    static func isDirectory(_ path: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }

    /// File e cartelle nelle sottocartelle, in ampiezza, fino a `limit`.
    static func walk(_ dir: String, limit: Int = 6000, depth: Int = 6, cancelled: () -> Bool = { false }) -> [Entry] {
        var out: [Entry] = []
        var queue: [(String, Int)] = [("", 0)]
        var i = 0
        while i < queue.count, out.count < limit, !cancelled() {
            let (rel, level) = queue[i]
            i += 1
            for e in list(rel.isEmpty ? dir : dir + "/" + rel, hidden: false) {
                let path = rel.isEmpty ? e.path : rel + "/" + e.path
                out.append(Entry(path: path, isDirectory: e.isDirectory))
                let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: dir + "/" + path)) != nil
                if e.isDirectory, !isLink, level < depth, !skipped.contains(e.path) { queue.append((path, level + 1)) }
            }
        }
        return Array(out.prefix(limit))
    }

    /// Punteggio della corrispondenza "sparsa" (le lettere in ordine, anche non vicine); nil = no.
    /// Contano di più le lettere consecutive, l'inizio di una parola e il nome del file.
    static func score(_ query: String, _ path: String) -> Int? {
        let q = Array(query.lowercased().filter { $0 != " " }), p = Array(path.lowercased())
        guard !q.isEmpty else { return 0 }
        let nameStart = (p.lastIndex(of: "/") ?? -1) + 1
        func match(from start: Int) -> Int? {
            var s = 0, qi = 0, last = -2
            for i in start..<p.count where qi < q.count && p[i] == q[qi] {
                s += last == i - 1 ? 6 : 1
                if i == start || "/-_. ".contains(p[i - 1]) { s += 5 }
                last = i
                qi += 1
            }
            return qi == q.count ? s : nil
        }
        if let s = match(from: nameStart) { return s * 4 + 40 - p.count / 4 }
        return match(from: 0).map { $0 * 4 - p.count / 4 }
    }

    static func filter(_ entries: [Entry], query: String, limit: Int = 200) -> [Entry] {
        entries.compactMap { e in score(query, e.path).map { (e, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.path.count < $1.0.path.count }
            .prefix(limit).map(\.0)
    }

    /// Percorso da scrivere nel prompt: relativo se sta sotto la cartella della shell.
    static func insertion(path: String, cwd: String) -> String {
        let base = cwd.hasSuffix("/") ? cwd : cwd + "/"
        var p = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
        if p.hasPrefix("-") { p = "./" + p }
        return p
    }
}

/// Selettore di file sopra al terminale: si scrive per filtrare, frecce per muoversi,
/// → entra nella cartella, ← torna su, Invio inserisce il percorso nel prompt.
@MainActor
final class FilePickerView: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var onPick: ((String) -> Void)?
    var onClose: (() -> Void)?
    /// Anteprima del file scelto (spazio con il campo vuoto, o ⌘Y).
    var onPreview: ((String) -> Void)?

    private let pathLabel = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "spazio anteprima  → entra  ← su  ⏎ inserisci")
    let input = NSTextField()
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private var tint = NSColor.white
    private(set) var directory = "/"
    private var shown: [FileFinder.Entry] = []
    private var deep: [FileFinder.Entry]?
    private var walkID = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        pathLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        pathLabel.lineBreakMode = .byTruncatingHead
        hint.font = .systemFont(ofSize: 10.5)
        hint.alignment = .right
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = .systemFont(ofSize: 13)
        input.delegate = self
        input.cell?.isScrollable = true
        input.cell?.usesSingleLineMode = true
        let column = NSTableColumn(identifier: .init("file"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 21
        table.style = .plain
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(pick)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        for v in [pathLabel, hint, input, scroll] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func applyTheme(foreground: NSColor, background: NSColor) {
        tint = foreground
        layer?.backgroundColor = background.blended(withFraction: 0.12, of: foreground)?.withAlphaComponent(0.97).cgColor
        layer?.borderColor = foreground.withAlphaComponent(0.18).cgColor
        pathLabel.textColor = foreground.withAlphaComponent(0.8)
        hint.textColor = foreground.withAlphaComponent(0.45)
        input.textColor = foreground
        input.placeholderAttributedString = NSAttributedString(string: "Cerca un file o una cartella…", attributes: [
            .foregroundColor: foreground.withAlphaComponent(0.4), .font: NSFont.systemFont(ofSize: 13)])
        table.reloadData()
    }

    func open(at dir: String) {
        directory = dir
        input.stringValue = ""
        deep = nil
        walkID += 1
        pathLabel.stringValue = (dir as NSString).abbreviatingWithTildeInPath
        refresh()
        // Le sottocartelle si leggono in background: servono solo quando si cerca.
        let id = walkID
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let entries = FileFinder.walk(dir)
            DispatchQueue.main.async {
                guard let self, self.walkID == id else { return }
                self.deep = entries
                if !self.input.stringValue.isEmpty { self.refresh() }
            }
        }
    }

    private func refresh() {
        let q = input.stringValue.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            shown = FileFinder.list(directory, hidden: false)
        } else {
            let pool = q.hasPrefix(".") ? FileFinder.list(directory, hidden: true) + (deep ?? [])
                                        : deep ?? FileFinder.list(directory, hidden: false)
            var seen = Set<String>()
            shown = FileFinder.filter(pool.filter { seen.insert($0.path).inserted }, query: q)
        }
        table.reloadData()
        select(0)
    }

    private func select(_ row: Int) {
        guard !shown.isEmpty else { return }
        let r = max(0, min(shown.count - 1, row))
        table.selectRowIndexes([r], byExtendingSelection: false)
        table.scrollRowToVisible(r)
    }

    private var selected: FileFinder.Entry? {
        shown.indices.contains(table.selectedRow) ? shown[table.selectedRow] : nil
    }

    private func full(_ e: FileFinder.Entry) -> String { (directory == "/" ? "/" : directory + "/") + e.path }

    func previewSelected() { if let e = selected { onPreview?(full(e)) } }

    @objc private func pick() { if let e = selected { onPick?(full(e)) } }

    override func layout() {
        super.layout()
        let w = bounds.width, pad: CGFloat = 10
        let hintW = min(w * 0.55, 265)
        pathLabel.frame = NSRect(x: pad, y: 9, width: max(0, w - hintW - 3 * pad), height: 16)
        hint.frame = NSRect(x: w - pad - hintW, y: 9, width: hintW, height: 16)
        input.frame = NSRect(x: pad, y: 32, width: w - 2 * pad, height: 20)
        scroll.frame = NSRect(x: 4, y: 58, width: w - 8, height: max(0, bounds.height - 64))
    }

    // MARK: Tastiera

    func controlTextDidChange(_ obj: Notification) {
        if input.stringValue == " " {
            input.stringValue = ""
            previewSelected()
            return
        }
        refresh()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(moveDown(_:)): select(table.selectedRow + 1)
        case #selector(moveUp(_:)): select(table.selectedRow - 1)
        case #selector(insertNewline(_:)): pick()
        case #selector(cancelOperation(_:)): onClose?()
        case #selector(moveRight(_:)), #selector(insertTab(_:)):
            // Con del testo, → sposta il cursore finché non è in fondo.
            if selector == #selector(moveRight(_:)), textView.selectedRange().location < input.stringValue.utf16.count { return false }
            guard let e = selected, e.isDirectory else { return true }
            open(at: full(e))
        case #selector(moveLeft(_:)):
            guard input.stringValue.isEmpty else { return false }
            open(at: (directory as NSString).deletingLastPathComponent)
        default: return false
        }
        return true
    }

    // MARK: Tabella

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = shown[row]
        let cell = NSTableCellView()
        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: full(e)))
        icon.frame = NSRect(x: 6, y: 2.5, width: 16, height: 16)
        let text = NSTextField(labelWithString: "")
        text.frame = NSRect(x: 28, y: 2, width: max(0, tableView.bounds.width - 36), height: 17)
        text.autoresizingMask = [.width]
        text.lineBreakMode = .byTruncatingMiddle
        let folder = (e.path as NSString).deletingLastPathComponent
        let s = NSMutableAttributedString(string: (e.path as NSString).lastPathComponent + (e.isDirectory ? "/" : ""),
                                          attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: tint])
        if !folder.isEmpty {
            s.append(NSAttributedString(string: "   " + folder, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: tint.withAlphaComponent(0.45)]))
        }
        text.attributedStringValue = s
        cell.addSubview(icon)
        cell.addSubview(text)
        return cell
    }
}
