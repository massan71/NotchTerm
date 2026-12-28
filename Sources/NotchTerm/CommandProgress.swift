import CryptoKit
import Foundation

/// Avanzamento di un comando in corso.
struct CommandProgress: Equatable {
    enum Source { case reported, output, estimate }
    enum State { case normal, error, paused }

    /// 0…1
    var fraction: Double
    var source: Source
    var state = State.normal

    /// "45%", o "~45%" se è una stima.
    var label: String { (source == .estimate ? "~" : "") + "\(Int((fraction * 100).rounded(.down)))%" }
}

/// Segue l'avanzamento di un comando a partire da ciò che il programma dichiara o stampa.
struct ProgressTracker {
    /// Dichiarato con OSC 9;4 (cargo, systemd, npm…).
    private var reported: CommandProgress?
    /// Il programma ha detto di non conoscere l'avanzamento.
    private var indeterminate = false
    private var lastSeen: Double?
    private var moving = false

    /// Contenuto di una sequenza OSC 9: "4;stato;percentuale".
    mutating func report(_ payload: String) {
        let f = payload.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 2, f[0] == "4", let state = Int(f[1]) else { return }
        let value = f.count > 2 ? Double(f[2]).map { min(100, max(0, $0)) / 100 } : nil
        indeterminate = state == 3
        switch state {
        case 1: reported = CommandProgress(fraction: value ?? 0, source: .reported)
        case 2: reported = CommandProgress(fraction: value ?? reported?.fraction ?? 1, source: .reported, state: .error)
        case 4: reported = CommandProgress(fraction: value ?? reported?.fraction ?? 0, source: .reported, state: .paused)
        default: reported = nil
        }
    }

    /// Righe in fondo al terminale, dalla più alta alla più bassa. Un numero vale come
    /// avanzamento solo dopo che è cambiato: "Copertura: 87%" resta fermo e non conta.
    mutating func observe(_ rows: [String]) {
        guard let v = rows.reversed().lazy.compactMap(Self.parse).first else { return }
        if let last = lastSeen, last != v { moving = true }
        lastSeen = v
    }

    var current: CommandProgress? {
        if let reported { return reported }
        if indeterminate { return nil }
        return moving ? lastSeen.map { CommandProgress(fraction: $0, source: .output) } : nil
    }

    var isIndeterminate: Bool { indeterminate }

    private static let percent = try! NSRegularExpression(pattern: #"(?<![\d.,])(\d{1,3}(?:[.,]\d+)?)\s?%"#)
    private static let ratio = try! NSRegularExpression(pattern: #"(?<![\d./:-])(\d{1,7})\s?/\s?(\d{1,7})(?![\d/:-]|\.\d)"#)

    /// Avanzamento scritto in una riga: "45%", "[72 / 73]", "Step 3/10".
    static func parse(_ row: String) -> Double? {
        let s = row as NSString, all = NSRange(location: 0, length: s.length)
        func number(_ m: NSTextCheckingResult, _ i: Int) -> Double? {
            Double(s.substring(with: m.range(at: i)).replacingOccurrences(of: ",", with: "."))
        }
        if let m = percent.matches(in: row, range: all).last, let v = number(m, 1), v <= 100 { return v / 100 }
        for m in ratio.matches(in: row, range: all) {
            if let n = number(m, 1), let total = number(m, 2), total >= 3, n <= total { return n / total }
        }
        return nil
    }
}

/// Durate dei comandi riusciti, per stimare quelli che non dicono a che punto sono.
/// I comandi possono contenere password o token: si conserva solo la loro impronta.
struct DurationHistory: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var seconds: Double
        var used: Date
    }

    private(set) var entries: [String: Entry] = [:]
    static let limit = 300
    /// Sotto questa durata una stima non serve.
    static let minimum: Double = 5

    static func key(_ command: String, directory: String) -> String {
        SHA256.hash(data: Data((directory + "\u{0}" + command).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    mutating func record(_ command: String, directory: String, seconds: Double, now: Date = Date()) {
        guard !command.isEmpty else { return }
        let k = Self.key(command, directory: directory)
        // Diventato rapido (es. tutto già compilato): niente stima la prossima volta.
        guard seconds >= Self.minimum else { entries[k] = nil; return }
        let average = entries[k].map { ($0.seconds + seconds) / 2 } ?? seconds
        entries[k] = Entry(seconds: average, used: now)
        if entries.count > Self.limit, let oldest = entries.min(by: { $0.value.used < $1.value.used }) {
            entries[oldest.key] = nil
        }
    }

    func expected(_ command: String, directory: String) -> Double? {
        entries[Self.key(command, directory: directory)]?.seconds
    }

    /// Stima: non arriva mai al 100%, perché il comando sta ancora girando.
    static func estimate(elapsed: Double, expected: Double) -> CommandProgress {
        CommandProgress(fraction: min(0.95, max(0, elapsed / expected)), source: .estimate)
    }

    // MARK: File

    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotchTerm/durations.json")
    }

    static func load(from url: URL = fileURL) -> DurationHistory {
        (try? JSONDecoder().decode(DurationHistory.self, from: Data(contentsOf: url))) ?? DurationHistory()
    }

    func save(to url: URL = fileURL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
