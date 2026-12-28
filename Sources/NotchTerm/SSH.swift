import AppKit

/// Un server di ~/.ssh/config.
struct SSHHost: Equatable {
    var alias: String
    var hostname = ""
    var user = ""

    /// "utente@host", se dice qualcosa in più del nome.
    var detail: String {
        let h = hostname.isEmpty ? alias : hostname
        let d = user.isEmpty ? h : "\(user)@\(h)"
        return d == alias ? "" : d
    }
}

enum SSH {
    static var configURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config") }

    static func hosts() -> [SSHHost] { parse(at: configURL, depth: 0) }

    private static func parse(at url: URL, depth: Int) -> [SSHHost] {
        guard depth < 5, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text) { pattern in
            var p = (pattern as NSString).expandingTildeInPath
            if !p.hasPrefix("/") { p = configURL.deletingLastPathComponent().path + "/" + p }
            var g = glob_t()
            defer { globfree(&g) }
            guard glob(p, 0, nil, &g) == 0 else { return [] }
            return (0..<Int(g.gl_matchc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
                .flatMap { parse(at: URL(fileURLWithPath: $0), depth: depth + 1) }
        }
    }

    /// Le voci "Host" con un nome preciso (non i modelli con * o ?). `include` risolve gli Include.
    static func parse(_ text: String, include: (String) -> [SSHHost] = { _ in [] }) -> [SSHHost] {
        var out: [SSHHost] = []
        var current: [Int] = []
        func add(_ h: SSHHost) -> Int? {
            if out.contains(where: { $0.alias == h.alias }) { return nil }
            out.append(h)
            return out.count - 1
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let cut = line.firstIndex(where: { " \t=".contains($0) }) else { continue }
            let key = line[..<cut].lowercased()
            let value = line[cut...].trimmingCharacters(in: CharacterSet(charactersIn: " \t=\""))
            switch key {
            case "host":
                current = value.split(whereSeparator: { " \t".contains($0) }).map { $0.trimmingCharacters(in: ["\""]) }
                    .filter { !$0.contains(where: { "*?!".contains($0) }) }.compactMap { add(SSHHost(alias: $0)) }
            case "match": current = []
            case "hostname": for i in current where out[i].hostname.isEmpty { out[i].hostname = value }
            case "user": for i in current where out[i].user.isEmpty { out[i].user = value }
            case "include": for p in value.split(separator: " ") { include(String(p)).forEach { _ = add($0) } }
            default: break
            }
        }
        return out
    }

    /// Opzioni di ssh seguite da un valore.
    private static let withValue = Set("BbcDEeFIiJLlmOopQRSWw")

    /// Il server a cui si collega una riga di comando `ssh …` (o mosh), senza l'utente.
    static func target(of command: String) -> String? {
        let words = command.split(whereSeparator: { " \t".contains($0) }).map(String.init)
        guard let i = words.firstIndex(where: { ["ssh", "mosh", "autossh"].contains(($0 as NSString).lastPathComponent) }),
              words[..<i].allSatisfy({ $0.contains("=") || ["exec", "command", "env", "time"].contains($0) }) else { return nil }
        var skip = false
        for w in words[(i + 1)...] {
            if skip { skip = false; continue }
            if w.hasPrefix("-") {
                if !w.hasPrefix("--"), w.count == 2, let c = w.last, withValue.contains(c) { skip = true }
                continue
            }
            var host = w.hasPrefix("ssh://") ? String(w.dropFirst(6)) : w
            if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
            if let colon = host.firstIndex(of: ":"), host.filter({ $0 == ":" }).count == 1 { host = String(host[..<colon]) }
            return host.isEmpty ? nil : host
        }
        return nil
    }

    static let palette = ["#4DABF7", "#51CF66", "#FFD43B", "#DA77F2", "#22D3EE", "#FF922B", "#F783AC", "#A9E34B"]
    static let danger = "#FF5C57"

    /// Colore del server: quello scelto nel config, rosso se è di produzione, altrimenti
    /// uno fisso ricavato dal nome.
    static func color(for host: String, custom: [String: String]) -> String {
        for (pattern, hex) in custom.sorted(by: { $0.key.count > $1.key.count }) where fnmatch(pattern, host, 0) == 0 { return hex }
        let parts = host.lowercased().split(whereSeparator: { !$0.isLetter })
        if parts.contains(where: { ["prod", "production", "produzione", "live"].contains($0) }) { return danger }
        let sum = host.lowercased().utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return palette[Int(sum % UInt32(palette.count))]
    }
}
