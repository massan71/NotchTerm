import Foundation

/// Cosa sta facendo Claude Code in una scheda.
struct AgentState: Equatable {
    enum Phase { case working, waiting, done }

    var phase: Phase
    /// La richiesta dell'utente (prima riga).
    var title: String
    /// Cosa chiede, o la prima riga della risposta.
    var detail = ""
    var since = Date()
}

/// Un evento degli hook di Claude Code.
struct AgentEvent: Equatable {
    var name: String
    var type = ""
    var text = ""

    /// Il JSON che Claude Code passa agli hook. nil se non è leggibile.
    static func parse(_ data: Data) -> AgentEvent? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = o["hook_event_name"] as? String else { return nil }
        let text: String?
        switch name {
        case "UserPromptSubmit": text = o["prompt"] as? String
        case "Stop": text = o["last_assistant_message"] as? String
        default: text = o["message"] as? String
        }
        return AgentEvent(name: name, type: o["notification_type"] as? String ?? "", text: firstLine(text ?? ""))
    }

    /// Prima riga con del testo, senza i segni del Markdown.
    static func firstLine(_ s: String) -> String {
        for line in s.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t#*>-`_"))
            if t.contains(where: { $0.isLetter || $0.isNumber }) {
                return String(t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").prefix(200))
            }
        }
        return ""
    }

    static let needsUser: Set<String> = ["permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input"]

    /// Nuovo stato dopo l'evento.
    func applied(to s: AgentState?, now: Date = Date()) -> AgentState? {
        switch name {
        case "UserPromptSubmit":
            return AgentState(phase: .working, title: text, since: now)
        case "Notification":
            guard Self.needsUser.contains(type) else { return s }
            return AgentState(phase: .waiting, title: s?.title ?? "", detail: text, since: now)
        case "PostToolUse", "PostToolUseFailure":
            // Permesso dato: si riprende. Dopo la fine non riapre niente (gli hook arrivano sparsi).
            guard let s, s.phase == .waiting else { return s }
            return AgentState(phase: .working, title: s.title, since: now)
        case "Stop":
            return AgentState(phase: .done, title: s?.title ?? "", detail: text, since: now)
        case "SessionStart", "SessionEnd":
            return nil
        default:
            return s
        }
    }
}

/// Collegamento con Claude Code. Gli hook si passano con `claude --settings <file>` dalla
/// funzione definita nell'integrazione shell: i file di Claude dell'utente non si toccano.
/// Gli hook non hanno accesso al terminale, quindi scrivono in una cartella che l'app osserva.
enum AgentLink {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotchTerm/claude", isDirectory: true)
    }

    static func events(in dir: URL) -> URL { dir.appendingPathComponent("events", isDirectory: true) }
    static func settings(in dir: URL) -> URL { dir.appendingPathComponent("settings.json") }

    static let hook = """
    #!/bin/sh
    # NotchTerm — riceve gli eventi di Claude Code (generato automaticamente, non modificare).
    if [ -z "$NOTCHTERM_TAB" ] || [ ! -d "$NOTCHTERM_EVENTS" ]; then exit 0; fi
    umask 077
    if [ "$1" = tool ]; then
      # Dei singoli strumenti serve solo sapere che sono finiti, non il contenuto.
      f="$NOTCHTERM_EVENTS/$NOTCHTERM_TAB.tool"
      printf '{"hook_event_name":"PostToolUse"}' > "$f.$$" && mv -f "$f.$$" "$f.json"
      exit 0
    fi
    f="$NOTCHTERM_EVENTS/$NOTCHTERM_TAB.$$"
    cat > "$f.tmp" && mv -f "$f.tmp" "$f.json"
    exit 0

    """

    static func settingsJSON(hook path: String) -> Data {
        func entry(_ args: [String]) -> [[String: Any]] {
            [["hooks": [["type": "command", "command": "/bin/sh", "args": [path] + args, "async": true, "timeout": 10]]]]
        }
        var hooks: [String: Any] = [:]
        for e in ["SessionStart", "UserPromptSubmit", "Notification", "Stop", "SessionEnd"] { hooks[e] = entry([]) }
        for e in ["PostToolUse", "PostToolUseFailure"] { hooks[e] = entry(["tool"]) }
        return (try? JSONSerialization.data(withJSONObject: ["hooks": hooks], options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// Scrive hook e impostazioni; restituisce le variabili per la shell.
    static func prepare(in dir: URL = directory) -> [String: String] {
        let fm = FileManager.default
        let script = dir.appendingPathComponent("hook.sh")
        do {
            try fm.createDirectory(at: events(in: dir), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if (try? String(contentsOf: script, encoding: .utf8)) != hook { try hook.write(to: script, atomically: true, encoding: .utf8) }
            let json = settingsJSON(hook: script.path)
            if (try? Data(contentsOf: settings(in: dir))) != json { try json.write(to: settings(in: dir), options: .atomic) }
        } catch {
            NSLog("NotchTerm: impossibile preparare il collegamento con Claude Code: \(error)")
            return [:]
        }
        return ["NOTCHTERM_EVENTS": events(in: dir).path, "NOTCHTERM_CLAUDE_SETTINGS": settings(in: dir).path]
    }

    /// Legge ed elimina gli eventi in attesa, dal più vecchio: (scheda, evento).
    static func drain(_ dir: URL) -> [(tab: String, event: AgentEvent)] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ u: URL) -> Date {
            (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        return files.filter { $0.pathExtension == "json" }.map { ($0, date($0)) }.sorted { $0.1 < $1.1 }.compactMap { url, _ in
            defer { try? fm.removeItem(at: url) }
            // "<scheda>.<processo>.json"
            let tab = url.deletingPathExtension().deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf: url), let e = AgentEvent.parse(data) else { return nil }
            return (tab, e)
        }
    }
}

/// Avvisa quando compare qualcosa in una cartella.
final class FolderWatcher {
    private var source: DispatchSourceFileSystemObject?

    init?(_ url: URL, onChange: @escaping () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        s.setEventHandler(handler: onChange)
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    deinit { source?.cancel() }
}
