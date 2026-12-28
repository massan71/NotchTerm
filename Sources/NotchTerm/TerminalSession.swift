import AppKit
import Darwin
import SwiftTerm

/// Una scheda: una vista terminale con la sua shell.
final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    let view: BlockTerminalView
    private(set) var shellTitle = ""
    private(set) var cwd = ""

    var onChange: ((TerminalSession) -> Void)?
    var onExit: ((TerminalSession) -> Void)?
    var onCommandFinished: ((TerminalSession, CommandResult) -> Void)?
    /// Un comando è partito o è finito.
    var onActivityChange: ((TerminalSession) -> Void)?

    /// Comandi in esecuzione (dagli hook della shell). Fuori da tmux è al massimo uno;
    /// dentro tmux uno per riquadro.
    private var running: [String: (command: String, since: Date, directory: String)] = [:]
    /// Avanzamento del comando in corso.
    private var tracker = ProgressTracker()
    private var oscObservation: TerminalOscObservation?
    /// Ultimo esito già visto per ogni id: gli avvisi arrivano come stato, non come evento.
    private var lastDone: [String: String] = [:]
    private var oldestRunning: (command: String, since: Date, directory: String)? { running.values.min { $0.since < $1.since } }
    /// Comando in esecuzione da più tempo, se c'è.
    var runningCommand: String? { oldestRunning?.command }
    /// Da quando è in esecuzione.
    var runningSince: Date? { oldestRunning?.since }
    /// Sessione tmux della scheda, se ne usa una.
    var tmux: TmuxTarget?
    private let uuid = UUID().uuidString.lowercased()
    /// Nome con cui gli hook di Claude Code indicano la scheda; in tmux resta lo stesso
    /// anche riaprendo l'app.
    var tabID: String { tmux?.session ?? uuid }
    /// Cosa sta facendo Claude Code qui, se è aperto.
    var agent: AgentState?
    /// Server SSH a cui è collegata la scheda.
    var sshHost: String? { running.values.lazy.compactMap { SSH.target(of: $0.command) }.first }
    private var startedAt = Date.distantPast
    /// tmux si è chiuso appena partito: qualcosa non va, meglio una shell normale.
    var tmuxFailed: Bool { tmux != nil && Date().timeIntervalSince(startedAt) < 1.5 }

    /// Esito dei blocchi, per id (vedi CommandBlock.id).
    private(set) var blockStatus: [Int: BlockStatus] = [:]
    /// Blocchi visti all'ultimo aggiornamento, per ritrovarli quando cambia la larghezza.
    private var knownBlocks: [Int] = []
    private var columns = 0
    /// I blocchi sono cambiati (comando finito, larghezza diversa).
    var onBlocksChange: ((TerminalSession) -> Void)?
    /// Ultimo comando terminato (per "spiega l'errore").
    private(set) var lastResult: CommandResult?
    /// Esito non ancora visto (scheda in secondo piano): "✓" o "✗".
    var badge: String?

    init(frame: NSRect, scrollback: Int = 5000) {
        view = BlockTerminalView(frame: frame, font: nil, options: TerminalOptions(scrollback: max(0, scrollback)))
        super.init()
        view.wantsLayer = true
        view.processDelegate = self
        oscObservation = view.observeOscEvents { [weak self] event in
            guard event.code == 9 else { return }
            let payload = String(decoding: event.payload, as: UTF8.self)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.tracker.report(payload) } }
        }
    }

    var isRunning: Bool { view.process?.running == true }

    func start(config: Config, directory: String?) {
        let shell = config.shell.isEmpty
            ? (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
            : (config.shell as NSString).expandingTildeInPath
        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        env.append("TERM_PROGRAM=NotchTerm")
        env.append("COLORTERM=truecolor")
        if !env.contains(where: { $0.hasPrefix("LANG=") }) { env.append("LANG=en_US.UTF-8") }
        for (k, v) in config.env { env.append("\(k)=\(v)") }
        let launch = config.shellIntegration
            ? ShellIntegration.prepare(shell: shell, args: config.shellArgs)
            : ShellIntegration.Launch(args: config.shellArgs, env: [])

        var dir = directory ?? (config.workingDirectory as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) || !isDir.boolValue {
            dir = FileManager.default.homeDirectoryForCurrentUser.path
        }
        cwd = dir
        shellTitle = ""
        startedAt = Date()
        agent = nil
        blockStatus = [:]
        knownBlocks = []
        lastDone = [:]
        if !running.isEmpty {
            running = [:]
            onActivityChange?(self)
        }
        let claude = config.claudeInNotch && config.shellIntegration ? AgentLink.prepare() : [:]
        if let target = tmux, let bin = Tmux.binary(config.tmux.path) {
            // Shell e integrazione le avvia il server tmux, secondo la sua configurazione.
            if target.socket == Tmux.socket {
                let conf = Tmux.configuration(shell: shell, launch: launch,
                                              env: config.env.merging(claude) { mine, _ in mine },
                                              statusLine: config.tmux.statusLine)
                try? FileManager.default.createDirectory(at: Tmux.configURL.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                try? conf.write(to: Tmux.configURL, atomically: true, encoding: .utf8)
            }
            view.startProcess(executable: bin,
                              args: Tmux.attachArguments(target, directory: dir, config: Tmux.configURL),
                              environment: env, execName: nil, currentDirectory: dir)
        } else {
            tmux = nil
            if !claude.isEmpty { env += claude.map { "\($0.key)=\($0.value)" } + ["NOTCHTERM_TAB=\(tabID)"] }
            view.startProcess(executable: shell, args: launch.args, environment: env + launch.env,
                              execName: nil, currentDirectory: dir)
        }
        onChange?(self)
    }

    func terminate() {
        if isRunning { view.process?.terminate() }
    }

    /// Chiude la shell per davvero: per una scheda in tmux chiude la sua sessione.
    /// Le sessioni dell'utente (altro server) si lasciano e basta.
    func endShell(tmuxPath: String) {
        if let target = tmux, target.socket == Tmux.socket, let bin = Tmux.binary(tmuxPath) {
            Tmux.kill(bin, target)
        }
        terminate()
    }

    /// Avanzamento del comando in corso: dichiarato dal programma, letto da ciò che stampa
    /// o, in mancanza, stimato dalle volte precedenti. Da chiamare ogni secondo circa.
    func progress(history: DurationHistory) -> CommandProgress? {
        guard let r = oldestRunning else { return nil }
        // Le ultime righe scritte, fino a quella del cursore.
        let state = view.terminalStateSnapshot()
        let rows = view.visibleRowsText(0..<(state.cursor.row + 1))
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        tracker.observe(Array(rows.suffix(4)))
        if let p = tracker.current { return p }
        guard !tracker.isIndeterminate, let expected = history.expected(r.command, directory: r.directory) else { return nil }
        return DurationHistory.estimate(elapsed: Date().timeIntervalSince(r.since), expected: expected)
    }

    // MARK: Blocchi dei comandi

    /// I blocchi della scheda; tiene aggiornato l'elenco che serve quando cambia la larghezza.
    func blocks() -> [CommandBlock] {
        let b = view.commandBlocks()
        if !b.isEmpty {
            knownBlocks = b.map(\.id)
            let ids = Set(knownBlocks)
            blockStatus = blockStatus.filter { ids.contains($0.key) }
        }
        return b
    }

    /// Associa l'esito al blocco del comando: l'ultimo senza esito che lo contiene.
    private func recordBlock(_ r: CommandResult) {
        let all = blocks()
        let open = all.filter { blockStatus[$0.id] == nil }
        let first = r.command.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? ""
        let key = String(first.prefix(60))
        guard let b = open.last(where: { !key.isEmpty && view.input(of: $0).contains(key) })
                ?? open.last(where: { $0.outputRow != nil }) else { return }
        blockStatus[b.id] = BlockStatus(command: r.command, exitCode: r.exitCode, duration: r.duration)
        onBlocksChange?(self)
    }

    /// Output dell'ultimo comando con questo esito, limitato alle ultime `count` righe.
    func output(of r: CommandResult, lines count: Int) -> String? {
        let status = BlockStatus(command: r.command, exitCode: r.exitCode, duration: r.duration)
        guard let b = blocks().last(where: { blockStatus[$0.id] == status }) else { return nil }
        return Self.compactSpaces(view.output(of: b).components(separatedBy: "\n").suffix(count).joined(separator: "\n"))
    }

    /// Cartella corrente reale della shell, letta dal kernel: funziona anche
    /// se la shell non invia le sequenze OSC 7.
    func refreshDirectory() {
        // In tmux il processo è il client: la cartella la segnala la shell (OSC 7).
        guard tmux == nil, isRunning, let pid = view.process?.shellPid, pid > 0 else { return }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        if !path.isEmpty, path != cwd {
            cwd = path
            onChange?(self)
        }
    }

    /// Titolo da mostrare: quello impostato dalla shell, altrimenti la cartella.
    var displayTitle: String {
        if !shellTitle.isEmpty { return shellTitle }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if cwd == home { return "~" }
        if cwd.hasPrefix(home + "/") { return "~" + cwd.dropFirst(home.count) }
        return cwd
    }

    /// Titolo breve per la linguetta della scheda.
    var shortTitle: String {
        let base = plainShortTitle
        return badge.map { "\($0) \(base)" } ?? base
    }

    /// Titolo breve senza il segno ✓/✗.
    var plainShortTitle: String { Self.tabTitle(shellTitle: shellTitle, displayTitle: displayTitle) }

    static func tabTitle(shellTitle: String, displayTitle: String) -> String {
        if !shellTitle.isEmpty {
            // "utente@host:~/progetti/app" → "app"
            if shellTitle.contains("@"), let colon = shellTitle.lastIndex(of: ":") {
                let path = String(shellTitle[shellTitle.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if path == "~" || path.isEmpty { return "~" }
                return (path as NSString).lastPathComponent
            }
            return shellTitle
        }
        return displayTitle == "~" ? displayTitle : ((displayTitle as NSString).lastPathComponent)
    }

    /// Testo selezionato nel terminale, se c'è.
    var selectedText: String? {
        guard let s = view.getSelection()?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    /// Ultime `count` righe del terminale (senza le righe vuote in fondo, sotto al cursore).
    func recentOutput(lines count: Int) -> String {
        let text = String(decoding: view.getBufferAsData(), as: UTF8.self)
        var rows = text.components(separatedBy: "\n").map { line -> String in
            var l = line
            while l.last == " " { l.removeLast() }
            return l
        }
        while let last = rows.last, last.isEmpty { rows.removeLast() }
        return Self.compactSpaces(rows.suffix(count).joined(separator: "\n"))
    }

    /// Riduce le lunghe file di spazi (prompt allineati a destra, tabelle) a due spazi.
    static func compactSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: " {3,}", with: "  ", options: .regularExpression)
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        guard newCols != columns else { return }
        columns = newCols
        // Le righe si sono ridistribuite: l'ordine dei blocchi però è lo stesso, contando dal fondo.
        let old = knownBlocks, status = blockStatus
        guard !old.isEmpty else { return }
        let new = view.commandBlocks().map(\.id)
        guard !new.isEmpty else { return }
        blockStatus = Dictionary(zip(old.reversed(), new.reversed()).compactMap { o, n in status[o].map { (n, $0) } },
                                 uniquingKeysWith: { a, _ in a })
        knownBlocks = new
        onBlocksChange?(self)
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        shellTitle = title
        onChange?(self)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory else { return }
        cwd = URL(string: directory)?.path ?? directory
        onChange?(self)
    }

    /// Gli hook della shell riportano lo stato con OSC 7501 (vedi ShellIntegration).
    /// `records` è lo stato attuale di tutti gli id, non solo di quello cambiato.
    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        let ours = records.filter { $0.id == ShellIntegration.recordID || $0.id.hasPrefix(ShellIntegration.recordID + "-") }
        var changed = false
        var finished: [CommandResult] = []
        for r in ours {
            switch r.state {
            case .working:
                let cmd = r.title ?? ""
                if running[r.id]?.command != cmd {
                    if running.isEmpty { tracker = ProgressTracker() }
                    running[r.id] = (cmd, Date(), cwd)
                    changed = true
                }
            case .done, .error:
                let mark = (r.title ?? "") + "\u{0}" + (r.message ?? "")
                // I comandi rapidissimi si vedono direttamente finiti.
                let started = running.removeValue(forKey: r.id)
                if let c = r.title, CommandResult.isIgnored(c, list: ["claude"]) { agent = nil }   // Claude è uscito
                guard started != nil || lastDone[r.id] != mark else { continue }
                lastDone[r.id] = mark
                changed = true
                let (code, duration) = CommandResult.parse(message: r.message ?? "", failed: r.state == .error)
                finished.append(CommandResult(command: r.title ?? "", exitCode: code, duration: duration,
                                              directory: started?.directory ?? ""))
            default:
                break
            }
        }
        let alive = Set(ours.map(\.id))
        for id in running.keys where !alive.contains(id) { running[id] = nil; changed = true }
        for result in finished {
            lastResult = result
            recordBlock(result)
            onCommandFinished?(self, result)
        }
        if changed { onActivityChange?(self) }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onExit?(self)
        }
    }
}
