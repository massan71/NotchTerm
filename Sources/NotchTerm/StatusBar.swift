import AppKit

/// Barra dei parametri vitali in fondo al terminale: una riga di icone e valori.
@MainActor
final class StatusBarView: NSView {
    /// Le voci che si possono mostrare, nell'ordine predefinito, con il loro nome.
    static let catalog: [(id: String, name: String)] = [
        ("cpu", "CPU"), ("ram", "Memoria"), ("temp", "Temperatura"), ("battery", "Batteria"),
        ("net", "Rete"), ("disk", "Disco libero"), ("load", "Carico medio"),
    ]

    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        label.frame = bounds
    }

    func update(_ s: SystemSnapshot, items: [String], tint: NSColor) {
        let out = NSMutableAttributedString()
        var tips: [String] = []
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        let base = tint.withAlphaComponent(0.6)
        let warn = NSColor.systemOrange, alarm = NSColor.systemRed

        func add(_ symbol: String, _ text: String, _ color: NSColor? = nil) {
            if out.length > 0 { out.append(NSAttributedString(string: "    ", attributes: [.font: font])) }
            let c = color ?? base
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [c]))) {
                let att = NSTextAttachment()
                att.image = img
                att.bounds = NSRect(x: 0, y: -1.5, width: img.size.width, height: img.size.height)
                out.append(NSAttributedString(attachment: att))
                out.append(NSAttributedString(string: " ", attributes: [.font: font]))
            }
            out.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: c]))
        }

        for id in items {
            switch id {
            case "cpu":
                guard let v = s.cpu else { add("cpu", "–"); continue }
                add("cpu", SystemStats.percent(v), v >= 95 ? alarm : v >= 85 ? warn : nil)
                tips.append("CPU: \(SystemStats.percent(v))")
            case "ram":
                guard let used = s.ramUsed, let total = s.ramTotal, total > 0 else { continue }
                let f = Double(used) / Double(total)
                add("memorychip", SystemStats.bytes(used), f >= 0.95 ? alarm : f >= 0.85 ? warn : nil)
                tips.append("Memoria: \(SystemStats.bytes(used)) di \(SystemStats.bytes(total))")
            case "temp":
                let state = SystemStats.thermalNames[min(3, max(0, s.thermalState))]
                if let t = s.temperature {
                    add("thermometer.medium", SystemStats.temperature(t), t >= 90 ? alarm : t >= 80 ? warn : nil)
                    tips.append("CPU: \(SystemStats.temperature(t))C, stato termico \(state)")
                } else if s.thermalState > 0 {
                    // Senza sensori leggibili si mostra almeno lo stato termico di macOS.
                    add("thermometer.medium", state, s.thermalState >= 2 ? alarm : warn)
                    tips.append("Stato termico: \(state)")
                }
            case "battery":
                guard let b = s.battery else { continue }
                let symbol = s.charging ? "battery.100percent.bolt"
                    : b >= 88 ? "battery.100percent" : b >= 63 ? "battery.75percent"
                    : b >= 38 ? "battery.50percent" : b >= 13 ? "battery.25percent" : "battery.0percent"
                add(symbol, "\(b)%", s.charging ? nil : b <= 10 ? alarm : b <= 20 ? warn : nil)
                tips.append("Batteria: \(b)%\(s.charging ? " (in carica)" : "")")
            case "net":
                guard let i = s.netIn, let o = s.netOut else { add("arrow.down.arrow.up", "–"); continue }
                add("arrow.down", SystemStats.rate(i))
                add("arrow.up", SystemStats.rate(o))
                tips.append("Rete: ↓ \(SystemStats.rate(i))  ↑ \(SystemStats.rate(o))")
            case "disk":
                guard let free = s.diskFree else { continue }
                add("internaldrive", SystemStats.bytes(free), free < 5_368_709_120 ? warn : nil)
                tips.append("Disco: \(SystemStats.bytes(free)) liberi")
            case "load":
                guard let l = s.load else { continue }
                add("gauge.with.dots.needle.33percent", String(format: "%.2f", l))
                tips.append(String(format: "Carico medio (1 min): %.2f", l))
            default:
                continue
            }
        }
        label.attributedStringValue = out
        toolTip = tips.joined(separator: "\n")
    }
}
