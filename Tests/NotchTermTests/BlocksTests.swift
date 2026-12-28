import AppKit
import Testing
@testable import NotchTerm

@MainActor @Suite struct BlocksTests {
    func terminal(_ text: String) -> BlockTerminalView {
        let v = BlockTerminalView(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        v.feed(text: text)
        return v
    }

    /// Due comandi, uno senza output e il prompt in attesa.
    static let session = "\u{1B}]133;A\u{7}~\r\n> echo ciao\r\n\u{1B}]133;C\u{7}ciao\r\nmondo\r\n\u{1B}]133;D;0\u{7}"
        + "\u{1B}]133;A\u{7}~\r\n> cd /tmp\r\n\u{1B}]133;C\u{7}\u{1B}]133;D;0\u{7}"
        + "\u{1B}]133;A\u{7}/tmp\r\n> "

    @Test func findsBlocks() throws {
        let v = terminal(Self.session)
        #expect(v.hasBlockSupport)
        let b = v.commandBlocks()
        try #require(b.count == 3)
        #expect(v.output(of: b[0]) == "ciao\nmondo")
        #expect(v.input(of: b[0]).contains("echo ciao"))
        #expect(b[1].outputRow == nil)
        #expect(v.input(of: b[1]).contains("cd /tmp"))
        #expect(b[0].endRow == b[1].promptRow && b[1].endRow == b[2].promptRow)
    }

    @Test func idsSurviveScrolling() throws {
        let v = terminal(Self.session)
        let id = v.commandBlocks()[0].id
        v.feed(text: String(repeating: "riga\r\n", count: 200))
        #expect(v.commandBlocks().first?.id == id)
        #expect(v.output(of: v.commandBlocks()[0]) == "ciao\nmondo")
    }

    @Test func blocksSurviveResize() {
        let v = terminal(Self.session)
        v.setFrameSize(NSSize(width: 300, height: 400))
        #expect(v.commandBlocks().count == 3)
        #expect(v.output(of: v.commandBlocks()[0]) == "ciao\nmondo")
        v.setFrameSize(NSSize(width: 700, height: 400))
        #expect(v.commandBlocks().count == 3)
    }

    /// Prompt largo quanto la finestra (powerlevel10k): restringendo va a capo.
    @Test func blocksSurviveResizeWithWidePrompt() {
        let probe = terminal("")
        let cols = probe.viewportColumns
        let bar = "\u{1B}]133;A\u{7}~" + String(repeating: " ", count: cols - 6) + "12:00\r\n> "
        let v = terminal(bar + "echo uno\r\n\u{1B}]133;C\u{7}uno\r\n\u{1B}]133;D;0\u{7}" + bar + "false\r\n\u{1B}]133;C\u{7}\u{1B}]133;D;1\u{7}" + bar)
        #expect(v.commandBlocks().count == 3)
        v.setFrameSize(NSSize(width: 400, height: 400))
        #expect(v.commandBlocks().count == 3)
        #expect(v.output(of: v.commandBlocks()[0]) == "uno")
    }

    @Test func noBlocksInFullScreenPrograms() {
        #expect(terminal(Self.session + "\u{1B}[?1049h").commandBlocks().isEmpty)
        #expect(terminal("nessun segno\r\n").commandBlocks().isEmpty)
    }

    @Test func joinsWrappedRows() {
        #expect(BlockTerminalView.join([("abc", false), ("def", true), ("g", false), ("", false)]) == "abcdef\ng")
    }
}

@Suite struct TmuxTests {
    @Test func namesAndSessions() {
        #expect(Tmux.freeName(used: []) == "notchterm-1")
        #expect(Tmux.freeName(used: ["notchterm-1", "notchterm-3"]) == "notchterm-2")
        let s = Tmux.parseSessions("2 1 lavoro mio\n1 0 notchterm-1\nrotto\n", socket: nil)
        #expect(s.map(\.target.session) == ["lavoro mio", "notchterm-1"])
        #expect(s[0].windows == 2 && s[0].attached && !s[1].attached)
    }

    @Test func quoting() {
        #expect(Tmux.quote("l'app") == "'l'\\''app'")
        #expect(Tmux.doubleQuote("a \"b\" $c") == "\"a \\\"b\\\" \\$c\"")
    }

    @Test func attachesToTheRightServer() {
        let conf = URL(fileURLWithPath: "/c")
        let own = Tmux.attachArguments(.init(socket: "notchterm", session: "notchterm-1"), directory: "/d", config: conf)
        #expect(own.suffix(8) == ["new-session", "-A", "-s", "notchterm-1", "-c", "/d", "-e", "NOTCHTERM_TAB=notchterm-1"])
        let user = Tmux.attachArguments(.init(socket: nil, session: "x"), directory: "/d", config: conf)
        #expect(user == ["attach-session", "-t", "=x"])
    }

    @Test func savedTabsKeepSessions() throws {
        let t = TmuxTarget(socket: "notchterm", session: "notchterm-1")
        let saved = SavedTabs(directories: ["/gone", "/a", "/gone"], selected: 2, tmux: [nil, nil, t])
        #expect(saved.validated { $0 == "/a" } == SavedTabs(directories: ["/a", "/gone"], selected: 1, tmux: [nil, t]))
        // I salvataggi delle versioni precedenti si leggono ancora.
        let old = try JSONDecoder().decode(SavedTabs.self, from: Data(#"{"directories":["/a"],"selected":0}"#.utf8))
        #expect(old.tmuxTarget(0) == nil)
    }

    /// Server tmux vero: la shell parte con l'integrazione e i suoi avvisi attraversano tmux.
    @Test(.enabled(if: Tmux.binary() != nil)) func realServerPassesIntegrationThrough() throws {
        let bin = try #require(Tmux.binary())
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nt-tmux-\(UUID().uuidString.prefix(8))")
        let home = dir.appendingPathComponent("home d'prova")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let socket = "nt-test-\(UUID().uuidString.prefix(8))"
        defer {
            Tmux.run(bin, ["-L", socket, "kill-server"])
            try? FileManager.default.removeItem(at: dir)
        }
        let launch = ShellIntegration.prepare(shell: "/bin/zsh", args: ["-i"], environment: [:],
                                              directory: dir.appendingPathComponent("integration"))
        let conf = dir.appendingPathComponent("tmux.conf")
        try Tmux.configuration(shell: "/bin/zsh", launch: launch, env: ["HOME": home.path, "PROVA": "a $b 'c'"], statusLine: false)
            .replacingOccurrences(of: "source-file -q ~", with: "# ")
            .write(to: conf, atomically: true, encoding: .utf8)

        // `script` fa da terminale: tmux gli manda anche le sequenze passate attraverso.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        let log = dir.appendingPathComponent("log")
        p.arguments = ["-q", "-F", log.path, bin, "-L", socket, "-f", conf.path, "start-server", ";", "source-file", conf.path, ";",
                       "new-session", "-A", "-s", "s", "-c", home.path]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "LANG": "en_US.UTF-8"]
        let input = Pipe()
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        defer { p.terminate() }
        func wait(_ what: String) -> String {
            for _ in 0..<50 {
                let out = String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self)
                if out.contains(what) { return out }
                Thread.sleep(forTimeInterval: 0.1)
            }
            return String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self)
        }
        _ = wait("]7;file://")
        input.fileHandleForWriting.write(Data("echo \"<$PROVA>\"\r".utf8))
        let out = wait("state=done")
        #expect(out.contains("]7501;id=notchterm-0:state=working"))
        #expect(out.contains("]7501;id=notchterm-0:state=done"))
        #expect(out.contains("<a $b 'c'>"))
        #expect(out.contains("]7;file://") && out.contains("home%20d'prova"))
        #expect(Tmux.sessions(bin, socket: socket).map(\.target.session) == ["s"])

        // I prompt restano segnati anche per tmux: ci si salta con ⌘↑.
        input.fileHandleForWriting.write(Data("seq 3\r".utf8))
        Thread.sleep(forTimeInterval: 0.4)
        func row() -> Int? {
            Tmux.run(bin, ["-L", socket, "display-message", "-p", "-t", "s", "#{copy_cursor_y}"])
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let target = TmuxTarget(socket: socket, session: "s")
        var rows: [Int?] = []
        for _ in 0..<3 { Tmux.jump(bin, target, previous: true); rows.append(row()) }
        // Prompt in attesa sulla riga 6; "seq 3" sta sulla 2 ed "echo" sulla 0.
        #expect(Array(rows.prefix(2)) == [2, 0], "righe: \(rows)")
    }
}

@Suite struct FileFinderTests {
    @Test func scoring() {
        #expect(FileFinder.score("xyz", "main.swift") == nil)
        let e = ["Sources/main.swift", "docs/maintenance.md", "a/m_a_i_n.txt"].map { FileFinder.Entry(path: $0, isDirectory: false) }
        #expect(FileFinder.filter(e, query: "main.sw").first?.path == "Sources/main.swift")
        #expect(FileFinder.filter(e, query: "src main").isEmpty == false)
    }

    @Test func insertionPath() {
        #expect(FileFinder.insertion(path: "/a/b/c", cwd: "/a/b") == "c")
        #expect(FileFinder.insertion(path: "/a/bc", cwd: "/a/b") == "/a/bc")
        #expect(FileFinder.insertion(path: "/x", cwd: "/") == "x")
        #expect(FileFinder.insertion(path: "/a/-rf", cwd: "/a") == "./-rf")
    }

    @Test func walksSkippingHeavyFolders() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("nt-files-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir.appendingPathComponent("src/deep"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("node_modules/x"), withIntermediateDirectories: true)
        for f in ["src/deep/a.txt", "node_modules/x/b.txt", ".nascosto", "z.txt"] { try Data().write(to: dir.appendingPathComponent(f)) }
        try fm.createSymbolicLink(at: dir.appendingPathComponent("src/giro"), withDestinationURL: dir)
        let paths = FileFinder.walk(dir.path).map(\.path)
        #expect(Set(paths) == ["src", "src/deep", "src/deep/a.txt", "src/giro", "node_modules", "z.txt"])
    }
}

@Suite struct ScreenChoiceTests {
    @Test func displayOption() {
        #expect(NotchMetrics.displayName("display:LG HDR 4K") == "LG HDR 4K")
        #expect(NotchMetrics.displayName("notch") == nil && NotchMetrics.displayName("display:") == nil)
        let c = NotchMetrics.screenChoices(current: "display:Schermo Inesistente")
        #expect(c.last?.value == "display:Schermo Inesistente")
        #expect(c.prefix(3).map(\.value) == ["notch", "main", "mouse"])
    }
}
