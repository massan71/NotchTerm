import Foundation
import Testing
@testable import NotchTerm

@Suite struct StatsTests {
    @Test func formatting() {
        #expect(SystemStats.percent(23.4) == "23%")
        #expect(SystemStats.bytes(512 * 1_048_576) == "512 MB")
        #expect(SystemStats.bytes(9_771_000_000) == "9.1 GB")
        #expect(SystemStats.bytes(250 * 1_073_741_824) == "250 GB")
        #expect(SystemStats.rate(0) == "0 KB/s")
        #expect(SystemStats.rate(340 * 1024) == "340 KB/s")
        #expect(SystemStats.rate(1.25 * 1_048_576) == "1.2 MB/s")
        #expect(SystemStats.temperature(47.6) == "48°")
    }

    @Test func readsRealValues() throws {
        let stats = SystemStats()
        let items: Set<String> = ["cpu", "ram", "temp", "battery", "net", "disk", "load"]
        _ = stats.sample(items)
        Thread.sleep(forTimeInterval: 0.3)
        let s = stats.sample(items)
        let cpu = try #require(s.cpu)
        #expect(cpu >= 0 && cpu <= 100)
        let used = try #require(s.ramUsed), total = try #require(s.ramTotal)
        #expect(used > 0 && used < total)
        #expect(s.diskFree ?? 0 > 0)
        #expect(s.load != nil)
        #expect(s.netIn != nil && s.netOut != nil)
        if let t = s.temperature { #expect(t > 5 && t < 130) }   // non c'è su tutti i Mac (es. VM della CI)
        print("NTSTATS cpu=\(cpu) ram=\(SystemStats.bytes(used))/\(SystemStats.bytes(total)) temp=\(String(describing: s.temperature)) battery=\(String(describing: s.battery)) charging=\(s.charging) thermal=\(s.thermalState)")
    }

    @Test func skipsItemsNotRequested() {
        let s = SystemStats().sample(["ram"])
        #expect(s.ramUsed != nil)
        #expect(s.cpu == nil && s.temperature == nil && s.diskFree == nil)
    }
}
