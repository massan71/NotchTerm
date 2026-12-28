import Foundation
import Testing
@testable import NotchTerm

@Suite struct ProgressTests {
    @Test func readsNumbersFromOutput() {
        #expect(ProgressTracker.parse("######      45.5%") == 0.455)
        #expect(ProgressTracker.parse("Receiving objects:  50% (120/240), 1.2 MiB | 3 MiB/s") == 0.5)
        #expect(ProgressTracker.parse("[36 / 72] Compiling Foo.swift") == 0.5)
        #expect(ProgressTracker.parse("Step 3/10 : RUN make") == 0.3)
        for no in ["28/12/2026 10:00", "src/12/34.txt", "http://x/1/20/3", "nessun numero", "150%", "9/3", "v1.2/3.4"] {
            #expect(ProgressTracker.parse(no) == nil, "\(no)")
        }
    }

    @Test func onlyMovingNumbersCount() {
        var t = ProgressTracker()
        t.observe(["Copertura: 87%"]); t.observe(["Copertura: 87%"])
        #expect(t.current == nil)
        t = ProgressTracker()
        t.observe(["[1/10] a"]); t.observe(["[1/10] a", "[2/10] b"])
        #expect(t.current == CommandProgress(fraction: 0.2, source: .output))
        t.observe(["altro testo"])          // il numero può sparire per un attimo
        #expect(t.current?.fraction == 0.2)
    }

    @Test func reportedProgressWins() {
        var t = ProgressTracker()
        t.observe(["10%"]); t.observe(["20%"])
        t.report("4;1;64")
        #expect(t.current == CommandProgress(fraction: 0.64, source: .reported))
        t.report("4;2")
        #expect(t.current == CommandProgress(fraction: 0.64, source: .reported, state: .error))
        t.report("4;3")
        #expect(t.current == nil && t.isIndeterminate)
        t.report("4;0")
        #expect(t.current?.source == .output)
        t.report("un avviso qualsiasi")     // OSC 9 serve anche per le notifiche
        #expect(t.current?.source == .output)
    }

    @Test func historyEstimates() throws {
        var h = DurationHistory()
        h.record("make TOKEN=segreto", directory: "/a", seconds: 20)
        #expect(h.expected("make TOKEN=segreto", directory: "/a") == 20)
        #expect(h.expected("make TOKEN=segreto", directory: "/b") == nil)
        h.record("make TOKEN=segreto", directory: "/a", seconds: 40)
        #expect(h.expected("make TOKEN=segreto", directory: "/a") == 30)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("nt-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        h.save(to: file)
        #expect(DurationHistory.load(from: file).expected("make TOKEN=segreto", directory: "/a") == 30)
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("segreto"))
        h.record("make TOKEN=segreto", directory: "/a", seconds: 1)
        #expect(h.expected("make TOKEN=segreto", directory: "/a") == nil)
        for i in 0..<400 { h.record("c\(i)", directory: "/", seconds: 10, now: Date(timeIntervalSince1970: Double(i))) }
        #expect(h.entries.count == DurationHistory.limit && h.expected("c399", directory: "/") == 10)
        #expect(DurationHistory.estimate(elapsed: 15, expected: 30).label == "~50%")
        #expect(DurationHistory.estimate(elapsed: 99, expected: 30).fraction == 0.95)
    }
}
