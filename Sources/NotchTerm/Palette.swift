import AppKit
import Carbon.HIToolbox

/// Una voce della palette (⌘P).
struct PaletteItem {
    enum Kind: Int { case field, snippet, tab, host, session, action, history }

    var kind: Kind
    var icon: String
    var title: String
    var detail = ""
    var run: () -> Void
}

/// Comandi salvati e cronologia della shell.
enum CommandLibrary {
    private static let field = try! NSRegularExpression(pattern: #"\{\{\s*([^{}]+?)\s*\}\}"#)

    /// Campi da riempire di un comando salvato: "ssh {{server}}" → ["server"].
    static func fields(in command: String) -> [String] {
        var out: [String] = []
        let s = command as NSString
        for m in field.matches(in: command, range: NSRange(location: 0, length: s.length)) {
            let name = s.substring(with: m.range(at: 1))
            if !out.contains(name) { out.append(name) }
        }
        return out
    }

    static func fill(_ command: String, _ values: [String: String]) -> String {
        let s = NSMutableString(string: command)
        for m in field.matches(in: command, range: NSRange(location: 0, length: s.length)).reversed() {
            let name = (command as NSString).substring(with: m.range(at: 1))
            if let v = values[name] { s.replaceCharacters(in: m.range, with: v) }
        }
        return s as String
    }

    /// Ultimi comandi, dal più recente e senza ripetizioni.
    static func history(shell: String, limit: Int = 1500) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let path: String
        switch shell {
        case "bash": path = ".bash_history"
        case "fish": path = ".local/share/fish/fish_history"
        default: path = ".zsh_history"
        }
        guard let h = try? FileHandle(forReadingFrom: home.appendingPathComponent(path)) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 600_000 ? size - 600_000 : 0)
        return parse((try? h.readToEnd()) ?? Data(), shell: shell, limit: limit)
    }

    static func parse(_ data: Data, shell: String, limit: Int = 1500) -> [String] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(data.count)
        // zsh scrive alcuni byte "mascherati": 0x83 seguito dal byte con un bit invertito.
        var masked = false
        for b in data {
            if shell == "zsh", !masked, b == 0x83 { masked = true; continue }
            bytes.append(masked ? b ^ 32 : b)
            masked = false
        }
        var commands: [String] = []
        var open = false
        for line in String(decoding: bytes, as: UTF8.self).components(separatedBy: "\n") {
            var l = line
            if open, !commands.isEmpty {
                open = l.hasSuffix("\\")
                if open { l.removeLast() }
                commands[commands.count - 1] += "\n" + l
                continue
            }
            switch shell {
            case "zsh":
                if let r = l.range(of: #"^: \d+:\d+;"#, options: .regularExpression) { l.removeSubrange(r) }
                open = l.hasSuffix("\\")
                if open { l.removeLast() }
            case "fish":
                guard l.hasPrefix("- cmd: ") else { continue }
                l = String(l.dropFirst(7))
            default:
                if l.hasPrefix("#"), Int(l.dropFirst()) != nil { continue }
            }
            commands.append(l)
        }
        var seen = Set<String>()
        return Array(commands.reversed().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(limit))
    }
}

/// Palette: un campo di ricerca su schede, comandi salvati, server, azioni e cronologia.
@MainActor
final class PaletteView: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var onClose: (() -> Void)?
    /// ⌘S su una voce della cronologia: la salva tra i comandi.
    var onSave: ((String) -> Void)?
    /// ⌘⌫ su un comando salvato: lo toglie.
    var onDelete: ((String) -> Void)?

    let input = NSTextField()
    private let hint = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private var tint = NSColor.white
    private var items: [PaletteItem] = []
    private(set) var shown: [PaletteItem] = []
    /// Riempimento dei campi: quando c'è, Invio passa il testo scritto.
    private var asking: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = .systemFont(ofSize: 15)
        input.delegate = self
        input.cell?.isScrollable = true
        input.cell?.usesSingleLineMode = true
        hint.font = .systemFont(ofSize: 10.5)
        let column = NSTableColumn(identifier: .init("item"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 24
        table.style = .plain
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(runSelected)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        for v in [input, scroll, hint] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func applyTheme(foreground: NSColor, background: NSColor) {
        tint = foreground
        layer?.backgroundColor = background.blended(withFraction: 0.12, of: foreground)?.withAlphaComponent(0.98).cgColor
        layer?.borderColor = foreground.withAlphaComponent(0.18).cgColor
        hint.textColor = foreground.withAlphaComponent(0.45)
        input.textColor = foreground
        table.reloadData()
    }

    private func placeholder(_ text: String) {
        input.placeholderAttributedString = NSAttributedString(string: text, attributes: [
            .foregroundColor: tint.withAlphaComponent(0.4), .font: NSFont.systemFont(ofSize: 15)])
    }

    func open(_ items: [PaletteItem]) {
        self.items = items
        asking = nil
        input.stringValue = ""
        placeholder("Cerca comandi, schede, server, azioni…")
        hint.stringValue = "⏎ apri o inserisci   ⌘S salva il comando   ⌘⌫ togli dai salvati   esc chiudi"
        refresh()
    }

    /// Chiede il valore di un campo.
    func ask(_ field: String, for command: String, _ done: @escaping (String) -> Void) {
        asking = done
        items = [PaletteItem(kind: .field, icon: "character.cursor.ibeam", title: command, run: {})]
        shown = items
        input.stringValue = ""
        placeholder(field + "…")
        hint.stringValue = "⏎ avanti   esc annulla"
        table.reloadData()
    }

    func refresh() {
        guard asking == nil else { return }
        let q = input.stringValue.trimmingCharacters(in: .whitespaces)
        shown = Self.filter(items, query: q)
        table.reloadData()
        select(0)
    }

    static func filter(_ items: [PaletteItem], query: String, limit: Int = 120) -> [PaletteItem] {
        guard !query.isEmpty else {
            return items.filter { $0.kind != .history } + items.filter { $0.kind == .history }.prefix(40)
        }
        return items.enumerated().compactMap { i, item -> (PaletteItem, Int, Int)? in
            guard let s = score(query, item.title + " " + item.detail) else { return nil }
            // A parità, prima ciò che si è scelto o aperto e poi la cronologia, dal più recente.
            return (item, s + (item.kind == .history ? 0 : 12), i)
        }
        .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
        .prefix(limit).map(\.0)
    }

    /// Ogni parola cercata deve comparire; vale di più all'inizio del testo o di una parola.
    static func score(_ query: String, _ text: String) -> Int? {
        let t = text.lowercased()
        var total = 0
        for (i, w) in query.lowercased().split(separator: " ").enumerated() {
            var best = 0
            var from = t.startIndex
            while let r = t.range(of: w, range: from..<t.endIndex) {
                let start = r.lowerBound == t.startIndex || !(t[t.index(before: r.lowerBound)].isLetter || t[t.index(before: r.lowerBound)].isNumber)
                best = max(best, r.lowerBound == t.startIndex && i == 0 ? 60 : start ? 30 : 10)
                from = t.index(after: r.lowerBound)
            }
            guard best > 0 else { return nil }
            total += best
        }
        return total - min(20, t.count / 12)
    }

    private func select(_ row: Int) {
        guard !shown.isEmpty else { return }
        let r = max(0, min(shown.count - 1, row))
        table.selectRowIndexes([r], byExtendingSelection: false)
        table.scrollRowToVisible(r)
    }

    private var selected: PaletteItem? { shown.indices.contains(table.selectedRow) ? shown[table.selectedRow] : nil }

    @objc func runSelected() {
        if let asking {
            let v = input.stringValue
            guard !v.isEmpty else { return }
            asking(v)
        } else {
            selected?.run()
        }
    }

    /// Tasti con ⌘; true se gestito.
    func handleCommandKey(_ code: Int) -> Bool {
        guard asking == nil, let item = selected else { return false }
        if code == kVK_ANSI_S, item.kind == .history { onSave?(item.title); return true }
        if code == kVK_Delete, item.kind == .snippet { onDelete?(item.title); return true }
        return false
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        input.frame = NSRect(x: 14, y: 12, width: w - 28, height: 22)
        scroll.frame = NSRect(x: 4, y: 42, width: w - 8, height: max(0, h - 68))
        hint.frame = NSRect(x: 14, y: h - 21, width: w - 28, height: 15)
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(moveDown(_:)): select(table.selectedRow + 1)
        case #selector(moveUp(_:)): select(table.selectedRow - 1)
        case #selector(insertNewline(_:)): runSelected()
        case #selector(cancelOperation(_:)): onClose?()
        default: return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = shown[row]
        let cell = NSTableCellView()
        let icon = NSImageView(frame: NSRect(x: 8, y: 4, width: 18, height: 16))
        icon.image = NSImage(systemSymbolName: item.icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        icon.contentTintColor = tint.withAlphaComponent(0.6)
        let text = NSTextField(labelWithString: "")
        text.frame = NSRect(x: 34, y: 3, width: max(0, tableView.bounds.width - 42), height: 18)
        text.autoresizingMask = [.width]
        text.lineBreakMode = .byTruncatingTail
        let code = [.snippet, .history, .field].contains(item.kind)
        let s = NSMutableAttributedString(string: item.title.replacingOccurrences(of: "\n", with: " ⏎ "), attributes: [
            .font: code ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: tint])
        if !item.detail.isEmpty {
            s.append(NSAttributedString(string: "   " + item.detail, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: tint.withAlphaComponent(0.45)]))
        }
        text.attributedStringValue = s
        cell.addSubview(icon)
        cell.addSubview(text)
        return cell
    }
}
