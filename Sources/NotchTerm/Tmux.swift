import Foundation

/// A quale sessione tmux è collegata una scheda.
struct TmuxTarget: Codable, Equatable {
    /// Socket del server ("notchterm" per il nostro); nil = quello predefinito dell'utente.
    var socket: String?
    var session: String
}

/// Schede dentro tmux: le shell vivono nel server tmux, quindi sopravvivono alla chiusura
/// di NotchTerm e si ritrovano con quello che stavano facendo.
///
/// Si usa un server separato (`tmux -L notchterm`), così le impostazioni che servono a
/// NotchTerm non toccano le sessioni che l'utente ha nel suo.
enum Tmux {
    static let socket = "notchterm"
    static let prefix = "notchterm-"

    struct Session: Equatable {
        var target: TmuxTarget
        var windows: Int
        var attached: Bool
    }

    /// L'app non eredita il PATH della shell: si cerca nei posti soliti.
    static func binary(_ configured: String = "") -> String? {
        let custom = (configured as NSString).expandingTildeInPath
        let paths = (custom.isEmpty ? [] : [custom])
            + ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/opt/local/bin/tmux", "/usr/bin/tmux"]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var configURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotchTerm/tmux.conf")
    }

    // MARK: Avvio

    /// Tra apici singoli, valido sia per sh sia per i file di configurazione di tmux.
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Configurazione del server di NotchTerm: prima quella dell'utente, poi ciò che serve a noi.
    static func configuration(shell: String, launch: ShellIntegration.Launch, env: [String: String],
                              statusLine: Bool) -> String {
        var lines = [
            "# Generato da NotchTerm: non modificare, viene riscritto a ogni avvio.",
            "source-file -q ~/.tmux.conf",
            "source-file -q ~/.config/tmux/tmux.conf",
            "# Lascia arrivare a NotchTerm inizio, fine ed esito dei comandi.",
            "set -gq allow-passthrough all",
            "set -g status \(statusLine ? "on" : "off")",
            "set -g mouse on",
            "set -g set-clipboard on",
            "set -g default-terminal tmux-256color",
            "set -gq 'terminal-features[100]' 'xterm-256color:RGB:clipboard:progressbar'",
            "set -g destroy-unattached off",
        ]
        for (k, v) in env.sorted(by: { $0.key < $1.key }) { lines.append("set-environment -g \(quote(k)) \(quote(v))") }
        // tmux lancia il comando con la shell dell'utente: le variabili dell'integrazione vanno
        // date solo a quella interattiva, altrimenti le consuma il primo passaggio.
        let command = (["exec", "/usr/bin/env"] + launch.env.map(quote) + [quote(shell)] + launch.args.map(quote))
            .joined(separator: " ")
        lines.append("set -g default-command \(doubleQuote(command))")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Stringa tra virgolette doppie per tmux (che lì dentro espande $ e \).
    static func doubleQuote(_ s: String) -> String {
        var out = "\""
        for c in s {
            if c == "\"" || c == "\\" || c == "$" { out.append("\\") }
            out.append(c)
        }
        return out + "\""
    }

    /// Argomenti per aprire (o riprendere) la sessione.
    static func attachArguments(_ target: TmuxTarget, directory: String, config: URL) -> [String] {
        guard target.socket == socket else {
            return socketArguments(target) + ["attach-session", "-t", "=" + target.session]
        }
        // La configurazione si rilegge anche a server già acceso, così valgono le ultime impostazioni.
        return ["-L", socket, "-f", config.path, "start-server", ";", "source-file", config.path, ";",
                "new-session", "-A", "-s", target.session, "-c", directory,
                "-e", "NOTCHTERM_TAB=" + target.session]
    }

    static func socketArguments(_ target: TmuxTarget) -> [String] {
        target.socket.map { ["-L", $0] } ?? []
    }

    /// Primo nome libero: "notchterm-1", "notchterm-2"…
    static func freeName(used: Set<String>) -> String {
        var n = 1
        while used.contains(prefix + String(n)) { n += 1 }
        return prefix + String(n)
    }

    // MARK: Comandi

    /// Esegue tmux e restituisce l'output, o nil se fallisce o non risponde entro un secondo.
    @discardableResult
    static func run(_ binary: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["TMUX"] = nil
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1, execute: timeout)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timeout.cancel()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    static func sessions(_ binary: String, socket: String?) -> [Session] {
        let args = socket.map { ["-L", $0] } ?? []
        let format = "#{session_windows} #{session_attached} #{session_name}"
        return parseSessions(run(binary, args + ["list-sessions", "-F", format]) ?? "", socket: socket)
    }

    static func parseSessions(_ output: String, socket: String?) -> [Session] {
        output.split(separator: "\n").compactMap { line in
            let f = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard f.count == 3, let windows = Int(f[0]), let attached = Int(f[1]) else { return nil }
            return Session(target: TmuxTarget(socket: socket, session: f[2]), windows: windows, attached: attached > 0)
        }
    }

    static func kill(_ binary: String, _ target: TmuxTarget) {
        run(binary, socketArguments(target) + ["kill-session", "-t", "=" + target.session])
    }

    /// Salta al prompt precedente o successivo nella cronologia di tmux.
    static func jump(_ binary: String, _ target: TmuxTarget, previous: Bool) {
        let t = "=" + target.session + ":"
        run(binary, socketArguments(target) + ["copy-mode", "-e", "-t", t, ";",
                                               "send-keys", "-t", t, "-X", previous ? "previous-prompt" : "next-prompt"])
    }
}
