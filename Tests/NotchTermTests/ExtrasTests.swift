import Foundation
import Testing
@testable import NotchTerm

@Suite struct AgentTests {
    func event(_ json: String) -> AgentEvent? { AgentEvent.parse(Data(json.utf8)) }

    @Test func followsASession() throws {
        var s: AgentState?
        func step(_ json: String) throws { s = try #require(event(json)).applied(to: s) }
        try step(#"{"hook_event_name":"UserPromptSubmit","prompt":"\n  Sistema i test\ne poi altro"}"#)
        #expect(s?.phase == .working && s?.title == "Sistema i test")
        try step(#"{"hook_event_name":"Notification","notification_type":"auth_success","message":"x"}"#)
        #expect(s?.phase == .working)
        try step(#"{"hook_event_name":"Notification","notification_type":"permission_prompt","message":"Claude needs your permission to use Bash"}"#)
        #expect(s?.phase == .waiting && s?.detail.hasSuffix("Bash") == true && s?.title == "Sistema i test")
        try step(#"{"hook_event_name":"PostToolUse"}"#)
        #expect(s?.phase == .working)
        try step(###"{"hook_event_name":"Stop","last_assistant_message":"## **Fatto**: `42` test\n\naltro"}"###)
        #expect(s?.phase == .done && s?.detail == "Fatto: 42 test")
        try step(#"{"hook_event_name":"PostToolUse"}"#)      // arrivato in ritardo
        #expect(s?.phase == .done)
        try step(#"{"hook_event_name":"SessionEnd","reason":"other"}"#)
        #expect(s == nil)
        #expect(event("rotto") == nil)
    }

    /// Lo script vero, con un percorso che contiene spazi.
    @Test func hookDeliversEvents() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nt claude \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = AgentLink.prepare(in: dir)
        func fire(_ args: [String], _ input: String, tab: String?) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = [dir.appendingPathComponent("hook.sh").path] + args
            p.environment = env.merging(tab.map { ["NOTCHTERM_TAB": $0] } ?? [:]) { a, _ in a }
            let i = Pipe()
            p.standardInput = i
            try p.run()
            i.fileHandleForWriting.write(Data(input.utf8))
            try i.fileHandleForWriting.close()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
            Thread.sleep(forTimeInterval: 0.02)
        }
        try fire([], #"{"hook_event_name":"UserPromptSubmit","prompt":"ciao"}"#, tab: "notchterm-1")
        try fire(["tool"], #"{"hook_event_name":"PostToolUse","tool_response":"segreto"}"#, tab: "notchterm-1")
        try fire([], #"{"hook_event_name":"Stop"}"#, tab: nil)      // fuori da NotchTerm
        let events = AgentLink.events(in: dir)
        let got = AgentLink.drain(events)
        #expect(got.map(\.tab) == ["notchterm-1", "notchterm-1"])
        #expect(got.map(\.event.name) == ["UserPromptSubmit", "PostToolUse"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: events.path).isEmpty)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: AgentLink.settings(in: dir))) as? [String: Any]
        #expect((json?["hooks"] as? [String: Any])?.count == 7)
    }

    /// La funzione `claude` aggiunge gli hook solo quando serve.
    @Test(arguments: ["/bin/zsh", "/bin/bash"]) func wrapsClaude(shell: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nt-wrap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bin = dir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = bin.appendingPathComponent("claude")
        try "#!/bin/sh\necho \"ARGS<$*>\"\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let settings = dir.appendingPathComponent("s.json")
        try "{}".write(to: settings, atomically: true, encoding: .utf8)
        let l = ShellIntegration.prepare(shell: shell, args: ["-i"], environment: [:], directory: dir.appendingPathComponent("i"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = l.args
        var env = ["HOME": dir.path, "PATH": bin.path + ":/usr/bin:/bin", "TERM": "dumb", "NOTCHTERM_CLAUDE_SETTINGS": settings.path]
        for kv in l.env { let x = kv.split(separator: "=", maxSplits: 1); env[String(x[0])] = String(x[1]) }
        p.environment = env
        let i = Pipe(), o = Pipe()
        p.standardInput = i; p.standardOutput = o; p.standardError = o
        try p.run()
        i.fileHandleForWriting.write(Data("PATH=\(bin.path):$PATH\nclaude\nclaude mcp list\nclaude -c\nclaude --settings mio -c\nclaude 'fai una cosa'\nexit\n".utf8))
        try i.fileHandleForWriting.close()
        let out = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let s = "--settings \(settings.path)"
        for want in ["ARGS<\(s)>", "ARGS<mcp list>", "ARGS<\(s) -c>", "ARGS<--settings mio -c>", "ARGS<\(s) fai una cosa>"] {
            #expect(out.contains(want), "\(shell): manca \(want)")
        }
    }
}

@Suite struct SSHTests {
    @Test func parsesConfig() {
        let hosts = SSH.parse("""
        # commento
        Include altri/*
        Host web prod-db
            HostName 10.0.0.1
            User max
        Host *.interno !x
            User altro
        Host=casa
          hostname casa.example.com
        Match host web
            User ignorato
        """) { $0 == "altri/*" ? [SSHHost(alias: "incluso")] : [] }
        #expect(hosts.map(\.alias) == ["incluso", "web", "prod-db", "casa"])
        #expect(hosts[1].detail == "max@10.0.0.1" && hosts[3].detail == "casa.example.com" && hosts[0].detail == "")
    }

    @Test func findsTarget() {
        #expect(SSH.target(of: "ssh web") == "web")
        #expect(SSH.target(of: "ssh -p 22 -i ~/k -v max@web.it uptime") == "web.it")
        #expect(SSH.target(of: "TERM=xterm /usr/bin/ssh -A ssh://max@web:2222") == "web")
        for no in ["ssh", "echo ssh web", "ssh-keygen -t x", "git push"] { #expect(SSH.target(of: no) == nil, "\(no)") }
    }

    @Test func colors() {
        #expect(SSH.color(for: "prod-db", custom: [:]) == SSH.danger && SSH.color(for: "db.production.it", custom: [:]) == SSH.danger)
        #expect(SSH.color(for: "prodotti", custom: [:]) != SSH.danger)
        #expect(SSH.color(for: "web", custom: [:]) == SSH.color(for: "WEB", custom: [:]))
        #expect(SSH.color(for: "a.x.it", custom: ["*.x.it": "#111111", "*": "#222222"]) == "#111111")
    }
}

@Suite struct PaletteTests {
    @Test func snippetFields() {
        let c = "rsync -av {{ file }} {{server}}:/tmp && echo {{server}} ${HOME} {1..3}"
        #expect(CommandLibrary.fields(in: c) == ["file", "server"])
        #expect(CommandLibrary.fill(c, ["file": "a b", "server": "web$1"]) == "rsync -av a b web$1:/tmp && echo web$1 ${HOME} {1..3}")
        #expect(CommandLibrary.fields(in: "awk '{print}'").isEmpty)
    }

    @Test func history() {
        let zsh = Data(": 1:0;ls\n: 2:0;echo uno\\\ndue\n: 3:0;ls\n: 4:0;echo caff".utf8) + Data([0xC3, 0x83, 0x88]) + Data("\n".utf8)
        // "è" è C3 A8; zsh maschera A8 come 83 88.
        #expect(CommandLibrary.parse(zsh, shell: "zsh") == ["echo caffè", "ls", "echo uno\ndue"])
        #expect(CommandLibrary.parse(Data("#123\nls\npwd\n".utf8), shell: "bash") == ["pwd", "ls"])
        #expect(CommandLibrary.parse(Data("- cmd: ls\n  when: 1\n- cmd: pwd\n".utf8), shell: "fish") == ["pwd", "ls"])
    }

    @MainActor @Test func filterPrefersChosenItems() {
        func item(_ k: PaletteItem.Kind, _ t: String) -> PaletteItem { PaletteItem(kind: k, icon: "", title: t, run: {}) }
        let items = [item(.snippet, "docker ps"), item(.history, "docker ps -a"), item(.history, "ls")]
        #expect(PaletteView.filter(items, query: "docker ps").map(\.title) == ["docker ps", "docker ps -a"])
        #expect(PaletteView.filter(items, query: "").count == 3)
        let git = ["ping casa.it st", "digit storia", "git commit -m st", "git status"].map { item(.history, $0) }
        #expect(PaletteView.filter(git, query: "gi st").map(\.title) == ["git status", "git commit -m st", "digit storia"])
    }
}

@Suite struct ExtrasTests {
    @MainActor @Test func previewToken() {
        let row = "  err: Sources/main.swift:12:5: boh (~/a.png), fine."
        #expect(PreviewController.token(in: row, column: 12) == "Sources/main.swift")
        #expect(PreviewController.token(in: row, column: 40) == "~/a.png")
        #expect(PreviewController.token(in: row, column: 0) == nil && PreviewController.token(in: row, column: 500) == nil)
        #expect(PreviewController.resolve("hosts", cwd: "/etc")?.path == "/etc/hosts")
        #expect(PreviewController.resolve("non-esiste", cwd: "/etc") == nil)
    }

    @Test func autoTheme() {
        var c = Config()
        c.theme = "nord"
        #expect(Themes.activeName(c, dark: true) == "nord")
        c.autoTheme.enabled = true
        #expect(Themes.activeName(c, dark: true) == "notch" && Themes.activeName(c, dark: false) == "paper")
    }

    @Test func pushRequest() throws {
        var p = Config.Push()
        #expect(Push.request(p, title: "a", message: "b", failed: false) == nil)
        p.topic = Push.newTopic()
        #expect(Push.isValid(topic: p.topic) && !Push.isValid(topic: "a/b") && !Push.isValid(topic: ""))
        let r = try #require(Push.request(p, title: "Perché", message: "è finito", failed: true))
        let body = try #require(try JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any])
        #expect(r.url?.absoluteString == "https://ntfy.sh" && body["title"] as? String == "Perché" && body["priority"] as? Int == 4)
        p.server = "file:///etc"
        #expect(Push.request(p, title: "a", message: "b", failed: false) == nil)
    }
}
